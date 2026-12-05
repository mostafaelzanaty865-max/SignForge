from __future__ import annotations

import os
import plistlib
import shutil
import stat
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
from .ipa_studio import dump_plist_preserving_format, patch_app_bundle

_MACHO_MAGICS = {
    0xFEEDFACE,
    0xFEEDFACF,
    0xCEFAEDFE,
    0xCFFAEDFE,
    0xCAFEBABE,
    0xBEBAFECA,
    0xCAFEBABF,
    0xBFBAFECA,
}


class SigningError(RuntimeError):
    pass


def _rmtree_force(path: Path) -> None:
    """Force-remove a directory tree on Windows even with read-only attributes or long paths."""
    safe_root = _win_long_path(path)
    if not safe_root.exists():
        return

    def _on_rm_error(func: Any, target_str: str, _exc: Any) -> None:
        try:
            os.chmod(target_str, stat.S_IWRITE | stat.S_IREAD)
            func(target_str)
        except OSError:
            pass

    shutil.rmtree(safe_root, onerror=_on_rm_error)


def _strip_code_signatures(root_dir: Path) -> int:
    removed = 0
    for sig_dir in list(root_dir.rglob("_CodeSignature")):
        if _win_long_path(sig_dir).is_dir():
            _rmtree_force(sig_dir)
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
    try:
        private_key, cert, additional_certs = pkcs12.load_key_and_certificates(p12_path.read_bytes(), pwd)
    except Exception as exc:
        raise SigningError(f"Could not decrypt signing PKCS#12 certificate: {exc}") from exc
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


def _win_long_path(path: Path) -> Path:
    """Apply Windows extended-length prefix when path approaches MAX_PATH (260 chars)."""
    if os.name == "nt":
        s = str(path.resolve())
        if len(s) >= 240 and not s.startswith("\\\\?\\"):
            return Path("\\\\?\\" + s)
    return path


def _safe_extract_zip(zf: zipfile.ZipFile, dest_dir: Path, max_total_bytes: int = 8 * 1024 * 1024 * 1024) -> set[str]:
    """
    Safely extract an IPA archive guarding against Zip Slip path traversal, Windows NTFS ADS,
    Windows MAX_PATH overflows, and zip bombs (counting actual decompressed bytes);
    returns normalized posix paths of any Unix symlink entries.
    """
    dest_root = dest_dir.resolve()
    total_written = 0
    symlinks: set[str] = set()

    for info in zf.infolist():
        name = info.filename.replace("\\", "/")
        if not name or name.startswith("/") or name.startswith(".."):
            raise SigningError(f"Unsafe ZIP member path rejected: {info.filename}")
        parts = Path(name).parts
        if any(part == ".." or ":" in part for part in parts):
            raise SigningError(f"Unsafe ZIP member path rejected: {info.filename}")

        target = (dest_root / name).resolve()
        if not target.is_relative_to(dest_root):
            raise SigningError(f"ZIP path traversal blocked: {info.filename}")

        mode = (info.external_attr >> 16) & 0o170000
        if mode == 0o120000:
            symlinks.add(name.rstrip("/"))

        safe_target = _win_long_path(target)
        if info.is_dir():
            safe_target.mkdir(parents=True, exist_ok=True)
            continue

        if total_written + max(0, info.file_size) > max_total_bytes:
            raise SigningError("IPA uncompressed size exceeds safety limit (8 GB)")

        safe_target.parent.mkdir(parents=True, exist_ok=True)
        with zf.open(info, "r") as src, safe_target.open("wb") as dst:
            while True:
                chunk = src.read(1024 * 1024)
                if not chunk:
                    break
                total_written += len(chunk)
                if total_written > max_total_bytes:
                    raise SigningError("IPA uncompressed size exceeds safety limit (8 GB)")
                dst.write(chunk)

    return symlinks


def _zip_payload(
    payload_parent: Path,
    out_ipa_path: Path,
    main_executable: str = "",
    symlinks: set[str] | None = None,
) -> Path:
    """Repack Payload/ into an iOS-valid .ipa streaming files (O(1) RAM) with Unix +x & symlink modes."""
    out_ipa_path.parent.mkdir(parents=True, exist_ok=True)
    payload_dir = payload_parent / "Payload"
    symlink_set = symlinks or set()
    with zipfile.ZipFile(out_ipa_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for file_path in sorted(payload_dir.rglob("*")):
            arcname = file_path.relative_to(payload_parent).as_posix()
            safe_fp = _win_long_path(file_path)
            if safe_fp.is_dir():
                zi = zipfile.ZipInfo(arcname + "/")
                zi.create_system = 3  # Unix
                zi.external_attr = 0o040755 << 16
                zf.writestr(zi, b"")
            else:
                is_symlink = arcname in symlink_set
                is_exec = (
                    not is_symlink
                    and (
                        (main_executable and file_path.name == main_executable)
                        or file_path.suffix.lower() == ".dylib"
                        or _is_macho_file(safe_fp)
                    )
                )
                zi = zipfile.ZipInfo(arcname)
                zi.create_system = 3  # Unix
                zi.compress_type = zipfile.ZIP_DEFLATED
                if is_symlink:
                    zi.external_attr = 0o120777 << 16
                else:
                    zi.external_attr = (0o100755 if is_exec else 0o100644) << 16
                fsize = safe_fp.stat().st_size
                with zf.open(zi, "w", force_zip64=fsize >= zipfile.ZIP64_LIMIT) as dst, safe_fp.open("rb") as src:
                    shutil.copyfileobj(src, dst, 1024 * 1024)
    return out_ipa_path


def _verify_rcodesign_signature(
    binary: str, work_dir: Path, app_dir: Path, main_executable: str
) -> dict[str, bool]:
    """Cryptographically verify the signed main Mach-O contains Slot 5 XML + Slot 7 DER entitlements."""
    target = app_dir / main_executable if main_executable else app_dir
    rel_target = target.relative_to(work_dir).as_posix()
    try:
        proc = subprocess.run(
            [binary, "print-signature-info", rel_target],
            cwd=str(work_dir),
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=30,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
    except (subprocess.TimeoutExpired, OSError) as exc:
        raise SigningError(f"Post-sign rcodesign verification failed to execute: {exc}") from exc
    out = (proc.stdout or "") + "\n" + (proc.stderr or "")
    sig_verified = proc.returncode == 0 and ("signature_verifies: false" not in out)
    return {
        "ok": sig_verified,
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
    if special not in ("sidestore_lc", "sidestore", "signforge_allinone"):
        return

    group_id = cfg.get("group_identifier")
    device_udid = cfg.get("device_udid")
    anisette_url = cfg.get("anisette_url")
    cert_serial = cfg.get("cert_serial")
    machine_id = cfg.get("machine_id")

    # Update main app Info.plist ALTAppGroups (and any kept PlugIns/*.appex extensions like LiveProcess!)
    main_info_path = app_dir / "Info.plist"
    if main_info_path.is_file() and group_id:
        raw_main = main_info_path.read_bytes()
        main_pl = plistlib.loads(raw_main)
        if isinstance(main_pl, dict):
            main_pl["ALTAppGroups"] = [group_id]
            main_info_path.write_bytes(dump_plist_preserving_format(raw_main, main_pl))
            log_cb(f"Special app ({special}): set main ALTAppGroups -> {group_id}")
        plugins_dir = app_dir / "PlugIns"
        if plugins_dir.is_dir():
            for ext_info_p in plugins_dir.glob("*.appex/Info.plist"):
                try:
                    raw_e = ext_info_p.read_bytes()
                    ext_pl = plistlib.loads(raw_e)
                    if isinstance(ext_pl, dict):
                        ext_pl["ALTAppGroups"] = [group_id]
                        ext_info_p.write_bytes(dump_plist_preserving_format(raw_e, ext_pl))
                        log_cb(f"Special app ({special}): set {ext_info_p.parent.name} ALTAppGroups -> {group_id}")
                except Exception:
                    continue

    # Find target bundle (SideStoreApp.framework for LiveContainer+SideStore / SignForge All-in-One, or main app for SideStore)
    target_dir: Path | None = app_dir if special == "sidestore" else None
    if special in ("sidestore_lc", "signforge_allinone"):
        fw_root = app_dir / "Frameworks"
        if fw_root.is_dir():
            for fw in fw_root.glob("*.framework"):
                ip = fw / "Info.plist"
                if ip.is_file():
                    try:
                        fw_pl = plistlib.loads(ip.read_bytes())
                        if isinstance(fw_pl, dict) and (
                            fw_pl.get("SFSignForgeEmbedded") is True
                            or str(fw_pl.get("CFBundleIdentifier") or "").startswith("com.SideStore.SideStore")
                        ):
                            target_dir = fw
                            break
                    except Exception:
                        continue

    if not target_dir:
        log_cb(f"Special app warning ({special}): SideStore framework target not found inside bundle; skipped SideStore keys")
        return

    t_info_path = target_dir / "Info.plist"
    if t_info_path.is_file():
        raw_t = t_info_path.read_bytes()
        t_pl = plistlib.loads(raw_t)
        if isinstance(t_pl, dict):
            if group_id:
                t_pl["ALTAppGroups"] = [group_id]
            if device_udid:
                t_pl["ALTDeviceID"] = device_udid
            if anisette_url:
                t_pl["ALTAnisetteURL"] = anisette_url
            if cert_serial:
                t_pl["ALTCertificateID"] = str(cert_serial).lstrip("0").upper()
            t_info_path.write_bytes(dump_plist_preserving_format(raw_t, t_pl))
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
    else:
        log_cb(f"Special app note ({special}): Apple machine_id unavailable — ALTCertificate.p12 not embedded (normal in manual P12 mode)")


def sign_ipa_sync(
    *,
    ipa_path: str | Path,
    p12_path: str | Path,
    p12_password: str,
    profile_path: str | Path,
    output_ipa_path: str | Path,
    patch_options: dict[str, Any] | None = None,
    special_app_config: dict[str, Any] | None = None,
    extension_profiles: dict[str, str | Path] | None = None,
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

    try:
        profile_meta = parse_mobileprovision(Path(profile_path).read_bytes())
    except Exception as exc:
        raise SigningError(f"Invalid provisioning profile: {exc}") from exc

    work_dir = Path(tempfile.mkdtemp(prefix="signforge_", dir=str(TEMP_DIR)))
    try:
        _log(f"Unpacking {src_ipa.name} into temporary workspace")
        try:
            with zipfile.ZipFile(src_ipa, "r") as zf:
                zip_symlinks = _safe_extract_zip(zf, work_dir)
        except SigningError:
            raise
        except (zipfile.BadZipFile, OSError, ValueError) as exc:
            raise SigningError(f"Could not extract IPA archive '{src_ipa.name}': {exc}") from exc

        # Ensure extracted files/dirs are writable on Windows (some macOS-built IPAs carry read-only bits)
        for extracted in work_dir.rglob("*"):
            try:
                safe_ext = _win_long_path(extracted)
                os.chmod(safe_ext, 0o777 if safe_ext.is_dir() else 0o666)
            except OSError:
                pass

        payload_dir = work_dir / "Payload"
        app_bundles = sorted(
            [
                p
                for p in (payload_dir.glob("*.app") if payload_dir.is_dir() else [])
                if p.is_dir() and not p.name.startswith("._") and (p / "Info.plist").is_file()
            ]
        )
        if not app_bundles:
            raise SigningError("IPA archive does not contain a valid Payload/*.app bundle")
        app_dir = app_bundles[0]

        if patch_options:
            try:
                applied = patch_app_bundle(app_dir, patch_options)
            except Exception as exc:
                raise SigningError(f"Failed to patch app bundle: {exc}") from exc
            for item in applied:
                _log(f"Patch: {item}")

        if special_app_config:
            _apply_special_app_patches(app_dir, Path(p12_path), p12_password, special_app_config, _log)

        # Read final Info.plist AFTER patching to get concrete CFBundleIdentifier & CFBundleExecutable
        info_plist_path = app_dir / "Info.plist"
        try:
            info_plist = plistlib.loads(info_plist_path.read_bytes()) if info_plist_path.is_file() else {}
        except Exception as exc:
            raise SigningError(f"App bundle Info.plist is corrupted: {exc}") from exc
        if not isinstance(info_plist, dict):
            raise SigningError("App bundle Info.plist root is not a dictionary")
        actual_bundle_id = str(info_plist.get("CFBundleIdentifier") or "").strip()
        main_executable = str(info_plist.get("CFBundleExecutable") or "").strip()
        if not actual_bundle_id:
            raise SigningError("App bundle Info.plist is missing a valid CFBundleIdentifier")
        if not main_executable or not (app_dir / main_executable).is_file():
            raise SigningError(f"App bundle is missing main executable '{main_executable or '<unset>'}'")

        # Remove stale embedded.mobileprovision inside nested .appex / Watch bundles before embedding ours
        for nested_mp in app_dir.rglob("embedded.mobileprovision"):
            if nested_mp != app_dir / "embedded.mobileprovision":
                _win_long_path(nested_mp).unlink(missing_ok=True)

        # Embed target mobileprovision & extract concrete entitlements XML (expanding any wildcard .*)
        embedded_mp = app_dir / "embedded.mobileprovision"
        shutil.copy2(profile_path, embedded_mp)
        try:
            os.chmod(embedded_mp, 0o666)
        except OSError:
            pass
        entitlements_path = work_dir / "entitlements.plist"
        use_lc_keychain = bool(
            special_app_config and special_app_config.get("special_app") in ("sidestore_lc", "livecontainer", "signforge_allinone")
        )
        try:
            extract_entitlements_xml(
                profile_path,
                entitlements_path,
                bundle_id=actual_bundle_id,
                livecontainer_keychain_groups=use_lc_keychain,
            )
        except Exception as exc:
            raise SigningError(f"Entitlements extraction failed: {exc}") from exc
        team_id = str(profile_meta.get("team_id") or "")
        _log(
            f"Embedded provisioning profile '{profile_meta['name']}' "
            f"(Team {team_id or 'N/A'}, Bundle {actual_bundle_id}, expires {profile_meta['expiration_date']})"
        )

        # Embed dedicated provisioning profiles & extract scoped entitlements for any kept PlugIns/*.appex
        # (specifically PlugIns/LiveProcess.appex for Simultaneous Multi-App Multitask, or wildcard cert extensions).
        ext_profiles_ci: dict[str, tuple[str, Path]] = {
            k.strip().lower(): (k.strip(), Path(v))
            for k, v in (extension_profiles or {}).items()
            if isinstance(k, str) and v
        }
        is_wildcard_profile = "*" in str(profile_meta.get("bundle_id_pattern") or "")
        scoped_ext_entitlements: list[tuple[str, Path, Path, str]] = []
        plugins_dir = app_dir / "PlugIns"
        if plugins_dir.is_dir():
            for idx, ext_dir in enumerate(sorted(p for p in plugins_dir.glob("*.appex") if p.is_dir())):
                ext_info_p = ext_dir / "Info.plist"
                if not ext_info_p.is_file():
                    continue
                try:
                    ext_raw_bytes = ext_info_p.read_bytes()
                    ext_pl = plistlib.loads(ext_raw_bytes)
                except Exception:
                    continue
                if not isinstance(ext_pl, dict):
                    continue
                ext_bid = str(ext_pl.get("CFBundleIdentifier") or "").strip()
                ext_exec = str(ext_pl.get("CFBundleExecutable") or "").strip()
                if not ext_bid:
                    continue
                matched_entry = ext_profiles_ci.get(ext_bid.lower())
                if not matched_entry or not matched_entry[1].is_file():
                    # Match by extension suffix (e.g. "liveprocess") if exact casing differed
                    ext_suffix = ext_bid.rsplit(".", 1)[-1].lower()
                    for k_low, (orig_k, p_val) in ext_profiles_ci.items():
                        if k_low.endswith("." + ext_suffix) and p_val.is_file():
                            matched_entry = (orig_k, p_val)
                            break
                matched_ext_mp: Path | None = None
                if matched_entry and matched_entry[1].is_file():
                    orig_ext_bid, matched_ext_mp = matched_entry
                    if orig_ext_bid and orig_ext_bid != ext_bid:
                        ext_pl["CFBundleIdentifier"] = orig_ext_bid
                        ext_info_p.write_bytes(dump_plist_preserving_format(ext_raw_bytes, ext_pl))
                        ext_bid = orig_ext_bid
                elif is_wildcard_profile:
                    # Wildcard .mobileprovision covers nested .appex bundles too
                    matched_ext_mp = Path(profile_path)
                if matched_ext_mp and matched_ext_mp.is_file():
                    ext_embedded = ext_dir / "embedded.mobileprovision"
                    shutil.copy2(matched_ext_mp, ext_embedded)
                    try:
                        os.chmod(ext_embedded, 0o666)
                    except OSError:
                        pass
                    ext_ent_path = work_dir / f"ext_{idx}_entitlements.plist"
                    is_liveprocess = ext_bid.lower().endswith("liveprocess") or ext_dir.name.lower() == "liveprocess.appex"
                    try:
                        extract_entitlements_xml(
                            matched_ext_mp,
                            ext_ent_path,
                            bundle_id=ext_bid,
                            livecontainer_keychain_groups=bool(use_lc_keychain and is_liveprocess),
                        )
                    except Exception as exc:
                        raise SigningError(
                            f"Extension entitlements extraction failed for {ext_dir.name}: {exc}"
                        ) from exc
                    rel_ext_in_app = ext_dir.relative_to(app_dir).as_posix()
                    scoped_ext_entitlements.append((rel_ext_in_app, ext_ent_path, ext_dir, ext_exec))
                    _log(
                        f"Embedded dedicated provisioning profile for extension {ext_dir.name} ({ext_bid})"
                    )

        removed = _strip_code_signatures(app_dir)
        _log(f"Removed {removed} existing _CodeSignature directories")

        rel_app_dir = app_dir.relative_to(work_dir).as_posix()

        if kind == "rcodesign":
            ephemeral_pem, has_wwdr = _export_p12_to_ephemeral_pem(
                Path(p12_path), p12_password, work_dir / "signing.pem"
            )
            base_sign_flags = [
                binary,
                "sign",
                "--pem-file",
                ephemeral_pem.name,
            ]
            # Append Apple WWDR G3 intermediate CA so iOS amfid verifies the complete cert chain
            if not has_wwdr and APPLE_WWDR_G3_PEM.is_file():
                wwdr_copy = work_dir / "wwdr_g3.pem"
                shutil.copy2(APPLE_WWDR_G3_PEM, wwdr_copy)
                try:
                    os.chmod(wwdr_copy, 0o666)
                except OSError:
                    pass
                base_sign_flags.extend(["--pem-file", wwdr_copy.name])

            if team_id:
                base_sign_flags.extend(["--team-name", team_id])

            # IMPORTANT: rcodesign 0.29.0 preserves stale Slot 7 DER entitlements on nested .appex bundles
            # during recursive signing, causing iOS installd 0xe8008015 rejections!
            # Sign each nested .appex FIRST as a primary bundle so BOTH Slot 5 XML & Slot 7 DER are freshly
            # generated, then sign the parent .app with `--exclude <rel_ext>` so parent CodeResources seals
            # the freshly signed extension untouched!
            for rel_ext_in_app, ext_ent_path, ext_dir, _ in scoped_ext_entitlements:
                rel_ext_from_work = ext_dir.relative_to(work_dir).as_posix()
                ext_cmd = [
                    *base_sign_flags,
                    "--entitlements-xml-file",
                    ext_ent_path.name,
                    "--timestamp-url",
                    "none",
                    rel_ext_from_work,
                ]
                _log(f"Signing nested extension {rel_ext_in_app} with dedicated entitlements (Slot 5 + Slot 7 DER)")
                try:
                    ext_proc = subprocess.run(
                        ext_cmd,
                        cwd=str(work_dir),
                        capture_output=True,
                        text=True,
                        encoding="utf-8",
                        errors="replace",
                        timeout=120,
                        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
                    )
                except subprocess.TimeoutExpired as exc:
                    raise SigningError(f"rcodesign timed out signing nested extension {rel_ext_in_app}") from exc
                except OSError as exc:
                    raise SigningError(f"Failed to launch rcodesign for {rel_ext_in_app}: {exc}") from exc
                if ext_proc.returncode != 0:
                    err_tail = (ext_proc.stderr or ext_proc.stdout or "").strip()[-800:]
                    raise SigningError(
                        f"rcodesign failed signing nested extension {rel_ext_in_app} (exit {ext_proc.returncode}): {err_tail}"
                    )

            # IMPORTANT: Pass colon-free relative filename with cwd=work_dir so Windows drive letters (C:)
            # never trigger rcodesign's <scope>:<value> parser (which otherwise omits Slot 5 & Slot 7!).
            cmd = [*base_sign_flags, "--entitlements-xml-file", entitlements_path.name]
            for rel_ext_in_app, _, _, _ in scoped_ext_entitlements:
                cmd.extend(["--exclude", rel_ext_in_app])
            cmd.extend(["--timestamp-url", "none", rel_app_dir])
        else:
            # Stage short ASCII local copies for zsign to avoid Windows non-ASCII / long-path failures,
            # sign in-place (-f), then repack cleanly via _zip_payload (preserves Unix +x & symlinks).
            z_p12 = work_dir / "cert.p12"
            z_mp = work_dir / "profile.mobileprovision"
            shutil.copy2(p12_path, z_p12)
            shutil.copy2(profile_path, z_mp)
            for staged in (z_p12, z_mp):
                try:
                    os.chmod(staged, 0o666)
                except OSError:
                    pass
            cmd = [
                binary,
                "-k",
                z_p12.name,
                "-p",
                p12_password,
                "-m",
                z_mp.name,
                "-f",
                rel_app_dir,
            ]

        _log(f"Invoking native signer ({kind}) on {app_dir.name}")
        try:
            proc = subprocess.run(
                cmd,
                cwd=str(work_dir),
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=180,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
        except subprocess.TimeoutExpired as exc:
            raise SigningError(f"{kind} signing timed out after 180 seconds") from exc
        except OSError as exc:
            raise SigningError(f"Failed to launch native signer '{binary}': {exc}") from exc

        if proc.returncode != 0:
            err_tail = (proc.stderr or proc.stdout or "").strip()[-800:]
            raise SigningError(f"{kind} signing failed (exit {proc.returncode}): {err_tail}")

        for line in (proc.stdout or "").splitlines()[:10]:
            if line.strip():
                _log(f"[{kind}] {line.strip()}")

        verification: dict[str, bool] | None = None
        if kind == "rcodesign" and main_executable and (app_dir / main_executable).is_file():
            verification = _verify_rcodesign_signature(binary, work_dir, app_dir, main_executable)
            if not (verification["ok"] and verification["has_slot5_xml"] and verification["has_slot7_der"]):
                raise SigningError(
                    "Post-sign cryptographic check failed: invalid signature or Slot 5 XML / Slot 7 DER entitlements missing."
                )
            _log(
                "Verified iOS signature: Slot 5 XML + Slot 7 DER entitlements"
                + (" + Team ID" if verification["has_team_name"] else "")
                + (" + Apple WWDR G3 chain" if verification["has_wwdr_chain"] else "")
            )
            for rel_ext_in_app, _, ext_dir, ext_exec in scoped_ext_entitlements:
                if ext_exec and (ext_dir / ext_exec).is_file():
                    ext_ver = _verify_rcodesign_signature(binary, work_dir, ext_dir, ext_exec)
                    if not (ext_ver["ok"] and ext_ver["has_slot5_xml"] and ext_ver["has_slot7_der"]):
                        raise SigningError(
                            f"Post-sign cryptographic check failed for nested extension {rel_ext_in_app}"
                        )
                    _log(f"Verified nested extension signature: {rel_ext_in_app} (Slot 5 XML + Slot 7 DER)")

        out_path = Path(output_ipa_path)
        _log(f"Repacking signed bundle with Unix +x executable modes -> {out_path.name}")
        _zip_payload(work_dir, out_path, main_executable=main_executable, symlinks=zip_symlinks)

        if not out_path.is_file() or out_path.stat().st_size == 0:
            raise SigningError(f"Signer completed without producing output IPA at {out_path}")

        return {
            "signed_ipa_path": str(out_path.resolve()),
            "signed_size_bytes": out_path.stat().st_size,
            "signer": kind,
            "profile": profile_meta,
            "verification": verification,
        }
    finally:
        # Explicitly delete unencrypted ephemeral key / staged cert before workspace cleanup
        for secret_file in ("signing.pem", "cert.p12"):
            try:
                (work_dir / secret_file).unlink(missing_ok=True)
            except OSError:
                pass
        _rmtree_force(work_dir)
