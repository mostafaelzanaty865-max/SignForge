from __future__ import annotations

import os
import plistlib
import shutil
import struct
import subprocess
import tempfile
import zipfile
from pathlib import Path
from typing import Any, Callable

from cryptography import x509
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.serialization import pkcs12

from .cert_manager import extract_entitlements_xml, parse_mobileprovision, repack_p12_with_password
from .config import APPLE_WWDR_G3_PEM, TEMP_DIR, ensure_app_dirs, find_signer_binary
from .ipa_studio import patch_app_bundle

_MACHO_MAGICS = {0xFEEDFACE, 0xFEEDFACF, 0xCEFAEDFE, 0xCFFAEDFE, 0xCAFEBABE, 0xBEBAFECA}


class SigningError(RuntimeError):
    pass


def _strip_code_signatures(root_dir: Path) -> int:
    removed = 0
    for sig_dir in list(root_dir.rglob("_CodeSignature")):
        if sig_dir.is_dir():
            shutil.rmtree(sig_dir, ignore_errors=True)
            removed += 1
    return removed


def _is_macho_file(path: Path) -> bool:
    try:
        with path.open("rb") as fp:
            hdr = fp.read(4)
        if len(hdr) < 4:
            return False
        magic = struct.unpack(">I", hdr)[0]
        return magic in _MACHO_MAGICS
    except OSError:
        return False


def _export_p12_to_ephemeral_pem(p12_path: Path, p12_password: str, out_pem_path: Path) -> tuple[Path, bool]:
    """
    Decrypt any legacy or modern OpenSSL 3 PKCS#12 file into a temporary PEM bundle for rcodesign.
    Returns (pem_path, already_contains_wwdr_chain).
    """
    pwd = p12_password.encode("utf-8") if p12_password else None
    private_key, cert, additional_certs = pkcs12.load_key_and_certificates(p12_path.read_bytes(), pwd)
    if private_key is None or cert is None:
        raise SigningError("PKCS#12 archive is missing private key or signing certificate")

    pem_parts: list[bytes] = [
        private_key.private_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PrivateFormat.PKCS8,
            encryption_algorithm=serialization.NoEncryption(),
        ),
        cert.public_bytes(serialization.Encoding.PEM),
    ]
    has_wwdr = False
    for extra in additional_certs or []:
        pem_parts.append(extra.public_bytes(serialization.Encoding.PEM))
        cn_attrs = extra.subject.get_attributes_for_oid(x509.NameOID.COMMON_NAME)
        if cn_attrs and "Worldwide Developer Relations" in str(cn_attrs[0].value):
            has_wwdr = True

    out_pem_path.write_bytes(b"".join(pem_parts))
    return out_pem_path, has_wwdr


def _zip_payload(payload_parent: Path, out_ipa_path: Path, main_executable: str = "") -> Path:
    """Repack Payload/ into an iOS-valid .ipa preserving Unix +x (0o755) permissions on Mach-O executables."""
    out_ipa_path.parent.mkdir(parents=True, exist_ok=True)
    payload_dir = payload_parent / "Payload"
    with zipfile.ZipFile(out_ipa_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for file_path in sorted(payload_dir.rglob("*")):
            arcname = file_path.relative_to(payload_parent).as_posix()
            if file_path.is_dir():
                zi = zipfile.ZipInfo(arcname + "/")
                zi.create_system = 3  # Unix
                zi.external_attr = 0o040755 << 16
                zf.writestr(zi, b"")
            else:
                is_exec = (
                    (main_executable and file_path.name == main_executable)
                    or file_path.suffix.lower() == ".dylib"
                    or _is_macho_file(file_path)
                )
                zi = zipfile.ZipInfo(arcname)
                zi.create_system = 3  # Unix
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = (0o100755 if is_exec else 0o100644) << 16
                zf.writestr(zi, file_path.read_bytes())
    return out_ipa_path


def _verify_rcodesign_signature(binary: str, app_dir: Path, main_executable: str) -> dict[str, bool]:
    """Cryptographically verify the signed main Mach-O contains Slot 5 XML + Slot 7 DER entitlements."""
    target = app_dir / main_executable if main_executable else app_dir
    proc = subprocess.run(
        [binary, "print-signature-info", str(target)],
        capture_output=True,
        text=True,
        timeout=30,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    out = (proc.stdout or "") + "\n" + (proc.stderr or "")
    return {
        "ok": proc.returncode == 0,
        "has_slot5_xml": "Entitlements (5)" in out,
        "has_slot7_der": "EntitlementsDer (7)" in out or "DER Entitlements" in out,
        "has_team_name": "team_name:" in out and "team_name: null" not in out,
        "has_wwdr_chain": "Worldwide Developer Relations" in out,
    }


def _apply_special_app_patches(
    app_dir: Path,
    p12_path: Path,
    p12_password: str,
    cfg: dict[str, Any],
    log_cb: Callable[[str], None],
) -> None:
    """Configure SideStore / LiveContainer+SideStore ALTAppGroups, ALTDeviceID, ALTAnisetteURL, and ALTCertificate.p12."""
    special = cfg.get("special_app")
    if special not in ("sidestore_lc", "sidestore"):
        return

    group_id = cfg.get("group_identifier")
    device_udid = cfg.get("device_udid")
    anisette_url = cfg.get("anisette_url")
    cert_serial = cfg.get("cert_serial")
    machine_id = cfg.get("machine_id")

    # Update main app Info.plist ALTAppGroups
    main_info_path = app_dir / "Info.plist"
    if main_info_path.is_file() and group_id:
        main_pl = plistlib.loads(main_info_path.read_bytes())
        main_pl["ALTAppGroups"] = [group_id]
        main_info_path.write_bytes(plistlib.dumps(main_pl, fmt=plistlib.FMT_XML))
        log_cb(f"Special app ({special}): set main ALTAppGroups -> {group_id}")

    # Find SideStore target bundle (SideStoreApp.framework for LiveContainer+SideStore, or main app for SideStore)
    target_dir: Path | None = app_dir if special == "sidestore" else None
    if special == "sidestore_lc":
        fw_root = app_dir / "Frameworks"
        if fw_root.is_dir():
            for fw in fw_root.glob("*.framework"):
                ip = fw / "Info.plist"
                if ip.is_file():
                    try:
                        fw_pl = plistlib.loads(ip.read_bytes())
                        if str(fw_pl.get("CFBundleIdentifier") or "") == "com.SideStore.SideStore":
                            target_dir = fw
                            break
                    except Exception:
                        continue

    if not target_dir:
        return

    t_info_path = target_dir / "Info.plist"
    if t_info_path.is_file():
        t_pl = plistlib.loads(t_info_path.read_bytes())
        if group_id:
            t_pl["ALTAppGroups"] = [group_id]
        if device_udid:
            t_pl["ALTDeviceID"] = device_udid
        if anisette_url:
            t_pl["ALTAnisetteURL"] = anisette_url
        if cert_serial:
            t_pl["ALTCertificateID"] = str(cert_serial).lstrip("0").upper()
        t_info_path.write_bytes(plistlib.dumps(t_pl, fmt=plistlib.FMT_XML))
        log_cb(
            f"Special app ({special}): configured {target_dir.name} "
            f"(ALTDeviceID, ALTAnisetteURL={anisette_url}, ALTCertificateID={t_pl.get('ALTCertificateID')})"
        )

    if machine_id:
        try:
            alt_p12 = repack_p12_with_password(p12_path, p12_password, str(machine_id))
            (target_dir / "ALTCertificate.p12").write_bytes(alt_p12)
            log_cb(f"Special app ({special}): embedded ALTCertificate.p12 into {target_dir.name}")
        except Exception as exc:
            log_cb(f"Special app warning: could not embed ALTCertificate.p12: {exc}")


def sign_ipa_sync(
    *,
    ipa_path: str | Path,
    p12_path: str | Path,
    p12_password: str,
    profile_path: str | Path,
    output_ipa_path: str | Path,
    patch_options: dict[str, Any] | None = None,
    special_app_config: dict[str, Any] | None = None,
    log_cb: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    """Unpack, optionally patch, cryptographically sign, verify, and repack an iOS .ipa on Windows."""
    ensure_app_dirs()
    kind, binary = find_signer_binary()
    if not kind or not binary:
        raise SigningError(
            "Native code signer (rcodesign / zsign) not found. Run System Doctor to verify bin/rcodesign.exe."
        )

    def _log(msg: str) -> None:
        if log_cb:
            log_cb(msg)

    src_ipa = Path(ipa_path)
    if not src_ipa.is_file():
        raise SigningError(f"Source IPA not found: {src_ipa}")

    profile_meta = parse_mobileprovision(Path(profile_path).read_bytes())

    work_dir = Path(tempfile.mkdtemp(prefix="signforge_", dir=str(TEMP_DIR)))
    try:
        _log(f"Unpacking {src_ipa.name} into temporary workspace")
        with zipfile.ZipFile(src_ipa, "r") as zf:
            zf.extractall(work_dir)

        # Ensure extracted files/dirs are writable on Windows (some macOS-built IPAs carry read-only bits)
        for extracted in work_dir.rglob("*"):
            try:
                os.chmod(extracted, 0o777 if extracted.is_dir() else 0o666)
            except OSError:
                pass

        payload_dir = work_dir / "Payload"
        app_bundles = list(payload_dir.glob("*.app")) if payload_dir.is_dir() else []
        if not app_bundles:
            raise SigningError("IPA archive does not contain a Payload/*.app bundle")
        app_dir = app_bundles[0]

        if patch_options:
            applied = patch_app_bundle(app_dir, patch_options)
            for item in applied:
                _log(f"Patch: {item}")

        if special_app_config:
            _apply_special_app_patches(app_dir, Path(p12_path), p12_password, special_app_config, _log)

        # Read final Info.plist AFTER patching to get concrete CFBundleIdentifier & CFBundleExecutable
        info_plist_path = app_dir / "Info.plist"
        info_plist = plistlib.loads(info_plist_path.read_bytes()) if info_plist_path.is_file() else {}
        actual_bundle_id = str(info_plist.get("CFBundleIdentifier") or "")
        main_executable = str(info_plist.get("CFBundleExecutable") or "")

        # Embed target mobileprovision & extract concrete entitlements XML (expanding any wildcard .*)
        embedded_mp = app_dir / "embedded.mobileprovision"
        shutil.copy2(profile_path, embedded_mp)
        entitlements_path = work_dir / "entitlements.plist"
        use_lc_keychain = bool(
            special_app_config and special_app_config.get("special_app") in ("sidestore_lc", "livecontainer")
        )
        extract_entitlements_xml(
            profile_path,
            entitlements_path,
            bundle_id=actual_bundle_id,
            livecontainer_keychain_groups=use_lc_keychain,
        )
        team_id = str(profile_meta.get("team_id") or "")
        _log(
            f"Embedded provisioning profile '{profile_meta['name']}' "
            f"(Team {team_id or 'N/A'}, Bundle {actual_bundle_id}, expires {profile_meta['expiration_date']})"
        )

        removed = _strip_code_signatures(app_dir)
        _log(f"Removed {removed} existing _CodeSignature directories")

        rel_app_dir = app_dir.relative_to(work_dir).as_posix()

        if kind == "rcodesign":
            ephemeral_pem, has_wwdr = _export_p12_to_ephemeral_pem(
                Path(p12_path), p12_password, work_dir / "signing.pem"
            )
            cmd = [
                binary,
                "sign",
                "--pem-file",
                ephemeral_pem.name,
            ]
            # Append Apple WWDR G3 intermediate CA so iOS amfid verifies the complete cert chain
            if not has_wwdr and APPLE_WWDR_G3_PEM.is_file():
                shutil.copy2(APPLE_WWDR_G3_PEM, work_dir / "wwdr_g3.pem")
                cmd.extend(["--pem-file", "wwdr_g3.pem"])

            if team_id:
                cmd.extend(["--team-name", team_id])

            # IMPORTANT: Pass colon-free relative filename with cwd=work_dir so Windows drive letters (C:)
            # never trigger rcodesign's <scope>:<value> parser (which otherwise omits Slot 5 & Slot 7!).
            cmd.extend(
                [
                    "--entitlements-xml-file",
                    entitlements_path.name,
                    "--timestamp-url",
                    "none",
                    rel_app_dir,
                ]
            )
        else:
            cmd = [
                binary,
                "-k",
                str(p12_path),
                "-p",
                p12_password,
                "-m",
                str(profile_path),
                "-e",
                str(entitlements_path),
                "-o",
                str(output_ipa_path),
                str(src_ipa),
            ]

        _log(f"Invoking native signer ({kind}) on {app_dir.name}")
        proc = subprocess.run(
            cmd,
            cwd=str(work_dir),
            capture_output=True,
            text=True,
            timeout=180,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        if proc.returncode != 0:
            err_tail = (proc.stderr or proc.stdout or "").strip()[-800:]
            raise SigningError(f"{kind} signing failed (exit {proc.returncode}): {err_tail}")

        for line in (proc.stdout or "").splitlines()[:10]:
            if line.strip():
                _log(f"[{kind}] {line.strip()}")

        verification: dict[str, bool] | None = None
        if kind == "rcodesign" and main_executable and (app_dir / main_executable).is_file():
            verification = _verify_rcodesign_signature(binary, app_dir, main_executable)
            if not (verification["has_slot5_xml"] and verification["has_slot7_der"]):
                raise SigningError(
                    "Post-sign cryptographic check failed: Slot 5 XML or Slot 7 DER entitlements missing from CodeSignature."
                )
            _log(
                "Verified iOS signature: Slot 5 XML + Slot 7 DER entitlements"
                + (" + Team ID" if verification["has_team_name"] else "")
                + (" + Apple WWDR G3 chain" if verification["has_wwdr_chain"] else "")
            )

        out_path = Path(output_ipa_path)
        if kind == "rcodesign":
            _log(f"Repacking signed bundle with Unix +x executable modes -> {out_path.name}")
            _zip_payload(work_dir, out_path, main_executable=main_executable)

        return {
            "signed_ipa_path": str(out_path.resolve()),
            "signed_size_bytes": out_path.stat().st_size,
            "signer": kind,
            "profile": profile_meta,
            "verification": verification,
        }
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)
