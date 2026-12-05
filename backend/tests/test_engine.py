from __future__ import annotations

import asyncio
import base64
import datetime as dt
import os
import plistlib
import struct
import subprocess
import sys
import tempfile
import zipfile
import zlib
from pathlib import Path
from typing import Any

import pytest
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID
from fastapi.testclient import TestClient

from core.apple_gsa import (
    DEV_CLIENT_ID,
    AppleAuthError,
    AppleSession,
    _check_lockout_guard,
    _clear_lockout_guard,
    _decrypt_gcm_or_cbc,
    _load_apple_plist,
    _trip_lockout_guard,
)
from core.auto_refresh import compute_expiry_stats
from core.cert_manager import (
    extract_entitlements_xml,
    parse_mobileprovision,
    parse_p12,
    repack_p12_with_password,
    verify_p12_matches_profile,
)
from core.config import APPLE_ROOTS_PEM, APPLE_WWDR_G3_PEM, find_signer_binary
from core.db import Database
from core.device_manager import friendly_model_name
from core.ipa_studio import detect_special_app_in_ipa, inspect_ipa, uncrush_ios_png
from core.signer import sign_ipa_sync
from core.vault import protect_secret, unprotect_secret
from main import app, is_allowed_origin

SAMPLE_UDID = "00008120-0000000000000001"


def _make_minimal_arm64_macho() -> bytes:
    """Build a minimal structurally valid 64-bit arm64 Mach-O binary accepted by rcodesign."""
    page_size = 0x4000
    # section_64 (__text inside __TEXT): 80 bytes
    sec_text = struct.pack(
        "<16s16sQQIIIIIIII",
        b"__text".ljust(16, b"\x00"),
        b"__TEXT".ljust(16, b"\x00"),
        0x100001000,  # addr
        4,  # size (1 arm64 ret instruction)
        0x1000,  # offset
        2,  # align (2^2 = 4)
        0,  # reloff
        0,  # nreloc
        0x80000400,  # S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS
        0,
        0,
        0,
    )
    lc_pagezero = struct.pack(
        "<II16sQQQQIIII",
        0x19,  # LC_SEGMENT_64
        72,
        b"__PAGEZERO".ljust(16, b"\x00"),
        0,
        0x100000000,
        0,
        0,
        0,
        0,
        0,
        0,
    )
    lc_text = (
        struct.pack(
            "<II16sQQQQIIII",
            0x19,
            72 + len(sec_text),
            b"__TEXT".ljust(16, b"\x00"),
            0x100000000,
            page_size,
            0,
            page_size,
            5,
            5,
            1,  # nsects = 1
            0,
        )
        + sec_text
    )
    lc_linkedit = struct.pack(
        "<II16sQQQQIIII",
        0x19,
        72,
        b"__LINKEDIT".ljust(16, b"\x00"),
        0x100000000 + page_size,
        page_size,
        page_size,
        0x100,
        1,
        1,
        0,
        0,
    )
    # LC_BUILD_VERSION (iOS = 2, minos = 16.0.0, sdk = 17.0.0)
    lc_build = struct.pack("<IIIIII", 0x32, 24, 2, 0x00100000, 0x00110000, 0)
    cmds = lc_pagezero + lc_text + lc_linkedit + lc_build
    header = struct.pack(
        "<IIIIIIII",
        0xFEEDFACF,  # MH_MAGIC_64
        0x0100000C,  # CPU_TYPE_ARM64
        0,
        2,  # MH_EXECUTE
        4,
        len(cmds),
        0x200085,
        0,
    )
    text_seg = bytearray(page_size)
    text_seg[: len(header) + len(cmds)] = header + cmds
    text_seg[0x1000:0x1004] = b"\xc0\x03\x5f\xd6"  # arm64 `ret`
    linkedit_seg = b"\x00" * 0x100
    return bytes(text_seg) + linkedit_seg


def _make_cgbi_png() -> bytes:
    """Create a 2x2 Apple CgBI-crushed PNG (raw deflate + BGRA) to test uncrushing."""
    def _chunk(ctype: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", zlib.crc32(ctype + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", 2, 2, 8, 6, 0, 0, 0)
    # 2 rows: filter 0 + 2 BGRA pixels each (pure red in BGRA = 0,0,255,255)
    raw_scan = b"".join([b"\x00" + bytes([0, 0, 255, 255]) * 2 for _ in range(2)])
    comp = zlib.compressobj(level=6, wbits=-15)
    idat = comp.compress(raw_scan) + comp.flush()
    return b"\x89PNG\r\n\x1a\n" + _chunk(b"CgBI", b"\x30\x00\x20\x02") + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", idat) + _chunk(b"IEND", b"")


def _make_synthetic_ipa(tmp_dir: Path, *, with_sidestore_fw: bool = False) -> Path:
    ipa_path = tmp_dir / "SampleApp.ipa"
    app_name = "LiveContainer.app" if with_sidestore_fw else "SampleApp.app"
    exe_name = "LiveContainer" if with_sidestore_fw else "SampleApp"
    bundle_id = "com.kdt.livecontainer" if with_sidestore_fw else "com.example.sampleapp"
    info_plist = {
        "CFBundleDisplayName": "LiveContainer" if with_sidestore_fw else "SampleApp",
        "CFBundleName": exe_name,
        "CFBundleIdentifier": bundle_id,
        "CFBundleShortVersionString": "1.2.0",
        "CFBundleVersion": "12",
        "MinimumOSVersion": "16.0",
        "CFBundleExecutable": exe_name,
        "UIDeviceFamily": [1, 2],
    }
    macho = _make_minimal_arm64_macho()
    with zipfile.ZipFile(ipa_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(f"Payload/{app_name}/Info.plist", plistlib.dumps(info_plist, fmt=plistlib.FMT_XML))
        zf.writestr(f"Payload/{app_name}/{exe_name}", macho)
        zf.writestr(f"Payload/{app_name}/AppIcon60x60@3x.png", _make_cgbi_png())
        if with_sidestore_fw:
            ss_info = {
                "CFBundleIdentifier": "com.SideStore.SideStore",
                "CFBundleExecutable": "SideStore",
                "ALTAppGroups": ["group.com.SideStore.SideStore"],
            }
            zf.writestr(
                f"Payload/{app_name}/Frameworks/SideStoreApp.framework/Info.plist",
                plistlib.dumps(ss_info, fmt=plistlib.FMT_XML),
            )
    return ipa_path


def _make_test_p12_and_profile(
    tmp_dir: Path,
    password: str = "testpass123",
    *,
    wildcard: bool = True,
    match_cert: bool = True,
) -> tuple[Path, Path]:
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    now = dt.datetime.now(dt.timezone.utc)
    subject = issuer = x509.Name(
        [
            x509.NameAttribute(NameOID.COMMON_NAME, "Apple Development: SignForge Test"),
            x509.NameAttribute(NameOID.ORGANIZATIONAL_UNIT_NAME, "TEAM123456"),
            x509.NameAttribute(NameOID.ORGANIZATION_NAME, "SignForge Labs"),
            x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
        ]
    )
    cert = (
        x509.CertificateBuilder()
        .subject_name(subject)
        .issuer_name(issuer)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - dt.timedelta(minutes=5))
        .not_valid_after(now + dt.timedelta(days=365))
        .add_extension(
            x509.ExtendedKeyUsage([x509.ExtendedKeyUsageOID.CODE_SIGNING]),
            critical=False,
        )
        .sign(key, hashes.SHA256())
    )
    p12_bytes = pkcs12.serialize_key_and_certificates(
        name=b"SignForge Test",
        key=key,
        cert=cert,
        cas=None,
        encryption_algorithm=serialization.BestAvailableEncryption(password.encode("utf-8")),
    )
    p12_path = tmp_dir / "test.p12"
    p12_path.write_bytes(p12_bytes)

    dev_cert_der = cert.public_bytes(serialization.Encoding.DER) if match_cert else b"mismatch-cert-der"
    app_id_ent = "TEAM123456.*" if wildcard else "TEAM123456.com.example.sampleapp"
    profile_plist = {
        "Name": "SignForge Wildcard Dev",
        "UUID": "11111111-2222-3333-4444-555555555555",
        "TeamName": "SignForge Labs",
        "TeamIdentifier": ["TEAM123456"],
        "AppIDName": "SignForge Test App",
        "CreationDate": now,
        "ExpirationDate": now + dt.timedelta(days=365),
        "ProvisionedDevices": [SAMPLE_UDID],
        "DeveloperCertificates": [dev_cert_der],
        "Entitlements": {
            "application-identifier": app_id_ent,
            "keychain-access-groups": [app_id_ent],
            "com.apple.developer.team-identifier": "TEAM123456",
            "get-task-allow": True,
        },
    }
    xml = plistlib.dumps(profile_plist, fmt=plistlib.FMT_XML)
    mp_path = tmp_dir / "test.mobileprovision"
    mp_path.write_bytes(b"\x30\x82\x01\x00" + xml + b"\x00\x00")
    return p12_path, mp_path


def test_dpapi_vault_roundtrip():
    secret = "s3cr3t-Apple-P@ss-2026!"
    protected = protect_secret(secret)
    assert protected.startswith(("dpapi:", "aesgcm:", "plain:"))
    assert secret not in protected
    assert unprotect_secret(protected) == secret


def test_database_crud_and_expiry():
    with tempfile.TemporaryDirectory() as td:
        test_db = Database(Path(td) / "test.db")
        acc = test_db.upsert_account(
            email="dev@example.com",
            team_id="ABCD1234",
            team_name="Dev Team",
            account_type="free",
            app_ids_used=3,
            app_ids_max=10,
        )
        assert acc["email"] == "dev@example.com"
        assert len(test_db.list_accounts()) == 1

        expires_iso = (dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=6, hours=12)).isoformat()
        tracked = test_db.upsert_tracked_app(
            {
                "device_udid": SAMPLE_UDID,
                "device_name": "Test iPhone",
                "bundle_id": "com.example.sampleapp",
                "display_name": "SampleApp",
                "version": "1.2.0",
                "signing_mode": "apple_id",
                "expires_at": expires_iso,
            }
        )
        assert tracked["display_name"] == "SampleApp"
        stats = compute_expiry_stats(tracked["expires_at"])
        assert stats["health"] == "healthy"
        assert stats["remaining_seconds"] > 500000
        assert test_db.delete_tracked_app(tracked["id"]) is True


def test_p12_profile_parsing_wildcard_livecontainer_and_repack():
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        p12_path, mp_path = _make_test_p12_and_profile(tmp, wildcard=True, match_cert=True)
        p12_info = parse_p12(p12_path.read_bytes(), "testpass123")
        assert p12_info["team_id"] == "TEAM123456"
        assert p12_info["is_expired"] is False
        assert len(p12_info["sha1_fingerprint"]) == 40

        mp_info = parse_mobileprovision(mp_path.read_bytes())
        assert mp_info["team_id"] == "TEAM123456"
        assert mp_info["bundle_id_pattern"] == "*"
        assert mp_info["is_free_7day"] is False
        assert verify_p12_matches_profile(p12_info, mp_info) is True

        # Wildcard expansion produces concrete app id and keychain group
        ent_out = tmp / "ent.plist"
        extract_entitlements_xml(mp_path, ent_out, bundle_id="com.example.sampleapp.clone")
        ent = plistlib.loads(ent_out.read_bytes())
        assert ent["application-identifier"] == "TEAM123456.com.example.sampleapp.clone"
        assert ent["keychain-access-groups"] == ["TEAM123456.com.example.sampleapp.clone"]

        # LiveContainer 128 keychain groups expansion
        lc_ent_out = tmp / "lc_ent.plist"
        extract_entitlements_xml(
            mp_path, lc_ent_out, bundle_id="com.kdt.livecontainer.team123456", livecontainer_keychain_groups=True
        )
        lc_ent = plistlib.loads(lc_ent_out.read_bytes())
        assert len(lc_ent["keychain-access-groups"]) == 128
        assert lc_ent["keychain-access-groups"][0] == "TEAM123456.com.kdt.livecontainer.shared"
        assert lc_ent["keychain-access-groups"][-1] == "TEAM123456.com.kdt.livecontainer.shared.127"

        # Repack .p12 with machine_id password for SideStore ALTCertificate.p12
        repacked = repack_p12_with_password(p12_path, "testpass123", "MACHINE-ID-XYZ")
        reparsed = parse_p12(repacked, "MACHINE-ID-XYZ")
        assert reparsed["sha1_fingerprint"] == p12_info["sha1_fingerprint"]

        # Mismatched .p12 + .mobileprovision is rejected
        p12_bad, mp_bad = _make_test_p12_and_profile(tmp, wildcard=False, match_cert=False)
        assert verify_p12_matches_profile(
            parse_p12(p12_bad.read_bytes(), "testpass123"),
            parse_mobileprovision(mp_bad.read_bytes()),
        ) is False


def test_apple_certs_and_device_model_catalog():
    assert APPLE_ROOTS_PEM.is_file()
    assert APPLE_WWDR_G3_PEM.is_file()
    assert b"BEGIN CERTIFICATE" in APPLE_ROOTS_PEM.read_bytes()
    assert b"BEGIN CERTIFICATE" in APPLE_WWDR_G3_PEM.read_bytes()
    assert friendly_model_name("iPhone18,3") == "iPhone 17"
    assert friendly_model_name("iPad16,5") == "iPad Pro 13-inch (M4)"
    assert friendly_model_name("iPhone12,1") == "iPhone 11"


def test_ipa_inspection_cgbi_uncrush_and_special_app_detection():
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        ipa = _make_synthetic_ipa(tmp, with_sidestore_fw=False)
        meta = inspect_ipa(ipa)
        assert meta["display_name"] == "SampleApp"
        assert meta["bundle_id"] == "com.example.sampleapp"
        assert meta["version"] == "1.2.0"
        assert "arm64" in meta["architectures"]
        assert meta["icon_b64"] is not None
        png_bytes = base64.b64decode(meta["icon_b64"].split(",", 1)[1])
        assert png_bytes.startswith(b"\x89PNG\r\n\x1a\n")
        assert b"CgBI" not in png_bytes
        assert detect_special_app_in_ipa(ipa) is None

        lc_ipa = _make_synthetic_ipa(tmp, with_sidestore_fw=True)
        assert detect_special_app_in_ipa(lc_ipa) == "sidestore_lc"

        # Direct uncrush smoke test
        clean = uncrush_ios_png(_make_cgbi_png())
        assert clean.startswith(b"\x89PNG\r\n\x1a\n") and b"CgBI" not in clean


def test_ipa_patching_native_rcodesign_slot5_slot7_wwdr_and_unix_exec_perms():
    kind, binary = find_signer_binary()
    if kind != "rcodesign" or not binary or not Path(binary).is_file():
        pytest.skip("rcodesign binary not installed in this environment")

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        src_ipa = _make_synthetic_ipa(tmp, with_sidestore_fw=False)
        p12_path, mp_path = _make_test_p12_and_profile(tmp, wildcard=True)
        signed_out = tmp / "SampleApp-Signed.ipa"

        logs: list[str] = []
        result = sign_ipa_sync(
            ipa_path=src_ipa,
            p12_path=p12_path,
            p12_password="testpass123",
            profile_path=mp_path,
            output_ipa_path=signed_out,
            patch_options={
                "display_name": "SampleApp Patched",
                "bundle_id": "com.example.sampleapp.clone",
                "enable_file_sharing": True,
            },
            log_cb=logs.append,
        )

        assert result["signer"] == "rcodesign"
        assert signed_out.is_file()
        assert result["verification"]["has_slot5_xml"] is True
        assert result["verification"]["has_slot7_der"] is True
        assert result["verification"]["has_team_name"] is True
        assert result["verification"]["has_wwdr_chain"] is True

        # Verify ZIP Unix executable permissions (+x 0o755 on main Mach-O, 0o644 on Info.plist)
        verify_dir = tmp / "verify_unpack"
        with zipfile.ZipFile(signed_out, "r") as zf:
            names = zf.namelist()
            assert "Payload/SampleApp.app/embedded.mobileprovision" in names
            assert "Payload/SampleApp.app/_CodeSignature/CodeResources" in names

            exe_info = zf.getinfo("Payload/SampleApp.app/SampleApp")
            assert exe_info.create_system == 3
            assert ((exe_info.external_attr >> 16) & 0o777) == 0o755

            plist_info = zf.getinfo("Payload/SampleApp.app/Info.plist")
            assert plist_info.create_system == 3
            assert ((plist_info.external_attr >> 16) & 0o777) == 0o644

            patched_plist = plistlib.loads(zf.read("Payload/SampleApp.app/Info.plist"))
            assert patched_plist["CFBundleDisplayName"] == "SampleApp Patched"
            assert patched_plist["CFBundleIdentifier"] == "com.example.sampleapp.clone"
            assert patched_plist["UIFileSharingEnabled"] is True

            zf.extractall(verify_dir)

        sig_proc = subprocess.run(
            [binary, "print-signature-info", str(verify_dir / "Payload" / "SampleApp.app" / "SampleApp")],
            capture_output=True,
            text=True,
            timeout=30,
        )
        assert sig_proc.returncode == 0
        sig_out = sig_proc.stdout
        assert "Entitlements (5)" in sig_out
        assert "DER Entitlements (7)" in sig_out
        assert "TEAM123456.com.example.sampleapp.clone" in sig_out
        assert "TEAM123456.*" not in sig_out
        assert "team_name: TEAM123456" in sig_out
        assert "Apple Worldwide Developer Relations Certification Authority" in sig_out
        assert "signature_verifies: true" in sig_out


def test_developer_portal_headers_and_add_device_protocol():
    sess = AppleSession(
        email="dev@example.com",
        adsid="001234-5678-ADSID",
        token="AQAAAAB-FAKE-XCODE-TOKEN",
    )
    fake_ani = {
        "X-Apple-I-Client-Time": "2026-11-30T00:00:00Z",
        "X-Apple-I-MD": "FAKE_OTP",
        "X-Apple-I-MD-M": "FAKE_MID",
        "X-Apple-I-MD-RINFO": "17106176",
        "X-Apple-I-MD-LU": "FAKE_LU",
        "X-Mme-Device-Id": "FAKE-DEV-ID",
        "X-MMe-Client-Info": "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>",
    }
    url, headers, payload = sess._build_portal_request("listTeams.action", fake_ani)
    assert DEV_CLIENT_ID == "XABBG36SBA"
    assert f"clientId={DEV_CLIENT_ID}" in url
    assert payload["clientId"] == "XABBG36SBA"
    assert "myacinfo" not in payload
    assert headers["X-Apple-GS-Token"] == "AQAAAAB-FAKE-XCODE-TOKEN"
    assert headers["X-Apple-I-Identity-Id"] == "001234-5678-ADSID"
    assert headers["X-Apple-App-Info"] == "com.apple.gs.xcode.auth"
    assert headers["User-Agent"] == "Xcode"

    captured: list[tuple[str, dict[str, Any]]] = []

    async def _fake_portal(endpoint: str, extra: dict[str, Any] | None = None) -> dict[str, Any]:
        captured.append((endpoint, extra or {}))
        raise AppleAuthError("Apple Developer Portal error (35): Device already exists")

    sess._portal_request = _fake_portal  # type: ignore[method-assign]
    res = asyncio.run(sess.add_device("TEAM123", SAMPLE_UDID, "User's iPhone!"))
    assert res["resultCode"] == 0
    assert captured[0][0] == "ios/addDevice.action"
    assert captured[0][1]["name"] == "User s iPhone"
    assert "deviceName" not in captured[0][1]


def test_gsa_gcm_decryption_token_expiry_and_lockout_guard():
    sk = os.urandom(32)
    iv = os.urandom(16)
    aad = b"XYZ"
    plain = plistlib.dumps(
        {"status-code": 200, "t": {"com.apple.gs.xcode.auth": {"token": "TOK123"}}},
        fmt=plistlib.FMT_XML,
    )
    enc = Cipher(algorithms.AES(sk), modes.GCM(iv)).encryptor()
    enc.authenticate_additional_data(aad)
    ct = enc.update(plain) + enc.finalize()
    blob = aad + iv + ct + enc.tag
    decrypted = _decrypt_gcm_or_cbc(sk, blob)
    assert plistlib.loads(decrypted)["t"]["com.apple.gs.xcode.auth"]["token"] == "TOK123"

    past = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(minutes=5)).isoformat()
    future = (dt.datetime.now(dt.timezone.utc) + dt.timedelta(hours=4)).isoformat()
    assert AppleSession("a@b.com", token="t", expiry=past).is_token_expired() is True
    assert AppleSession("a@b.com", token="t", expiry=future).is_token_expired() is False

    email = "lockout-test@example.com"
    _clear_lockout_guard(email)
    _check_lockout_guard(email)
    _trip_lockout_guard(email, -36607)
    with pytest.raises(AppleAuthError, match="Lockout protection active"):
        _check_lockout_guard(email)
    _clear_lockout_guard(email)

    bare = b"<dict><key>adsid</key><string>001-test</string></dict>"
    parsed = _load_apple_plist(bare, "unit-test")
    assert parsed["adsid"] == "001-test"


def test_fastapi_endpoints_cors_origin_guard_and_ssrf_protection():
    assert is_allowed_origin("http://127.0.0.1:18420") is True
    assert is_allowed_origin("http://tauri.localhost") is True
    assert is_allowed_origin("https://evil.example") is False

    with TestClient(app) as client:
        r = client.get("/api/health")
        assert r.status_code == 200
        assert r.json()["status"] == "ok"

        r_set = client.get("/api/shield/settings")
        assert r_set.status_code == 200
        assert "refresh_threshold_hours" in r_set.json()["settings"]

        r_id = client.get("/api/anisette/identity")
        assert r_id.status_code == 200
        assert r_id.json()["mode"] == "private_v3"

        # External origin must be blocked on state-changing requests
        r_cors = client.post(
            "/api/shield/refresh-all",
            headers={"Origin": "https://evil.example"},
        )
        assert r_cors.status_code == 403

        # SSRF protection rejects non-GitHub ecosystem download URLs
        r_bad = client.post(
            "/api/zeropc/download-ipa",
            json={"url": "http://127.0.0.1:18420/api/health", "filename": "bad.ipa"},
        )
        assert r_bad.status_code == 400


def test_pure_python_srp_and_portal_name_sanitization():
    import core.apple_gsa as gsa_mod

    # Must always use pure-Python SRP so clean Windows PCs without OpenSSL on PATH never crash
    assert gsa_mod.srp.__name__ == "srp._pysrp"
    assert gsa_mod._sanitize_portal_name("آيفون مصطفى", fallback="SignForge iPhone") == "SignForge iPhone"
    assert gsa_mod._sanitize_portal_name("User's iPhone (17)!") == "User s iPhone 17"


def test_prefix_wildcard_entitlements_and_fail_closed_cert_matching():
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        p12_path, _ = _make_test_p12_and_profile(tmp, wildcard=True, match_cert=True)
        now = dt.datetime.now(dt.timezone.utc)
        profile_plist = {
            "Name": "Prefix Wildcard Dev",
            "UUID": "22222222-3333-4444-5555-666666666666",
            "TeamName": "SignForge Labs",
            "TeamIdentifier": ["TEAM123456"],
            "ApplicationIdentifierPrefix": ["TEAM123456"],
            "AppIDName": "Prefix Wildcard",
            "CreationDate": now,
            "ExpirationDate": now + dt.timedelta(days=365),
            "ProvisionedDevices": [SAMPLE_UDID],
            "DeveloperCertificates": [],
            "Entitlements": {
                "application-identifier": "TEAM123456.com.company.*",
                "keychain-access-groups": ["TEAM123456.com.company.*"],
                "com.apple.developer.team-identifier": "TEAM123456",
            },
        }
        mp_prefix = tmp / "prefix.mobileprovision"
        mp_prefix.write_bytes(b"\x30\x82\x01\x00" + plistlib.dumps(profile_plist, fmt=plistlib.FMT_XML))

        # Prefix wildcard must NOT double 'com.company.' -> 'TEAM123456.com.company.myapp'
        ent_out = tmp / "prefix_ent.plist"
        extract_entitlements_xml(mp_prefix, ent_out, bundle_id="com.company.myapp")
        ent = plistlib.loads(ent_out.read_bytes())
        assert ent["application-identifier"] == "TEAM123456.com.company.myapp"
        assert ent["keychain-access-groups"] == ["TEAM123456.com.company.myapp"]

        # Fail-closed matching: empty fingerprints MUST return False
        p12_info = parse_p12(p12_path.read_bytes(), "testpass123")
        mp_info = parse_mobileprovision(mp_prefix.read_bytes())
        assert verify_p12_matches_profile(p12_info, mp_info) is False
        assert verify_p12_matches_profile({"sha1_fingerprint": ""}, {"certificate_sha1_fingerprints": []}) is False

        # Explicit (non-wildcard) profile must NOT inject 128 LiveContainer keychain groups
        _, mp_explicit = _make_test_p12_and_profile(tmp, wildcard=False, match_cert=True)
        ent_explicit = tmp / "explicit_ent.plist"
        extract_entitlements_xml(
            mp_explicit,
            ent_explicit,
            bundle_id="com.example.sampleapp",
            livecontainer_keychain_groups=True,
        )
        ent_ex = plistlib.loads(ent_explicit.read_bytes())
        assert len(ent_ex["keychain-access-groups"]) == 1


def test_signer_zip_slip_appledouble_readonly_and_symlinks():
    import stat
    from core.signer import SigningError, _safe_extract_zip, _zip_payload

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)

        # 1. Zip Slip path traversal MUST be rejected
        evil_zip = tmp / "evil.ipa"
        with zipfile.ZipFile(evil_zip, "w") as zf:
            zf.writestr("../../escaped.txt", b"pwned")
        with zipfile.ZipFile(evil_zip, "r") as zf:
            with pytest.raises(SigningError, match="Unsafe ZIP member path"):
                _safe_extract_zip(zf, tmp / "extract_evil")

        # 2. AppleDouble macOS junk ignored by inspect_ipa + Unix symlinks preserved cleanly on roundtrip
        sym_zip = tmp / "sym.ipa"
        with zipfile.ZipFile(sym_zip, "w") as zf:
            zf.writestr("Payload/._SampleApp.app/Info.plist", b"junk")
            zf.writestr("Payload/SampleApp.app/Info.plist", plistlib.dumps({"CFBundleIdentifier": "com.example.sym"}))
            zf.writestr("Payload/SampleApp.app/SampleApp", _make_minimal_arm64_macho())
            sym_zi = zipfile.ZipInfo("Payload/SampleApp.app/Current")
            sym_zi.create_system = 3
            sym_zi.external_attr = (stat.S_IFLNK | 0o777) << 16
            zf.writestr(sym_zi, b"Info.plist")

        # inspect_ipa ignores ._SampleApp.app AppleDouble entries
        meta = inspect_ipa(sym_zip)
        assert meta["bundle_id"] == "com.example.sym"

        extract_dir = tmp / "extract_sym"
        extract_dir.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(sym_zip, "r") as zf:
            symlinks = _safe_extract_zip(zf, extract_dir)
        assert "Payload/SampleApp.app/Current" in symlinks

        repacked = tmp / "repacked.ipa"
        _zip_payload(extract_dir, repacked, main_executable="SampleApp", symlinks=symlinks)
        with zipfile.ZipFile(repacked, "r") as zf:
            zi = zf.getinfo("Payload/SampleApp.app/Current")
            assert stat.S_ISLNK(zi.external_attr >> 16)
            assert zf.read("Payload/SampleApp.app/Current") == b"Info.plist"


def test_corrupted_cgbi_png_never_crashes_inspect_ipa():
    # Truncated CgBI PNG & bogus dimensions must fall back cleanly without raising
    corrupt_cgbi = b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 4) + b"CgBI" + b"\x00\x00\x00\x00" + b"\x00\x00\x00\x00" + b"\xFF\xFF"
    out = uncrush_ios_png(corrupt_cgbi)
    assert out == corrupt_cgbi


def test_7460_revokes_only_one_cert_and_2fa_error_parsing():
    import core.apple_gsa as gsa_mod
    import httpx

    # 1. Error 7460 must revoke ONLY ONE cert (preferring 'SignForge PC'), never all team certs!
    sess = AppleSession(email="dev@example.com", adsid="001-ADSID", token="FAKE-TOKEN")
    revoked: list[str] = []
    submit_attempts = 0
    ca_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)

    async def _mock_portal(endpoint: str, extra: dict[str, Any] | None = None) -> dict[str, Any]:
        nonlocal submit_attempts
        if endpoint == "ios/submitDevelopmentCSR.action":
            submit_attempts += 1
            if submit_attempts == 1:
                raise AppleAuthError("Apple Developer Portal error (7460): Maximum number of certificates generated")
            # Sign a certificate using the actual public key from the submitted CSR
            csr = x509.load_pem_x509_csr(str((extra or {})["csrContent"]).encode("ascii"))
            now = dt.datetime.now(dt.timezone.utc)
            signed_cert = (
                x509.CertificateBuilder()
                .subject_name(csr.subject)
                .issuer_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Apple WWDR Test CA")]))
                .public_key(csr.public_key())
                .serial_number(x509.random_serial_number())
                .not_valid_before(now - dt.timedelta(minutes=5))
                .not_valid_after(now + dt.timedelta(days=7))
                .sign(ca_key, hashes.SHA256())
            )
            return {"certRequest": {"certContent": signed_cert.public_bytes(serialization.Encoding.DER)}}
        if endpoint == "ios/listAllDevelopmentCerts.action":
            return {
                "certificates": [
                    {"serialNumber": "AAA111", "machineName": "MacBook Pro"},
                    {"serialNumber": "BBB222", "machineName": "SignForge PC"},
                    {"serialNumber": "CCC333", "machineName": "Workstation"},
                ]
            }
        if endpoint == "ios/revokeDevelopmentCert.action":
            revoked.append(str((extra or {}).get("serialNumber")))
            return {"resultCode": 0}
        return {}

    sess._portal_request = _mock_portal  # type: ignore[method-assign]
    with tempfile.TemporaryDirectory() as td:
        p12_out = Path(td) / "dev.p12"
        asyncio.run(sess.create_dev_certificate_p12("TEAM123", p12_out, "pw123"))
        assert p12_out.is_file()
    assert revoked == ["BBB222"], f"Expected only SignForge PC cert revoked, got {revoked}"

    # 2. HTTP 409 with Apple error -21669 in submit_2fa_code (GET plist) & submit_sms_2fa_code (POST JSON)
    class _FakeResp:
        def __init__(self, status_code: int, content: bytes, json_body: dict[str, Any] | None = None):
            self.status_code = status_code
            self.content = content
            self._json = json_body

        def json(self):
            return self._json or {}

    class _FakeClient:
        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def get(self, *args, **kwargs):
            plist_body = plistlib.dumps({"Status": {"ec": -21669, "em": "Incorrect verification code"}})
            return _FakeResp(409, plist_body)

        async def post(self, *args, **kwargs):
            j = {"serviceErrors": [{"code": "-21669", "message": "Incorrect SMS code"}]}
            return _FakeResp(409, b'{"serviceErrors":[{"code":"-21669"}]}', j)

    sess2 = AppleSession(email="dev@example.com")

    async def _fake_ani():
        return ({"X-MMe-Client-Info": "<MacBookPro13,3>"}, "test-v3")

    sess2._fresh_private_anisette = _fake_ani  # type: ignore[method-assign]
    orig_client = gsa_mod.httpx.AsyncClient
    gsa_mod.httpx.AsyncClient = lambda *a, **kw: _FakeClient()  # type: ignore[assignment]
    try:
        pending = {"adsid": "001-ADSID", "idms_token": "TOK"}
        with pytest.raises(gsa_mod.AppleTwoFactorInvalidCodeError):
            asyncio.run(sess2.submit_2fa_code(pending, "000000", "pw"))
        with pytest.raises(gsa_mod.AppleTwoFactorInvalidCodeError):
            asyncio.run(sess2.submit_sms_2fa_code(pending, "000000", 1, "pw"))
    finally:
        gsa_mod.httpx.AsyncClient = orig_client  # type: ignore[assignment]


def test_pipeline_team_selection_filename_sanitization_and_db_recovery():
    from core.pipeline import _safe_filename_stem, pick_preferred_team

    teams = [
        {"teamId": "FREE001", "name": "Personal Team", "type": "Individual", "memberships": [{"name": "Free Provisioning"}]},
        {"teamId": "PAID999", "name": "Acme Corp", "type": "Company/Organization", "memberships": [{"name": "iOS Developer"}]},
    ]
    chosen, acc_type, max_ids = pick_preferred_team(teams)
    assert chosen["teamId"] == "PAID999"
    assert acc_type == "developer"
    assert max_ids == 999

    stem = _safe_filename_stem("../../../bad:name*?.ipa")
    assert ".." not in stem and "/" not in stem and ":" not in stem and "*" not in stem

    with tempfile.TemporaryDirectory() as td:
        test_db = Database(Path(td) / "recovery.db")
        app_row = test_db.upsert_tracked_app(
            {
                "device_udid": SAMPLE_UDID,
                "device_name": "iPhone",
                "bundle_id": "com.example.stuck",
                "display_name": "StuckApp",
                "version": "1.0",
                "signing_mode": "certificate",
                "cert_id": "cert-123",
                "auto_refresh": True,
                "last_refresh_status": "refreshing",
                "expires_at": (dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=5)).isoformat(),
            }
        )
        job = test_db.create_job("sideload", {"test": True})
        test_db.update_job(job["id"], status="running", stage="signing", progress=50)

        # Crash recovery resets stuck refreshing apps & active jobs
        test_db.recover_interrupted_state()
        assert test_db.get_tracked_app(app_row["id"])["last_refresh_status"] == "active"
        assert test_db.get_job(job["id"])["status"] == "failed"

        # Terminal job status cannot be reverted back to running by a late update
        job2 = test_db.create_job("sideload", {})
        test_db.update_job(job2["id"], status="completed", stage="done", progress=100)
        test_db.update_job(job2["id"], status="running", stage="late", progress=80)
        assert test_db.get_job(job2["id"])["status"] == "completed"

        # Pausing auto_refresh when a certificate is deleted
        test_db.pause_auto_refresh_for_cert("cert-123")
        assert test_db.get_tracked_app(app_row["id"])["auto_refresh"] is False


def test_security_host_header_ws_origin_settings_validation_and_windowless_stdio():
    import sys
    from api.routes import _is_local_ws_origin
    from main import _ensure_stdio_for_windowless_exe, is_allowed_host

    assert is_allowed_host("127.0.0.1:18420") is True
    assert is_allowed_host("localhost:18420") is True
    assert is_allowed_host("evil.example:18420") is False

    # WebSocket origin prefix bypass MUST be rejected
    assert _is_local_ws_origin("http://127.0.0.1:18420") is True
    assert _is_local_ws_origin("http://tauri.localhost") is True
    assert _is_local_ws_origin("http://localhost.evil.com") is False
    assert _is_local_ws_origin("http://127.0.0.1.evil.com:18420") is False

    with TestClient(app) as client:
        # DNS rebinding Host guard
        r_host = client.get("/api/health", headers={"Host": "evil.example:18420"})
        assert r_host.status_code == 403

        # Unknown /api/* must return 404, not SPA index.html
        r_404 = client.get("/api/definitely-does-not-exist")
        assert r_404.status_code == 404

        # Settings Pydantic validation rejects bad types & SSRF Anisette URLs
        r_bad_type = client.patch("/api/shield/settings", json={"check_interval_seconds": "not-an-int"})
        assert r_bad_type.status_code == 422

        r_ssrf = client.patch("/api/shield/settings", json={"anisette_url": "http://169.254.169.254/latest"})
        assert r_ssrf.status_code == 422

    # Windowless PyInstaller console=False stdio guard must never leave sys.stdout/stderr as None
    orig_out, orig_err = sys.stdout, sys.stderr
    try:
        sys.stdout = None  # type: ignore[assignment]
        sys.stderr = None  # type: ignore[assignment]
        _ensure_stdio_for_windowless_exe()
        assert sys.stdout is not None and sys.stderr is not None
        assert sys.stdout.isatty() is False
        assert sys.stderr.isatty() is False
    finally:
        try:
            if sys.stdout and sys.stdout is not orig_out:
                sys.stdout.close()
        except Exception:
            pass
        sys.stdout, sys.stderr = orig_out, orig_err


def test_v102_session_dpapi_safe_json_toast_and_port_guard():
    import sqlite3
    from core.apple_gsa import dump_session_json, load_session_json
    from core.auto_refresh import _sanitize_ps_toast
    from core.config import _parse_backend_port

    # 1. Session JSON is protected at rest (DPAPI on Windows) AND still loads legacy plaintext JSON
    raw_session = {"email": "dev@example.com", "adsid": "001-ADSID", "token": "SECRET-GS-TOKEN"}
    protected = dump_session_json(raw_session)
    assert "SECRET-GS-TOKEN" not in protected
    assert protected.startswith(("dpapi:", "aesgcm:", "plain:"))
    assert load_session_json(protected) == raw_session
    # Legacy plaintext JSON backward-compatibility
    assert load_session_json('{"token":"LEGACY-TOK","adsid":"001"}') == {"token": "LEGACY-TOK", "adsid": "001"}
    # Non-dict / corrupt JSON returns empty dict safely
    assert load_session_json("[1, 2, 3]") == {}
    assert load_session_json("{bad-json") == {}

    # 2. Corrupted token expiry fails closed (expired=True)
    assert AppleSession("a@b.com", token="tok", expiry="not-a-date").is_token_expired() is True

    # 3. Corrupted JSON column in SQLite never crashes list/get calls
    with tempfile.TemporaryDirectory() as td:
        db_file = Path(td) / "corrupt.db"
        test_db = Database(db_file)
        job = test_db.create_job("sideload", {"ok": True})
        conn = sqlite3.connect(str(db_file))
        conn.execute("UPDATE jobs SET logs_json = '{corrupt' WHERE id = ?", (job["id"],))
        conn.commit()
        conn.close()
        loaded = test_db.get_job(job["id"])
        assert loaded is not None and loaded["logs"] == []

    # 4. Windows toast sanitizer preserves '&' without literal '&amp;' while stripping PS metachars
    assert _sanitize_ps_toast("Tom & Jerry's $App`1") == "Tom & Jerry s App 1"

    # 5. Non-numeric SIGNFORGE_PORT falls back cleanly to 18420
    prev_port = os.environ.get("SIGNFORGE_PORT")
    try:
        os.environ["SIGNFORGE_PORT"] = "not-a-port"
        assert _parse_backend_port() == 18420
        os.environ["SIGNFORGE_PORT"] = "99999"
        assert _parse_backend_port() == 18420
        os.environ["SIGNFORGE_PORT"] = "18425"
        assert _parse_backend_port() == 18425
    finally:
        if prev_port is None:
            os.environ.pop("SIGNFORGE_PORT", None)
        else:
            os.environ["SIGNFORGE_PORT"] = prev_port


def test_v103_direct_wifi_mdns_query_and_dpapi_lockdown_cache():
    import core.device_manager as dm

    # 1. mDNS PTR query carries _apple-mobdev2 wire label and unicast-response flag 0x8001
    pkt = dm._build_mdns_ptr_query("_apple-mobdev2._tcp.local")
    assert b"\x0e_apple-mobdev2\x04_tcp\x05local\x00" in pkt
    assert pkt.endswith(struct.pack("!HH", 12, 0x8001))

    # 2. Dashless UDID normalization
    assert dm._norm_udid("00008120-0000000000000001") == "000081200000000000000001"

    # 3. DPAPI-protected Lockdown pair record cache roundtrip (isolated temp dir)
    orig_cache_dir = dm._LOCKDOWN_CACHE_DIR
    try:
        with tempfile.TemporaryDirectory() as td:
            dm._LOCKDOWN_CACHE_DIR = Path(td)
            fake_pr = {
                "UDID": SAMPLE_UDID,
                "HostID": "TEST-HOST-ID-9999",
                "RootCertificate": b"FAKE-CERT-BYTES",
                "WiFiMACAddress": "aa:bb:cc:dd:ee:ff",
            }
            dm._cache_pair_record(SAMPLE_UDID, fake_pr)
            dpapi_file = Path(td) / f"{SAMPLE_UDID}.dpapi"
            assert dpapi_file.is_file()
            raw_txt = dpapi_file.read_text(encoding="utf-8")
            assert "TEST-HOST-ID-9999" not in raw_txt
            loaded = dm._load_known_pair_records()
            norm = dm._norm_udid(SAMPLE_UDID)
            assert norm in loaded
            assert loaded[norm][0] == SAMPLE_UDID
            assert loaded[norm][1]["HostID"] == "TEST-HOST-ID-9999"
    finally:
        dm._LOCKDOWN_CACHE_DIR = orig_cache_dir


def test_install_signed_ipa_single_heartbeat_resumable_and_ignores_cleanup_disconnect():
    import core.device_manager as dm

    events: list[str] = []
    remote_store: dict[str, bytearray] = {}
    write_calls = 0

    class _FakeClient:
        def __init__(self, idx: int):
            self.idx = idx

        async def __aenter__(self):
            events.append(f"connect:{self.idx}")
            return self

        async def __aexit__(self, *args):
            events.append(f"close:{self.idx}")
            return False

    class _FakeAfc:
        def __init__(self, client):
            self.client = client
            self._open_path = ""

        async def __aenter__(self):
            events.append(f"afc_open:{self.client.idx}")
            return self

        async def __aexit__(self, *args):
            events.append(f"afc_close:{self.client.idx}")
            return False

        async def makedirs(self, path: str):
            events.append("afc_makedirs")

        async def listdir(self, path: str):
            return [".", "..", "stale_old.ipa"]

        async def stat(self, path: str):
            if path not in remote_store:
                raise FileNotFoundError(path)
            return {"st_size": len(remote_store[path])}

        async def fopen(self, path: str, mode: str):
            self._open_path = path
            events.append(f"afc_fopen:{mode}")
            if mode == "w":
                remote_store[path] = bytearray()
            else:
                remote_store.setdefault(path, bytearray())
            return 1

        async def fwrite(self, handle: int, chunk: bytes, chunk_size: int = 0):
            nonlocal write_calls
            write_calls += 1
            remote_store[self._open_path].extend(chunk)
            # Simulate transient Wi-Fi drop after first chunk on attempt 1!
            if write_calls == 1:
                raise ConnectionResetError("Connection was terminated abruptly.")

        async def fclose(self, handle: int):
            events.append("afc_fclose")

        async def rm_single(self, remote_path: str, force: bool = True):
            events.append("afc_rm_single")
            if not remote_path.endswith("stale_old.ipa"):
                raise ConnectionResetError("Connection was terminated abruptly.")

    class _FakeInstaller:
        def __init__(self, client):
            self.client = client

        async def __aenter__(self):
            events.append(f"inst_open:{self.client.idx}")
            return self

        async def __aexit__(self, *args):
            events.append(f"inst_close:{self.client.idx}")
            return False

        async def send_package(self, cmd, options, handler, remote_path):
            events.append(f"send_package:{cmd}:pkg={options.get('PackageType')}")
            assert dm._norm_udid(SAMPLE_UDID) in dm._ACTIVE_WIFI_OPS
            if handler:
                handler(50)
                handler(100)

    counter = 0

    async def _fake_connect(udid=None, connection_type=None, *, autopair=False, timeout=8.0):
        nonlocal counter
        counter += 1
        return _FakeClient(counter)

    orig_conn, orig_afc, orig_inst = dm._connect_lockdown, dm.AfcService, dm.InstallationProxyService
    dm._connect_lockdown = _fake_connect  # type: ignore[assignment]
    dm.AfcService = _FakeAfc  # type: ignore[assignment]
    dm.InstallationProxyService = _FakeInstaller  # type: ignore[assignment]
    pcts: list[int] = []
    try:
        with tempfile.TemporaryDirectory() as td:
            ipa = Path(td) / "big.ipa"
            # Two chunks (> 256 KB) to exercise mid-upload disconnect -> resume in 'a' mode!
            payload_bytes = b"A" * (300 * 1024)
            ipa.write_bytes(payload_bytes)
            asyncio.run(dm.install_signed_ipa(SAMPLE_UDID, ipa, progress_cb=pcts.append))
    finally:
        dm._connect_lockdown, dm.AfcService, dm.InstallationProxyService = orig_conn, orig_afc, orig_inst

    assert pcts == [50, 100]
    assert dm._norm_udid(SAMPLE_UDID) not in dm._ACTIVE_WIFI_OPS
    assert "afc_fopen:w" in events and "afc_fopen:a" in events
    assert "send_package:Install:pkg=Developer" in events
    # Verify final assembled bytes on iOS equal exact source IPA bytes
    assert any(bytes(v) == payload_bytes for v in remote_store.values())


def test_v106_db_migration_preserves_custom_anisette_partial_upsert_and_atomic_delete():
    import sqlite3

    with tempfile.TemporaryDirectory() as td:
        db_file = Path(td) / "v106.db"
        # 1. Seed a custom anisette_servers list containing new.ani.sidestore.io + custom server
        test_db = Database(db_file)
        custom_servers = ["https://my-private.example.com", "https://new.ani.sidestore.io"]
        test_db.update_settings({"anisette_servers": custom_servers})
        # Re-open Database (triggers _init_schema migration); custom list MUST NOT be clobbered!
        test_db2 = Database(db_file)
        assert test_db2.get_settings()["anisette_servers"] == custom_servers

        # Legacy dead exact host https://ani.sidestore.io IS migrated while keeping custom mirror
        test_db2.update_settings({"anisette_servers": ["https://ani.sidestore.io", "https://custom.example.org"]})
        test_db3 = Database(db_file)
        migrated = test_db3.get_settings()["anisette_servers"]
        assert "https://ani.sidestore.io" not in migrated
        assert "https://custom.example.org" in migrated

        # 2. Partial/empty upsert_account MUST preserve DPAPI blob, session_json, developer type, and quota
        acc = test_db3.upsert_account(
            email="paid@example.com",
            team_id="TEAMPAID99",
            team_name="Paid Org",
            account_type="developer",
            encrypted_secret_blob="dpapi:FAKEBLOB",
            session_json="dpapi:FAKESESS",
            app_ids_used=4,
            app_ids_max=999,
        )
        test_db3.upsert_account(
            email="paid@example.com",
            team_id="",
            encrypted_secret_blob="",
            session_json="",
        )
        raw_acc = test_db3.get_account(acc["id"])
        assert raw_acc is not None
        assert raw_acc["team_id"] == "TEAMPAID99"
        assert raw_acc["account_type"] == "developer"
        assert raw_acc["encrypted_secret_blob"] == "dpapi:FAKEBLOB"
        assert raw_acc["session_json"] == "dpapi:FAKESESS"
        assert raw_acc["app_ids_max"] == 999

        # 3. list_tracked_apps puts NULL expires_at LAST, and delete_account atomically pauses auto_refresh
        soon_iso = (dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=2)).isoformat()
        app_null = test_db3.upsert_tracked_app(
            {
                "device_udid": SAMPLE_UDID,
                "bundle_id": "com.example.nullexp",
                "display_name": "NullExp",
                "signing_mode": "apple_id",
                "account_id": acc["id"],
                "auto_refresh": True,
                "expires_at": None,
            }
        )
        app_soon = test_db3.upsert_tracked_app(
            {
                "device_udid": SAMPLE_UDID,
                "bundle_id": "com.example.soon",
                "display_name": "SoonExp",
                "signing_mode": "apple_id",
                "account_id": acc["id"],
                "auto_refresh": True,
                "expires_at": soon_iso,
            }
        )
        ordered = test_db3.list_tracked_apps()
        assert [a["id"] for a in ordered] == [app_soon["id"], app_null["id"]]

        assert test_db3.delete_account(acc["id"]) is True
        assert test_db3.get_tracked_app(app_soon["id"])["auto_refresh"] is False
        assert test_db3.get_tracked_app(app_null["id"])["auto_refresh"] is False

        # 4. Terminal job cannot have result/error overwritten by late updates
        job = test_db3.create_job("sideload", {})
        test_db3.update_job(job["id"], status="completed", stage="done", progress=100, result={"ok": True})
        test_db3.update_job(job["id"], status="failed", error="late error", result={"ok": False})
        final_job = test_db3.get_job(job["id"])
        assert final_job is not None
        assert final_job["status"] == "completed"
        assert final_job["result"] == {"ok": True}
        assert final_job["error"] is None
        assert sqlite3.connect(str(db_file)).close() is None


def test_v106_apple_gsa_long_email_csr_lockout_persistence_and_4th_2fa_guard():
    import core.apple_gsa as gsa

    # 1. Non-dict plist raises AppleAuthError cleanly
    try:
        gsa._load_apple_plist(b"<array><string>bad</string></array>", "test")
        assert False, "Expected AppleAuthError for array plist"
    except gsa.AppleAuthError:
        pass

    # 2. 60+ char Apple ID email CSR must truncate CN <= 64 chars (RFC 5280) and succeed
    long_email = "very.long.developer.account.name.with.sixty.plus.chars@example.com"
    assert len(f"SignForge ({long_email})") > 64

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        orig_app_dir = gsa.APP_DATA_DIR
        gsa.APP_DATA_DIR = tmp
        try:
            # Build a real dummy X.509 DER cert returned by mocked submitDevelopmentCSR
            from cryptography.hazmat.primitives.asymmetric import rsa as _rsa
            from cryptography import x509 as _x509
            from cryptography.x509.oid import NameOID as _NameOID
            from cryptography.hazmat.primitives import hashes as _hashes, serialization as _ser

            seen_csr_cn: list[str] = []

            async def _fake_portal(self, endpoint, extra=None):
                assert endpoint == "ios/submitDevelopmentCSR.action"
                csr_obj = _x509.load_pem_x509_csr(extra["csrContent"].encode("ascii"))
                cn = csr_obj.subject.get_attributes_for_oid(_NameOID.COMMON_NAME)[0].value
                seen_csr_cn.append(str(cn))
                # Sign a valid cert matching the CSR public key
                ca_key = _rsa.generate_private_key(65537, 2048)
                now = dt.datetime.now(dt.timezone.utc)
                cert = (
                    _x509.CertificateBuilder()
                    .subject_name(csr_obj.subject)
                    .issuer_name(_x509.Name([_x509.NameAttribute(_NameOID.COMMON_NAME, "Mock CA")]))
                    .public_key(csr_obj.public_key())
                    .serial_number(_x509.random_serial_number())
                    .not_valid_before(now - dt.timedelta(minutes=5))
                    .not_valid_after(now + dt.timedelta(days=7))
                    .sign(ca_key, _hashes.SHA256())
                )
                return {"certRequest": {"certContent": cert.public_bytes(_ser.Encoding.DER)}}

            sess = gsa.AppleSession(long_email, adsid="A", token="T")
            orig_pr = gsa.AppleSession._portal_request
            gsa.AppleSession._portal_request = _fake_portal  # type: ignore[assignment]
            try:
                out_p12 = asyncio.run(sess.create_dev_certificate_p12("TEAM01", tmp / "dev.p12", "pw123"))
                assert out_p12.is_file()
                assert seen_csr_cn and len(seen_csr_cn[0]) <= 64
            finally:
                gsa.AppleSession._portal_request = orig_pr

            # 3. LockoutGuard persists to disk across in-memory cache wipe
            guard_email = "persist.guard@example.com"
            gsa._clear_lockout_guard(guard_email)
            gsa._trip_lockout_guard(guard_email, -22421)
            gsa._COOLDOWN_UNTIL.clear()
            assert (tmp / "lockout_guard.json").is_file()
            try:
                gsa._check_lockout_guard(guard_email)
                assert False, "Expected persisted LockoutGuard block"
            except gsa.AppleAuthError as exc:
                assert "Lockout protection active" in str(exc)
            gsa._clear_lockout_guard(guard_email)
            gsa._check_lockout_guard(guard_email)

            # 4. 4th consecutive -21669 wrong 2FA code trips LockoutGuard
            tfa_email = "wrong2fa@example.com"
            gsa._clear_lockout_guard(tfa_email)
            assert gsa._record_wrong_2fa_attempt(tfa_email) is False
            assert gsa._record_wrong_2fa_attempt(tfa_email) is False
            assert gsa._record_wrong_2fa_attempt(tfa_email) is False
            assert gsa._record_wrong_2fa_attempt(tfa_email) is True
            try:
                gsa._check_lockout_guard(tfa_email)
                assert False, "Expected LockoutGuard after 4th wrong 2FA code"
            except gsa.AppleAuthError:
                pass
            gsa._clear_lockout_guard(tfa_email)
        finally:
            gsa.APP_DATA_DIR = orig_app_dir


def test_v106_cert_manager_prefix_wildcard_lc_guard_and_bundle_mismatch():
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        p12_path, _ = _make_test_p12_and_profile(tmp, wildcard=True, match_cert=True)

        # Prefix wildcard profile for com.company.* (NOT full wildcard TEAM123456.*)
        prefix_plist = {
            "Name": "Company Prefix Profile",
            "UUID": "PREFIX-UUID",
            "TeamIdentifier": ["TEAM123456"],
            "ApplicationIdentifierPrefix": ["TEAM123456"],
            "TimeToLive": 7,
            "ExpirationDate": dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=7),
            "Entitlements": {
                "application-identifier": "TEAM123456.com.company.*",
                "com.apple.developer.team-identifier": "TEAM123456",
                "keychain-access-groups": ["TEAM123456.com.company.*"],
            },
        }
        prefix_mp = tmp / "prefix.mobileprovision"
        prefix_mp.write_bytes(b"FAKECMS" + plistlib.dumps(prefix_plist, fmt=plistlib.FMT_XML))

        # Missing CreationDate falls back to TimeToLive <= 10 -> is_free_7day=True
        meta = parse_mobileprovision(prefix_mp.read_bytes())
        assert meta["is_free_7day"] is True
        p12_meta = parse_p12(p12_path.read_bytes(), "testpass123")
        assert p12_meta["is_not_yet_valid"] is False

        # Matching bundle ID expands cleanly AND does NOT inject 128 LiveContainer groups
        out_ok = tmp / "ent_ok.plist"
        extract_entitlements_xml(
            prefix_mp, out_ok, bundle_id="com.company.app", livecontainer_keychain_groups=True
        )
        ent_ok = plistlib.loads(out_ok.read_bytes())
        assert ent_ok["application-identifier"] == "TEAM123456.com.company.app"
        assert ent_ok["keychain-access-groups"] == ["TEAM123456.com.company.app"]

        # Mismatched bundle ID MUST raise ValueError
        try:
            extract_entitlements_xml(prefix_mp, tmp / "ent_bad.plist", bundle_id="com.other.app")
            assert False, "Expected ValueError on mismatched prefix-wildcard bundle ID"
        except ValueError:
            pass

        # Explicit profile mismatch MUST raise ValueError
        _, explicit_mp = _make_test_p12_and_profile(tmp, wildcard=False, match_cert=True)
        try:
            extract_entitlements_xml(explicit_mp, tmp / "ent_exp_bad.plist", bundle_id="com.wrong.clone")
            assert False, "Expected ValueError on mismatched explicit bundle ID"
        except ValueError:
            pass

        # Empty new_password refused unless allow_unencrypted=True
        try:
            repack_p12_with_password(p12_path, "testpass123", "")
            assert False, "Expected ValueError when repacking unencrypted P12 by default"
        except ValueError:
            pass


def test_v106_ipa_studio_resilience_bplist_fat64_arm64e_and_watch_slots():
    from core.ipa_studio import dump_plist_preserving_format, parse_macho_architectures, patch_app_bundle

    # 1. FAT64 (0xCAFEBABF, 32-byte records) with arm64e (subtype 2) + arm64_32
    fat64 = struct.pack(">II", 0xCAFEBABF, 2)
    fat64 += struct.pack(">IIQQII", 0x0100000C, 2, 0, 0, 0, 0)
    fat64 += struct.pack(">IIQQII", 0x0200000C, 1, 0, 0, 0, 0)
    assert parse_macho_architectures(fat64) == ["arm64e", "arm64_32"]

    # 2. Binary plist preservation & XML-disallowed control char fallback
    raw_bplist = plistlib.dumps({"CFBundleIdentifier": "com.example.bin"}, fmt=plistlib.FMT_BINARY)
    out_bin = dump_plist_preserving_format(raw_bplist, {"CFBundleIdentifier": "com.example.bin2"})
    assert out_bin.startswith(b"bplist00")
    out_ctrl = dump_plist_preserving_format(b"<?xml", {"Ctrl": "hello\x07world"})
    assert plistlib.loads(out_ctrl)["Ctrl"] == "hello\x07world"

    # 3. inspect_ipa tolerates scalar UIDeviceFamily, non-dict CFBundleIcons, and counts Watch + Watch PlugIns
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        ipa = tmp / "weird.ipa"
        weird_info = {
            "CFBundleIdentifier": "com.example.weird",
            "CFBundleDisplayName": "WeirdApp",
            "CFBundleExecutable": "WeirdApp",
            "UIDeviceFamily": 1,
            "UISupportedDevices": "iPhone17,1",
            "CFBundleIcons": "not-a-dict",
        }
        with zipfile.ZipFile(ipa, "w") as zf:
            zf.writestr("Payload/WeirdApp.app/Info.plist", plistlib.dumps(weird_info, fmt=plistlib.FMT_BINARY))
            # Little-endian 64-bit Mach-O magic is 0xFEEDFACF in host LE (bytes CF FA ED FE)
            zf.writestr("Payload/WeirdApp.app/WeirdApp", struct.pack("<IIII", 0xFEEDFACF, 0x0100000C, 2, 0))
            zf.writestr("Payload/WeirdApp.app/PlugIns/Widget.appex/Info.plist", b"x")
            zf.writestr("Payload/WeirdApp.app/Watch/Companion.app/Info.plist", b"x")
            zf.writestr("Payload/WeirdApp.app/Watch/Companion.app/PlugIns/WatchExt.appex/Info.plist", b"x")

        meta = inspect_ipa(ipa)
        assert meta["architectures"] == ["arm64e"]
        assert meta["device_family"] == [1]
        assert meta["supported_devices"] == ["iPhone17,1"]
        assert meta["has_watch_app"] is True
        assert meta["watch_bundles_count"] == 2
        assert meta["estimated_app_ids_needed"] == 4  # 1 main + 1 plugin + 1 watch app + 1 watch ext

        # 4. patch_app_bundle rejects invalid/missing inject_dylibs
        app_dir = tmp / "WeirdApp.app"
        app_dir.mkdir()
        (app_dir / "Info.plist").write_bytes(raw_bplist)
        try:
            patch_app_bundle(app_dir, {"inject_dylibs": [str(tmp / "missing.dylib")]})
            assert False, "Expected FileNotFoundError for missing dylib"
        except FileNotFoundError:
            pass
        bad_txt = tmp / "bad.txt"
        bad_txt.write_text("nope", encoding="utf-8")
        try:
            patch_app_bundle(app_dir, {"inject_dylibs": [str(bad_txt)]})
            assert False, "Expected ValueError for non-dylib file"
        except ValueError:
            pass


def test_v106_signer_ads_and_actual_zip_bomb_guard():
    from core.signer import SigningError, _safe_extract_zip

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        # 1. NTFS Alternate Data Stream blocked in nested path segment
        ads_zip = tmp / "ads.ipa"
        with zipfile.ZipFile(ads_zip, "w") as zf:
            zf.writestr("Payload/App.app/evil:ads.txt", b"stream")
        with zipfile.ZipFile(ads_zip, "r") as zf:
            try:
                _safe_extract_zip(zf, tmp / "out1")
                assert False, "Expected SigningError for NTFS ADS path"
            except SigningError:
                pass

        # 2. Actual decompressed byte cap enforced even when ZIP header file_size is spoofed small
        import io

        class _SpoofedZip:
            def __init__(self):
                self._info = zipfile.ZipInfo("Payload/App.app/big.bin")
                self._info.file_size = 1  # Spoofed tiny declared size!

            def infolist(self):
                return [self._info]

            def open(self, info, mode="r"):
                return io.BytesIO(b"\x00" * 65536)

        try:
            _safe_extract_zip(_SpoofedZip(), tmp / "out2", max_total_bytes=4096)  # type: ignore[arg-type]
            assert False, "Expected SigningError on actual decompressed bytes exceeding cap"
        except SigningError:
            pass


def test_v106_device_compat_canonical_udid_1yr_expiry_and_package_type_fallback():
    import core.device_manager as dm
    from pymobiledevice3.exceptions import AppInstallError

    # 1. Canonical UDID & extended iOS 14-27 device catalog
    assert dm.canonical_udid("000081200000000000000001") == "00008120-0000000000000001"
    assert dm.canonical_udid("ABCDEF0123456789ABCDEF0123456789ABCDEF01") == "abcdef0123456789abcdef0123456789abcdef01"
    assert dm._parse_ios_version_tuple("27.2.1") == (27, 2, 1)
    assert friendly_model_name("iPhone8,1") == "iPhone 6s"
    assert friendly_model_name("iPhone18,5") == "iPhone 17e"
    assert friendly_model_name("iPad17,3") == "iPad Pro 13-inch (M5)"

    # 2. 1-year cert at 200 hours remaining MUST NOT jump to 100% (eliminates 240h cliff!)
    exp_200h = (dt.datetime.now(dt.timezone.utc) + dt.timedelta(hours=200)).isoformat()
    stats_1yr = compute_expiry_stats(exp_200h, is_free_7day=False)
    assert 1.0 <= stats_1yr["percent_remaining"] <= 5.0

    # 3. install_signed_ipa falls back from PackageType=Developer to {} on AppInstallError
    tried_opts: list[dict] = []

    class _DummyClient:
        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

    class _DummyAfc:
        def __init__(self, client):
            self._sizes: dict[str, int] = {}
            self._cur = ""

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def makedirs(self, path: str):
            pass

        async def listdir(self, path: str):
            return []

        async def stat(self, path: str):
            if path not in self._sizes:
                raise FileNotFoundError(path)
            return {"st_size": self._sizes[path]}

        async def fopen(self, path: str, mode: str):
            self._cur = path
            if mode == "w":
                self._sizes[path] = 0
            else:
                self._sizes.setdefault(path, 0)
            return 1

        async def fwrite(self, handle: int, chunk: bytes, chunk_size: int = 0):
            self._sizes[self._cur] = self._sizes.get(self._cur, 0) + len(chunk)

        async def fclose(self, handle: int):
            pass

        async def rm_single(self, remote_path: str, force: bool = True):
            self._sizes.pop(remote_path, None)

    class _DummyInst:
        def __init__(self, client):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def send_package(self, cmd, options, handler, remote_path):
            tried_opts.append(dict(options))
            if options.get("PackageType") == "Developer":
                raise AppInstallError("Developer PackageType unsupported on legacy/enterprise profile")
            if handler:
                handler(100)

    async def _dummy_connect(udid=None, connection_type=None, *, autopair=False, timeout=8.0):
        return _DummyClient()

    orig_c, orig_a, orig_i = dm._connect_lockdown, dm.AfcService, dm.InstallationProxyService
    dm._connect_lockdown, dm.AfcService, dm.InstallationProxyService = _dummy_connect, _DummyAfc, _DummyInst  # type: ignore[assignment]
    try:
        with tempfile.TemporaryDirectory() as td:
            ipa = Path(td) / "ent.ipa"
            ipa.write_bytes(b"PK\x03\x04dummy")
            asyncio.run(dm.install_signed_ipa(SAMPLE_UDID, ipa, package_type="Developer"))
    finally:
        dm._connect_lockdown, dm.AfcService, dm.InstallationProxyService = orig_c, orig_a, orig_i

    assert tried_opts == [{"PackageType": "Developer"}, {}]
    assert dm._norm_udid(SAMPLE_UDID) not in dm._ACTIVE_WIFI_OPS


def test_v106_config_rcodesign_priority_vault_validation_and_api_bounds():
    import core.config as cfg

    # 1. rcodesign in a later root MUST beat zsign in an earlier root
    ext = ".exe" if sys.platform == "win32" else ""
    with tempfile.TemporaryDirectory() as td:
        r1 = Path(td) / "root1"
        r2 = Path(td) / "root2"
        (r1 / "bin").mkdir(parents=True)
        (r2 / "bin").mkdir(parents=True)
        (r1 / "bin" / f"zsign{ext}").write_bytes(b"z")
        (r2 / "bin" / f"rcodesign{ext}").write_bytes(b"r")

        orig_exe, orig_bundle, orig_bin, orig_proj = cfg.EXE_DIR, cfg.BUNDLE_DIR, cfg.BIN_DIR, cfg.PROJECT_ROOT
        try:
            cfg.EXE_DIR = r1
            cfg.BUNDLE_DIR = r1
            cfg.BIN_DIR = r2
            cfg.PROJECT_ROOT = r2
            kind, path = cfg.find_signer_binary()
            assert kind == "rcodesign"
            assert path is not None and path.endswith(f"rcodesign{ext}")
        finally:
            cfg.EXE_DIR, cfg.BUNDLE_DIR, cfg.BIN_DIR, cfg.PROJECT_ROOT = orig_exe, orig_bundle, orig_bin, orig_proj

    # 2. Vault rejects malformed base64 & empty DPAPI/AES-GCM payloads cleanly
    for bad in ("dpapi:", "dpapi:!!!not-base64!!!", "aesgcm:!!!not-base64!!!", "plain:!!!not-base64!!!"):
        try:
            unprotect_secret(bad)
            assert False, f"Expected ValueError/RuntimeError for {bad}"
        except (ValueError, RuntimeError):
            pass

    # 3. API input bounds and version check
    with TestClient(app) as client:
        from core.config import APP_VERSION
        h = client.get("/api/health").json()
        assert h["version"] == APP_VERSION
        assert client.get("/api/jobs?limit=0").status_code == 422
        assert client.get("/api/jobs?limit=999").status_code == 422
        assert client.post(
            "/api/jobs/sideload",
            json={"ipa_path": "a.ipa", "device_udid": "u", "signing_mode": "invalid_mode"},
        ).status_code == 422
        assert client.patch(
            "/api/shield/apps/fake-id",
            json={"refresh_threshold_hours": 0},
        ).status_code == 422
        assert client.post(
            "/api/accounts/login",
            json={"email": "not-an-email", "password": "secret"},
        ).status_code == 422


def test_v110_companion_bridge_security_and_mobile_detection():
    from core.companion import (
        _AUTH_FAILURES,
        _get_or_create_companion_token,
        _validate_public_https_url,
        build_companion_config_payload,
        build_pairing_uri,
        create_companion_app,
    )
    from core.ipa_studio import detect_special_app_in_ipa

    # 1. Special app detection for SignForge Mobile & SignForge All-in-One Container
    with tempfile.TemporaryDirectory() as td:
        sf_ipa = Path(td) / "SignForge-iOS.ipa"
        info = plistlib.dumps(
            {
                "CFBundleIdentifier": "com.signforge.mobile",
                "CFBundleDisplayName": "SignForge Mobile",
                "CFBundleExecutable": "SignForgeMobile",
                "CFBundleShortVersionString": "1.1.0",
            },
            fmt=plistlib.FMT_XML,
        )
        with zipfile.ZipFile(sf_ipa, "w") as zf:
            zf.writestr("Payload/SignForgeMobile.app/Info.plist", info)
            zf.writestr("Payload/SignForgeMobile.app/SignForgeMobile", b"\xcf\xfa\xed\xfe" + b"\x00" * 32)
        assert detect_special_app_in_ipa(sf_ipa) == "signforge_mobile"

        aio_ipa = Path(td) / "SignForge-AllInOne.ipa"
        lc_info = plistlib.dumps(
            {
                "CFBundleIdentifier": "com.kdt.livecontainer",
                "CFBundleDisplayName": "SignForge",
                "CFBundleExecutable": "LiveContainer",
                "CFBundleShortVersionString": "1.1.0",
            },
            fmt=plistlib.FMT_XML,
        )
        fw_info = plistlib.dumps(
            {
                "CFBundleIdentifier": "com.SideStore.SideStore",
                "CFBundleDisplayName": "SignForge Mobile",
                "CFBundleExecutable": "SignForgeMobile",
                "SFSignForgeEmbedded": True,
            },
            fmt=plistlib.FMT_XML,
        )
        with zipfile.ZipFile(aio_ipa, "w") as zf:
            zf.writestr("Payload/LiveContainer.app/Info.plist", lc_info)
            zf.writestr("Payload/LiveContainer.app/LiveContainer", b"\xcf\xfa\xed\xfe" + b"\x00" * 32)
            zf.writestr("Payload/LiveContainer.app/Frameworks/SideStoreApp.framework/Info.plist", fw_info)
        assert detect_special_app_in_ipa(aio_ipa) == "signforge_allinone"

    # 2. SSRF guard blocks localhost, private LAN IPs, and non-HTTPS schemes
    for bad_url in (
        "http://example.com/app.ipa",
        "https://127.0.0.1/app.ipa",
        "https://192.168.1.10/app.ipa",
        "https://10.0.0.1/app.ipa",
        "https://localhost/app.ipa",
        "https://mybox.local/app.ipa",
    ):
        with pytest.raises(ValueError):
            _validate_public_https_url(bad_url)
    assert _validate_public_https_url("https://github.com/org/repo/releases/download/v1/app.ipa").startswith("https://")

    # 3. Companion Bridge isolated FastAPI app enforces Bearer token & never exposes admin routes
    _AUTH_FAILURES.clear()
    token = _get_or_create_companion_token(rotate=False)
    assert len(token) >= 32
    cfg = build_companion_config_payload(udid=SAMPLE_UDID, ensure_token=True)
    assert cfg["schema_version"] == 2
    assert isinstance(cfg["all_ips"], list)
    uri = build_pairing_uri(cfg)
    assert uri.startswith("signforge://pair?")
    assert "token=" in uri

    c_app = create_companion_app()
    with TestClient(c_app) as c_client:
        # Missing or wrong Bearer token -> 401
        assert c_client.get("/companion/ping").status_code == 401
        assert c_client.get("/companion/ping", headers={"Authorization": "Bearer wrong-token"}).status_code == 401
        # Admin routes must NOT exist on Companion Bridge
        assert c_client.get("/api/health", headers={"Authorization": f"Bearer {token}"}).status_code == 404
        # Valid Bearer token -> 200 and accounts/certs omit secrets
        r_ping = c_client.get("/companion/ping", headers={"Authorization": f"Bearer {token}"})
        assert r_ping.status_code == 200
        ping_data = r_ping.json()
        assert ping_data["ok"] is True
        from core.config import APP_VERSION
        assert ping_data["version"] == APP_VERSION
        assert isinstance(ping_data["all_ips"], list)
        r_acc = c_client.get("/companion/accounts", headers={"Authorization": f"Bearer {token}"})
        assert r_acc.status_code == 200
        for acc in r_acc.json()["accounts"]:
            assert "encrypted_secret_blob" not in acc
            assert "session_json" not in acc
        # Repo sideload URL rejects private IP SSRF even with valid Bearer token
        r_ssrf = c_client.post(
            "/companion/ipa/sideload-url",
            headers={"Authorization": f"Bearer {token}"},
            json={"url": "https://127.0.0.1/evil.ipa", "device_udid": SAMPLE_UDID},
        )
        assert r_ssrf.status_code == 400
    _AUTH_FAILURES.clear()


def test_v140_security_audit_and_liveprocess_preservation():
    """Verify v1.4.0 fixes: settings secret redaction, non-ASCII Bearer, CGNAT SSRF,
    patch_options allowlist, toast env injection safety, keep_plugins LiveProcess, and no UnboundLocalError."""
    from fastapi.testclient import TestClient
    from core.auto_refresh import AutoRefreshDaemon, send_windows_toast
    from core.companion import (
        _AUTH_FAILURES,
        _get_or_create_companion_token,
        _validate_public_https_url,
        create_companion_app,
    )
    from core.db import db
    from core.ipa_studio import patch_app_bundle

    # 1. companion_token_enc MUST never leak via db.get_settings()
    token = _get_or_create_companion_token(rotate=False)
    assert len(token) >= 24
    assert "companion_token_enc" not in db.get_settings()
    assert db.get_raw_setting("companion_token_enc") is not None

    # 2. CGNAT / Tailscale IP (100.64.0.1) is rejected as non-global
    with pytest.raises(ValueError):
        _validate_public_https_url("https://100.64.0.1/app.ipa")

    # 3. Companion Bridge handles non-ASCII Bearer token cleanly (401, not 500) and blocks inject_dylibs
    _AUTH_FAILURES.clear()
    c_app = create_companion_app()
    with TestClient(c_app) as c_client:
        r_non_ascii = c_client.get(
            "/companion/ping",
            headers=[(b"authorization", "Bearer caf\xe9".encode("latin-1"))],
        )
        assert r_non_ascii.status_code == 401

        r_dylib_blocked = c_client.post(
            "/companion/ipa/sideload-url",
            headers={"Authorization": f"Bearer {token}"},
            json={
                "url": "https://github.com/org/repo/releases/download/v1/app.ipa",
                "device_udid": SAMPLE_UDID,
                "patch_options": {"inject_dylibs": ["\\\\attacker\\share\\evil.dylib"]},
            },
        )
        assert r_dylib_blocked.status_code == 422
    _AUTH_FAILURES.clear()

    # 4. send_windows_toast passes user strings purely via env vars (never interpolated into PowerShell script)
    #    and safely no-ops on non-Windows platforms without spawning PowerShell.
    captured: dict[str, Any] = {}
    import core.auto_refresh as ar_mod

    orig_popen = ar_mod.subprocess.Popen
    orig_platform = ar_mod.sys.platform
    try:
        def _fake_popen(cmd, **kwargs):
            captured["cmd"] = cmd
            captured["env"] = kwargs.get("env") or {}
            return None

        ar_mod.subprocess.Popen = _fake_popen  # type: ignore[assignment]
        ar_mod.sys.platform = "linux"
        send_windows_toast("Ignored", "Should not spawn on Linux")
        assert captured == {}

        ar_mod.sys.platform = "win32"
        send_windows_toast("Mostafa\u2019s App", "Body $(calc.exe)")
    finally:
        ar_mod.subprocess.Popen = orig_popen  # type: ignore[assignment]
        ar_mod.sys.platform = orig_platform
    assert "$env:SF_TOAST_TITLE" in captured["cmd"][-1]
    assert "calc.exe" not in captured["cmd"][-1]
    assert captured["env"]["SF_TOAST_BODY"] == "Body (calc.exe)"

    # 5. patch_app_bundle keep_plugins preserves LiveProcess.appex while stripping other plugins,
    #    never sets UISupportsDocumentBrowser, and blocks UNC inject_dylibs paths!
    with tempfile.TemporaryDirectory() as td:
        app_dir = Path(td) / "LiveContainer.app"
        (app_dir / "PlugIns" / "LiveProcess.appex").mkdir(parents=True)
        (app_dir / "PlugIns" / "ShareExtension.appex").mkdir(parents=True)
        (app_dir / "Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleIdentifier": "com.kdt.livecontainer",
                    "CFBundleDisplayName": "SignForge",
                    "CFBundleExecutable": "LiveContainer",
                },
                fmt=plistlib.FMT_XML,
            )
        )
        (app_dir / "PlugIns" / "LiveProcess.appex" / "Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleIdentifier": "com.kdt.livecontainer.LiveProcess",
                    "CFBundleExecutable": "LiveProcess",
                },
                fmt=plistlib.FMT_XML,
            )
        )
        (app_dir / "PlugIns" / "ShareExtension.appex" / "Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleIdentifier": "com.kdt.livecontainer.ShareExtension",
                    "CFBundleExecutable": "ShareExtension",
                },
                fmt=plistlib.FMT_XML,
            )
        )

        applied = patch_app_bundle(
            app_dir,
            {
                "bundle_id": "com.signforge.allinone.team123456",
                "strip_plugins": True,
                "keep_plugins": ["LiveProcess.appex"],
                "enable_file_sharing": True,
            },
        )
        assert any("LiveProcess.appex" in a for a in applied)
        assert (app_dir / "PlugIns" / "LiveProcess.appex").is_dir()
        assert not (app_dir / "PlugIns" / "ShareExtension.appex").exists()

        lp_pl = plistlib.loads((app_dir / "PlugIns" / "LiveProcess.appex" / "Info.plist").read_bytes())
        assert lp_pl["CFBundleIdentifier"] == "com.signforge.allinone.team123456.LiveProcess"

        main_pl = plistlib.loads((app_dir / "Info.plist").read_bytes())
        assert main_pl["UIFileSharingEnabled"] is True
        assert "UISupportsDocumentBrowser" not in main_pl

        with pytest.raises(ValueError):
            patch_app_bundle(app_dir, {"inject_dylibs": ["\\\\10.0.0.1\\share\\evil.dylib"]})

    # 6. AutoRefreshDaemon._scan_and_refresh_due_locked runs cleanly without UnboundLocalError
    daemon = AutoRefreshDaemon()
    res = asyncio.run(daemon.scan_and_refresh_due(trigger_auto=False, manual=False))
    assert "connected_devices" in res
