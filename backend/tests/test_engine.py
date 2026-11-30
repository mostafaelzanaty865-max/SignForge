from __future__ import annotations

import asyncio
import base64
import datetime as dt
import os
import plistlib
import struct
import subprocess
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
    assert protected.startswith("dpapi:") or protected.startswith("plain:")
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
