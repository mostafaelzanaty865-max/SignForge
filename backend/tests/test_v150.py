# Copyright (c) 2026 Mostafa Elzanaty
# SPDX-License-Identifier: GPL-3.0-or-later

from __future__ import annotations

import io
import plistlib
import struct
import tarfile
import tempfile
from pathlib import Path

import pytest

from core.backup_vault import BACKUP_FORMAT, decrypt_backup_payload, encrypt_backup_payload
from core.ipa_studio import patch_app_bundle
from core.jit_enabler import _gdb_checksum, _gdb_packet
from core.macho_injector import (
    LC_SEGMENT_64,
    MH_MAGIC_64,
    extract_deb_tweak,
    inject_load_dylib,
    list_macho_load_dylibs,
    remap_legacy_substrate_refs,
)
from core.repo_directory import (
    CURATED_OPEN_SOURCE_REPOS,
    compute_app_updates,
    is_newer_version,
    normalize_bundle_id,
    validate_public_https_url,
)


def _build_synthetic_arm64_macho() -> bytes:
    """Build a valid minimal 64-bit ARM64 Mach-O with generous header padding before __text."""
    buf = bytearray(4096)
    struct.pack_into("<IIIIIIII", buf, 0, MH_MAGIC_64, 0x0100000C, 0, 2, 1, 152, 0, 0)
    # LC_SEGMENT_64 (__TEXT) with 1 section (__text) at fileoff=2048
    struct.pack_into("<II", buf, 32, LC_SEGMENT_64, 152)
    buf[40:46] = b"__TEXT"
    struct.pack_into("<QQIIII", buf, 72, 0, 4096, 5, 5, 1, 0)
    # section_64 (__text) starting at offset 2048, size 256
    buf[104:110] = b"__text"
    struct.pack_into("<QI", buf, 144, 256, 2048)
    return bytes(buf)


def _build_synthetic_deb(dylib_bytes: bytes, *, dylib_name: str = "OpenTweak.dylib", include_bundle: bool = True) -> bytes:
    tar_buf = io.BytesIO()
    with tarfile.open(fileobj=tar_buf, mode="w:gz") as tf:
        info = tarfile.TarInfo(name=f"./Library/MobileSubstrate/DynamicLibraries/{dylib_name}")
        info.size = len(dylib_bytes)
        tf.addfile(info, io.BytesIO(dylib_bytes))
        if include_bundle:
            bdata = b"hello-resource"
            binfo = tarfile.TarInfo(name="./Library/Application Support/OpenTweak.bundle/strings.txt")
            binfo.size = len(bdata)
            tf.addfile(binfo, io.BytesIO(bdata))
    tar_gz = tar_buf.getvalue()

    ar = bytearray(b"!<arch>\n")
    hdr = f"{'data.tar.gz':<16}{'0':<12}{'0':<6}{'0':<6}{'100644':<8}{len(tar_gz):<10}`\n"
    ar.extend(hdr.encode("ascii"))
    ar.extend(tar_gz)
    if len(tar_gz) % 2 == 1:
        ar.append(0x0A)
    return bytes(ar)


def test_macho_inject_load_dylib_and_idempotency():
    with tempfile.TemporaryDirectory() as td:
        bin_path = Path(td) / "AppExec"
        bin_path.write_bytes(_build_synthetic_arm64_macho())

        target = "@executable_path/Frameworks/CustomTweak.dylib"
        assert inject_load_dylib(bin_path, target) is True
        # Second call is idempotent
        assert inject_load_dylib(bin_path, target) is False

        dylibs = list_macho_load_dylibs(bin_path)
        assert target in dylibs


def test_deb_unpack_substrate_remap_and_ipa_bundle_injection():
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        # Create tweak dylib referencing legacy CydiaSubstrate
        tweak_bin = root / "raw_tweak.dylib"
        tweak_bin.write_bytes(_build_synthetic_arm64_macho())
        inject_load_dylib(tweak_bin, "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate")
        assert remap_legacy_substrate_refs(tweak_bin) == 1
        assert "@rpath/CydiaSubstrate.framework/CydiaSubstrate" in list_macho_load_dylibs(tweak_bin)

        # Pack fresh un-remapped dylib into a .deb and inject into a synthetic .app bundle
        tweak_raw = root / "raw2.dylib"
        tweak_raw.write_bytes(_build_synthetic_arm64_macho())
        inject_load_dylib(tweak_raw, "/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate")
        deb_path = root / "OpenTweak.deb"
        deb_path.write_bytes(_build_synthetic_deb(tweak_raw.read_bytes()))

        extracted = extract_deb_tweak(deb_path, root / "stage_check")
        assert len(extracted.dylibs) == 1
        assert len(extracted.bundles) == 1

        app_dir = root / "Payload" / "DemoApp.app"
        app_dir.mkdir(parents=True)
        (app_dir / "DemoExec").write_bytes(_build_synthetic_arm64_macho())
        (app_dir / "Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleIdentifier": "com.example.demo",
                    "CFBundleDisplayName": "DemoApp",
                    "CFBundleExecutable": "DemoExec",
                    "CFBundleShortVersionString": "1.0.0",
                }
            )
        )

        applied = patch_app_bundle(app_dir, {"inject_dylibs": [str(deb_path)]})
        assert any("OpenTweak.deb" in s for s in applied)
        assert (app_dir / "Frameworks" / "OpenTweak.dylib").is_file()
        assert (app_dir / "OpenTweak.bundle" / "strings.txt").is_file()
        assert "@executable_path/Frameworks/OpenTweak.dylib" in list_macho_load_dylibs(app_dir / "DemoExec")
        assert "@rpath/CydiaSubstrate.framework/CydiaSubstrate" in list_macho_load_dylibs(
            app_dir / "Frameworks" / "OpenTweak.dylib"
        )


def test_repo_directory_version_matching_and_ssrf_guard():
    assert len(CURATED_OPEN_SOURCE_REPOS) >= 4
    assert normalize_bundle_id("com.example.emu.ABC123DEF4") == "com.example.emu"
    assert is_newer_version("1.4.0", "1.5.0") is True
    assert is_newer_version("1.5.0", "1.5.0") is False
    assert is_newer_version("v2.0.1", "v1.9.9") is False
    assert is_newer_version("1.4", "1.4.1") is True

    updates = compute_app_updates(
        installed_apps=[
            {"bundle_id": "com.utmapp.UTM.ABC123DEF4", "display_name": "UTM", "version": "4.5.0"},
            {"bundle_id": "com.rileytestut.Delta.ABC123DEF4", "display_name": "Delta", "version": "1.6.2"},
        ],
        catalogs=[
            {
                "name": "UTM Official",
                "apps": [
                    {
                        "name": "UTM",
                        "bundle_id": "com.utmapp.UTM",
                        "version": "4.6.1",
                        "download_url": "https://example.org/UTM.ipa",
                        "size_bytes": 42000000,
                    },
                    {
                        "name": "Delta",
                        "bundle_id": "com.rileytestut.Delta",
                        "version": "1.6.0",
                        "download_url": "https://example.org/Delta.ipa",
                        "size_bytes": 12000000,
                    },
                ],
            }
        ],
    )
    assert len(updates) == 1
    assert updates[0]["display_name"] == "UTM"
    assert updates[0]["latest_version"] == "4.6.1"

    with pytest.raises(ValueError):
        validate_public_https_url("http://apps.altstore.io")
    with pytest.raises(ValueError):
        validate_public_https_url("https://127.0.0.1/repo.json")
    with pytest.raises(ValueError):
        validate_public_https_url("https://localhost/repo.json")


def test_encrypted_backup_roundtrip_and_secret_scrubbing():
    payload = {
        "app_version": "1.5.0",
        "settings": {"language": "ar", "refresh_threshold_hours": 36},
        "apple_password": "MUST-BE-STRIPPED",
        "p12_secret": "MUST-BE-STRIPPED",
        "repo_sources": [{"name": "AltStore", "url": "https://apps.altstore.io"}],
    }
    env = encrypt_backup_payload(payload, "SignForge-Strong-Pass-2026!")
    assert env["format"] == BACKUP_FORMAT
    assert "SignForge-Strong-Pass-2026!" not in str(env)
    assert "apps.altstore.io" not in str(env)

    restored = decrypt_backup_payload(env, "SignForge-Strong-Pass-2026!")
    assert restored["settings"]["language"] == "ar"
    assert restored["repo_sources"][0]["url"] == "https://apps.altstore.io"
    assert "apple_password" not in restored
    assert "p12_secret" not in restored

    with pytest.raises(ValueError):
        decrypt_backup_payload(env, "wrong-passphrase")


def test_jit_gdb_packet_framing():
    assert _gdb_checksum("QStartNoAckMode") == "b0"
    assert _gdb_packet("D") == b"$D#44"
    assert _gdb_packet("vAttach;1a4") == b"$vAttach;1a4#cc"


def test_v210_version_and_deb_xz_extraction():
    from core.config import APP_VERSION
    from core.jit_enabler import ensure_ddi_mounted, mount_ddi_for_device
    import inspect

    assert APP_VERSION == "2.1.0"
    assert inspect.iscoroutinefunction(ensure_ddi_mounted)
    assert inspect.iscoroutinefunction(mount_ddi_for_device)

    # Verify .deb with data.tar.xz unpacks cleanly
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        dylib_bytes = _build_synthetic_arm64_macho()
        tar_buf = io.BytesIO()
        with tarfile.open(fileobj=tar_buf, mode="w:xz") as tf:
            info = tarfile.TarInfo(name="./Library/MobileSubstrate/DynamicLibraries/XzTweak.dylib")
            info.size = len(dylib_bytes)
            tf.addfile(info, io.BytesIO(dylib_bytes))
        tar_xz = tar_buf.getvalue()

        ar = bytearray(b"!<arch>\n")
        hdr = f"{'data.tar.xz':<16}{'0':<12}{'0':<6}{'0':<6}{'100644':<8}{len(tar_xz):<10}`\n"
        ar.extend(hdr.encode("ascii"))
        ar.extend(tar_xz)
        deb_path = root / "XzTweak.deb"
        deb_path.write_bytes(bytes(ar))

        extracted = extract_deb_tweak(deb_path, root / "xz_stage")
        assert len(extracted.dylibs) == 1
        assert extracted.dylibs[0].name == "XzTweak.dylib"


def test_v210_deb_zst_libsubstrate_and_drive_letter_rejection():
    try:
        from compression import zstd as zstd_mod  # type: ignore[import-not-found]
    except ImportError:
        from backports import zstd as zstd_mod  # type: ignore[import-not-found]

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        # 1. libsubstrate.dylib short-slot remap -> @rpath/libsubstrate.dylib
        sub_bin = root / "sub.dylib"
        sub_bin.write_bytes(_build_synthetic_arm64_macho())
        inject_load_dylib(sub_bin, "/usr/lib/libsubstrate.dylib")
        assert remap_legacy_substrate_refs(sub_bin) == 1
        assert "@rpath/libsubstrate.dylib" in list_macho_load_dylibs(sub_bin)

        # 2. .deb with data.tar.zst decompresses out-of-the-box via stdlib compression.zstd or backports.zstd
        tar_buf = io.BytesIO()
        with tarfile.open(fileobj=tar_buf, mode="w") as tf:
            raw = sub_bin.read_bytes()
            info = tarfile.TarInfo(name="./Library/MobileSubstrate/DynamicLibraries/ZstTweak.dylib")
            info.size = len(raw)
            tf.addfile(info, io.BytesIO(raw))
        tar_zst = zstd_mod.compress(tar_buf.getvalue())
        ar = bytearray(b"!<arch>\n")
        hdr = f"{'data.tar.zst':<16}{'0':<12}{'0':<6}{'0':<6}{'100644':<8}{len(tar_zst):<10}`\n"
        ar.extend(hdr.encode("ascii"))
        ar.extend(tar_zst)
        deb_zst = root / "ZstTweak.deb"
        deb_zst.write_bytes(bytes(ar))

        extracted = extract_deb_tweak(deb_zst, root / "zst_stage")
        assert len(extracted.dylibs) == 1
        assert extracted.dylibs[0].name == "ZstTweak.dylib"

        # 3. Windows drive-letter / traversal entry in .deb tar must be rejected
        evil_tar = io.BytesIO()
        with tarfile.open(fileobj=evil_tar, mode="w:gz") as tf:
            info = tarfile.TarInfo(name="C:/Windows/Evil.dylib")
            info.size = 4
            tf.addfile(info, io.BytesIO(b"evil"))
        evil_gz = evil_tar.getvalue()
        ar_evil = bytearray(b"!<arch>\n")
        hdr_e = f"{'data.tar.gz':<16}{'0':<12}{'0':<6}{'0':<6}{'100644':<8}{len(evil_gz):<10}`\n"
        ar_evil.extend(hdr_e.encode("ascii"))
        ar_evil.extend(evil_gz)
        evil_deb = root / "Evil.deb"
        evil_deb.write_bytes(bytes(ar_evil))
        with pytest.raises(ValueError, match="Path traversal rejected"):
            extract_deb_tweak(evil_deb, root / "evil_stage")


def test_v210_semver_prerelease_empty_repos_recursive_backup_and_unc_guard():
    from api.routes import InspectPathRequest, SideloadRequest
    from core.repo_directory import parse_saved_repo_urls

    # SemVer prerelease ordering
    assert is_newer_version("2.0.3-beta1", "2.0.3") is True
    assert is_newer_version("2.0.3", "2.0.3-beta1") is False
    assert is_newer_version("2.0.3-alpha1", "2.0.3-beta1") is True
    assert is_newer_version("2.0.3-beta2", "2.0.3-beta10") is True

    # Explicit empty repo list stays empty (vs None returning defaults)
    assert parse_saved_repo_urls("[]") == []
    assert len(parse_saved_repo_urls(None)) >= 2

    # Recursive secret scrubbing inside nested backup dicts
    nested = {
        "settings": {"language": "ar", "nested_token": "SECRET", "deep": {"p12_data": "SECRET"}},
        "repo_sources": [],
    }
    env = encrypt_backup_payload(nested, "SignForge-Strong-Pass-2026!")
    dec = decrypt_backup_payload(env, "SignForge-Strong-Pass-2026!")
    assert "nested_token" not in dec["settings"]
    assert "p12_data" not in dec["settings"]["deep"]

    # UNC paths rejected on local API request schemas
    with pytest.raises(ValueError):
        InspectPathRequest(ipa_path=r"\\evil-smb\share\app.ipa")
    with pytest.raises(ValueError):
        SideloadRequest(ipa_path="//evil-smb/share/app.ipa", device_udid="00008150-0000000000000000")
