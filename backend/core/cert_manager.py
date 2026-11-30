from __future__ import annotations

import hashlib
import plistlib
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.serialization import pkcs12


def parse_p12(p12_bytes: bytes, password: str = "") -> dict[str, Any]:
    pwd = password.encode("utf-8") if password else None
    private_key, cert, additional_certs = pkcs12.load_key_and_certificates(p12_bytes, pwd)
    if cert is None or private_key is None:
        raise ValueError("PKCS#12 archive does not contain both a private key and a certificate")

    def _attr(oid: x509.ObjectIdentifier) -> str | None:
        attrs = cert.subject.get_attributes_for_oid(oid)
        return str(attrs[0].value) if attrs else None

    common_name = _attr(x509.NameOID.COMMON_NAME) or "Unknown Certificate"
    team_id = _attr(x509.NameOID.ORGANIZATIONAL_UNIT_NAME)
    org = _attr(x509.NameOID.ORGANIZATION_NAME)

    not_before = cert.not_valid_before_utc
    not_after = cert.not_valid_after_utc
    now = datetime.now(timezone.utc)
    remaining_seconds = max(0, int((not_after - now).total_seconds()))
    sha1_fp = cert.fingerprint(hashes.SHA1()).hex().upper()

    return {
        "common_name": common_name,
        "team_id": team_id,
        "organization": org,
        "serial_number": format(cert.serial_number, "x").upper(),
        "sha1_fingerprint": sha1_fp,
        "not_before": not_before.isoformat(),
        "not_after": not_after.isoformat(),
        "is_expired": now >= not_after,
        "days_remaining": round(remaining_seconds / 86400, 2),
        "chain_length": 1 + len(additional_certs or []),
    }


def extract_mobileprovision_plist(raw_bytes: bytes) -> dict[str, Any]:
    start = raw_bytes.find(b"<?xml")
    if start == -1:
        raise ValueError("Invalid .mobileprovision file: XML plist payload not found")
    end = raw_bytes.find(b"</plist>", start)
    if end == -1:
        raise ValueError("Invalid .mobileprovision file: XML plist payload not found")
    xml_bytes = raw_bytes[start : end + len(b"</plist>")]
    return plistlib.loads(xml_bytes)


def parse_mobileprovision(raw_bytes: bytes) -> dict[str, Any]:
    plist = extract_mobileprovision_plist(raw_bytes)
    creation_dt: datetime | None = plist.get("CreationDate")
    expiry_dt: datetime | None = plist.get("ExpirationDate")

    if creation_dt and creation_dt.tzinfo is None:
        creation_dt = creation_dt.replace(tzinfo=timezone.utc)
    if expiry_dt and expiry_dt.tzinfo is None:
        expiry_dt = expiry_dt.replace(tzinfo=timezone.utc)

    now = datetime.now(timezone.utc)
    remaining_seconds = 0
    is_free_7day = False
    if expiry_dt:
        remaining_seconds = max(0, int((expiry_dt - now).total_seconds()))
        if creation_dt:
            lifetime_days = (expiry_dt - creation_dt).total_seconds() / 86400.0
            is_free_7day = lifetime_days <= 10.0

    entitlements = plist.get("Entitlements", {}) or {}
    app_identifier = entitlements.get("application-identifier", "")
    team_ids = plist.get("TeamIdentifier") or []
    team_id = team_ids[0] if team_ids else ""

    bundle_id_pattern = app_identifier
    if team_id and app_identifier.startswith(f"{team_id}."):
        bundle_id_pattern = app_identifier[len(team_id) + 1 :]

    dev_cert_fps: list[str] = []
    for raw_der in plist.get("DeveloperCertificates") or []:
        if isinstance(raw_der, (bytes, bytearray)):
            dev_cert_fps.append(hashlib.sha1(bytes(raw_der)).hexdigest().upper())

    sanitized_entitlements = _serialize_plist_value(entitlements)

    return {
        "name": plist.get("Name", "Unnamed Profile"),
        "uuid": plist.get("UUID", ""),
        "team_name": plist.get("TeamName", ""),
        "team_id": team_id,
        "app_id_name": plist.get("AppIDName", ""),
        "application_identifier": app_identifier,
        "bundle_id_pattern": bundle_id_pattern,
        "provisioned_devices": list(plist.get("ProvisionedDevices") or []),
        "provisions_all_devices": bool(plist.get("ProvisionsAllDevices", False)),
        "developer_cert_fingerprints": dev_cert_fps,
        "creation_date": creation_dt.isoformat() if creation_dt else None,
        "expiration_date": expiry_dt.isoformat() if expiry_dt else None,
        "remaining_seconds": remaining_seconds,
        "days_remaining": round(remaining_seconds / 86400, 2),
        "is_expired": bool(expiry_dt and now >= expiry_dt),
        "is_free_7day": is_free_7day,
        "entitlements": sanitized_entitlements,
    }


def verify_p12_matches_profile(p12_meta: dict[str, Any], profile_meta: dict[str, Any]) -> bool:
    """Return True if the .p12 signing cert is authorized in the .mobileprovision DeveloperCertificates."""
    fps = profile_meta.get("developer_cert_fingerprints") or []
    p12_fp = (p12_meta.get("sha1_fingerprint") or "").upper()
    if not fps or not p12_fp:
        return False
    return p12_fp in fps


def extract_entitlements_xml(
    profile_path: str | Path,
    out_plist_path: str | Path,
    bundle_id: str | None = None,
    *,
    livecontainer_keychain_groups: bool = False,
) -> Path:
    """
    Extract Entitlements XML from a .mobileprovision profile and expand any wildcard
    application-identifier / keychain-access-groups entries using the concrete CFBundleIdentifier.
    """
    raw = Path(profile_path).read_bytes()
    plist = extract_mobileprovision_plist(raw)
    entitlements: dict[str, Any] = dict(plist.get("Entitlements", {}) or {})
    team_ids = plist.get("TeamIdentifier") or []
    team_id = str(team_ids[0]) if team_ids else str(entitlements.get("com.apple.developer.team-identifier") or "")
    app_id_prefixes = plist.get("ApplicationIdentifierPrefix") or []
    app_id_prefix = str(app_id_prefixes[0]) if app_id_prefixes else team_id

    orig_kag = entitlements.get("keychain-access-groups")
    has_wildcard_kag = (
        not isinstance(orig_kag, list)
        or not orig_kag
        or any(str(entry).endswith(".*") or str(entry) == "*" for entry in orig_kag)
    )

    clean_bid = (bundle_id or "").strip()
    if clean_bid:
        app_id = str(entitlements.get("application-identifier") or "")
        if app_id.endswith(".*") or app_id == "*":
            prefix = app_id_prefix or (app_id.split(".", 1)[0] if "." in app_id else team_id)
            if prefix:
                entitlements["application-identifier"] = f"{prefix}.{clean_bid}"
        elif not app_id and (app_id_prefix or team_id):
            entitlements["application-identifier"] = f"{app_id_prefix or team_id}.{clean_bid}"

        if isinstance(orig_kag, list):
            expanded_kag: list[str] = []
            for entry in orig_kag:
                s = str(entry)
                if s == "*":
                    prefix = app_id_prefix or team_id
                    expanded_kag.append(f"{prefix}.{clean_bid}" if prefix else clean_bid)
                elif s.endswith(".*"):
                    prefix = app_id_prefix or s.split(".", 1)[0]
                    expanded_kag.append(f"{prefix}.{clean_bid}")
                else:
                    expanded_kag.append(s)
            entitlements["keychain-access-groups"] = expanded_kag

    if livecontainer_keychain_groups and (app_id_prefix or team_id) and has_wildcard_kag:
        # Match isideload/LiveContainer's 128 isolated guest-app keychain groups
        lc_prefix = app_id_prefix or team_id
        lc_groups = [f"{lc_prefix}.com.kdt.livecontainer.shared"] + [
            f"{lc_prefix}.com.kdt.livecontainer.shared.{n}" for n in range(1, 128)
        ]
        entitlements["keychain-access-groups"] = lc_groups

    if team_id and not entitlements.get("com.apple.developer.team-identifier"):
        entitlements["com.apple.developer.team-identifier"] = team_id

    out = Path(out_plist_path)
    out.write_bytes(plistlib.dumps(entitlements, fmt=plistlib.FMT_XML))
    return out


def repack_p12_with_password(p12_path: str | Path, old_password: str, new_password: str) -> bytes:
    """Re-encrypt an existing .p12 with a target password (compatible with iOS 14-27 SecPKCS12Import)."""
    pwd = old_password.encode("utf-8") if old_password else None
    key, cert, cas = pkcs12.load_key_and_certificates(Path(p12_path).read_bytes(), pwd)
    if key is None or cert is None:
        raise ValueError("Source .p12 missing key or certificate")
    if new_password:
        # Use PBESv1 3DES + SHA1 so iOS <=17 SecPKCS12Import (SideStore ALTCertificate.p12) accepts it too
        enc = (
            serialization.PrivateFormat.PKCS12.encryption_builder()
            .kdf_rounds(2048)
            .key_cert_algorithm(pkcs12.PBES.PBESv1SHA1And3KeyTripleDESCBC)
            .hmac_hash(hashes.SHA1())
            .build(new_password.encode("utf-8"))
        )
    else:
        enc = serialization.NoEncryption()
    return pkcs12.serialize_key_and_certificates(
        name=b"ALTCertificate",
        key=key,
        cert=cert,
        cas=cas,
        encryption_algorithm=enc,
    )


def _serialize_plist_value(val: Any) -> Any:
    if isinstance(val, dict):
        return {str(k): _serialize_plist_value(v) for k, v in val.items()}
    if isinstance(val, list):
        return [_serialize_plist_value(x) for x in val]
    if isinstance(val, bytes):
        return val.hex()
    if isinstance(val, datetime):
        return val.isoformat()
    return val
