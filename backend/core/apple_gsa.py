from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import plistlib
import ssl
import threading
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import certifi
import httpx
from srp import _pysrp as srp
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.padding import PKCS7
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID

from .anisette import fetch_anisette_headers
from .config import APP_DATA_DIR, APPLE_ROOTS_PEM, APPLE_WWDR_G3_PEM, ensure_app_dirs
from .vault import protect_secret, unprotect_secret

GSA_URL = "https://gsa.apple.com/grandslam/GsService2"
GSA_2FA_AUTH_INFO = "https://gsa.apple.com/auth"
GSA_2FA_TD_REQUEST = "https://gsa.apple.com/auth/verify/trusteddevice"
GSA_2FA_TD_VALIDATE = "https://gsa.apple.com/grandslam/GsService2/validate"
GSA_2FA_SMS_SEND = "https://gsa.apple.com/auth/verify/phone"
GSA_2FA_SMS_VALIDATE = "https://gsa.apple.com/auth/verify/phone/securitycode"
DEV_PORTAL_BASE = "https://developerservices2.apple.com/services/QH65B2"
DEV_CLIENT_ID = "XABBG36SBA"
XCODE_USER_AGENT = "Xcode"
XCODE_VERSION = "27.0 (27A5218g)"

# Error codes that must immediately halt further attempts to prevent Apple security lockouts
_LOCKOUT_RISK_CODES = {-22406, -36607, -20101, -22421, -27589, -80045, -80046}
# Portal resultCodes that indicate the Xcode GS token has expired and needs silent re-auth
_SESSION_EXPIRED_CODES = {1100, 1101, 1200, 3001, 401}
_LOCKOUT_LOCK = threading.RLock()
_COOLDOWN_UNTIL: dict[str, float] = {}
_WRONG_2FA_COUNTS: dict[str, int] = {}
_COOLDOWN_SECONDS = 60.0
_MAX_CONSECUTIVE_WRONG_2FA = 3
_AUTH_LOG_MAX_BYTES = 1024 * 1024  # 1 MB


def _auth_trace(msg: str) -> None:
    """Append redacted diagnostic trace with 1 MB log rotation (never logs passwords or raw tokens)."""
    try:
        ensure_app_dirs()
        log_path = APP_DATA_DIR / "auth_debug.log"
        if log_path.is_file() and log_path.stat().st_size >= _AUTH_LOG_MAX_BYTES:
            os.replace(log_path, APP_DATA_DIR / "auth_debug.log.1")
        ts = datetime.now(timezone.utc).isoformat()
        with log_path.open("a", encoding="utf-8") as fp:
            fp.write(f"[{ts}] {msg}\n")
    except Exception:
        pass


def _apple_ssl_context() -> ssl.SSLContext:
    """Strict TLS context trusting public CAs plus Apple's official Root CAs for gsa.apple.com."""
    ctx = ssl.create_default_context(cafile=certifi.where())
    if APPLE_ROOTS_PEM.is_file():
        ctx.load_verify_locations(cafile=str(APPLE_ROOTS_PEM))
    return ctx


# Configure srp to use Apple's RFC5054 2048-bit group + SHA-256
srp.rfc5054_enable()
srp.no_username_in_x()


def _sanitize_portal_name(raw: str, fallback: str = "SignForge Device", max_len: int = 40) -> str:
    cleaned = "".join(ch if ch.isascii() and (ch.isalnum() or ch == " ") else " " for ch in (raw or ""))
    collapsed = " ".join(cleaned.split())
    return (collapsed or fallback)[:max_len]


def _safe_int(val: Any, default: int) -> int:
    try:
        return int(val) if val is not None and str(val).strip() != "" else default
    except (TypeError, ValueError):
        return default


def _email_lockout_key(email: str) -> str:
    return hashlib.sha256(email.strip().lower().encode("utf-8")).hexdigest()


def _lockout_guard_path() -> Path:
    return APP_DATA_DIR / "lockout_guard.json"


def _load_persisted_lockouts() -> dict[str, float]:
    path = _lockout_guard_path()
    if not path.is_file():
        return {}
    now = time.time()
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(raw, dict):
            return {}
        return {
            str(k): float(v)
            for k, v in raw.items()
            if isinstance(v, (int, float)) and float(v) > now
        }
    except Exception:
        return {}


def _save_persisted_lockouts(data: dict[str, float]) -> None:
    try:
        ensure_app_dirs()
        now = time.time()
        pruned = {k: v for k, v in data.items() if v > now}
        path = _lockout_guard_path()
        tmp = path.with_name(f".lockout_guard.{uuid.uuid4().hex}.tmp")
        tmp.write_text(json.dumps(pruned), encoding="utf-8")
        os.replace(tmp, path)
    except Exception:
        pass


def _check_lockout_guard(email: str) -> None:
    key = _email_lockout_key(email)
    now = time.time()
    with _LOCKOUT_LOCK:
        persisted = _load_persisted_lockouts()
        until = max(_COOLDOWN_UNTIL.get(key, 0.0), persisted.get(key, 0.0))
        if until <= now:
            _COOLDOWN_UNTIL.pop(key, None)
            return
        _COOLDOWN_UNTIL[key] = until
    remaining = max(1, int(until - now))
    raise AppleAuthError(
        f"Lockout protection active: wait {remaining}s before retrying sign-in for {email} to protect your Apple Account."
    )


def _trip_lockout_guard(email: str, ec: int, *, force: bool = False) -> None:
    if force or ec in _LOCKOUT_RISK_CODES:
        key = _email_lockout_key(email)
        until = time.time() + _COOLDOWN_SECONDS
        with _LOCKOUT_LOCK:
            persisted = _load_persisted_lockouts()
            persisted[key] = until
            _COOLDOWN_UNTIL[key] = until
            _save_persisted_lockouts(persisted)
        _auth_trace(f"LOCKOUT GUARD tripped (ec={ec} force={force}), cooldown {_COOLDOWN_SECONDS}s")


def _record_wrong_2fa_attempt(email: str) -> bool:
    """Track consecutive -21669 wrong 2FA codes; trips LockoutGuard on the 4th consecutive wrong code."""
    key = _email_lockout_key(email)
    with _LOCKOUT_LOCK:
        count = _WRONG_2FA_COUNTS.get(key, 0) + 1
        if count > _MAX_CONSECUTIVE_WRONG_2FA:
            _WRONG_2FA_COUNTS[key] = 0
            _trip_lockout_guard(email, -21669, force=True)
            return True
        _WRONG_2FA_COUNTS[key] = count
        return False


def _clear_lockout_guard(email: str) -> None:
    key = _email_lockout_key(email)
    with _LOCKOUT_LOCK:
        _COOLDOWN_UNTIL.pop(key, None)
        _WRONG_2FA_COUNTS.pop(key, None)
        persisted = _load_persisted_lockouts()
        if key in persisted:
            persisted.pop(key, None)
            _save_persisted_lockouts(persisted)


def _encrypt_password_apple(password: str, salt: bytes, iterations: int, protocol: str) -> bytes:
    pw_hash = hashlib.sha256(password.encode("utf-8")).digest()
    if protocol == "s2k_fo":
        pw_hash = pw_hash.hex().encode("utf-8")
    return hashlib.pbkdf2_hmac("sha256", pw_hash, salt, iterations, dklen=32)


def _derive_session_key(session_key: bytes, label: str) -> bytes:
    return hmac.new(session_key, label.encode("utf-8"), hashlib.sha256).digest()


def _decrypt_cbc(session_key: bytes, data: bytes) -> bytes:
    extra_key = _derive_session_key(session_key, "extra data key:")
    extra_iv = _derive_session_key(session_key, "extra data iv:")[:16]
    cipher = Cipher(algorithms.AES(extra_key), modes.CBC(extra_iv))
    decryptor = cipher.decryptor()
    padded = decryptor.update(data) + decryptor.finalize()
    unpadder = PKCS7(128).unpadder()
    return unpadder.update(padded) + unpadder.finalize()


def _load_apple_plist(raw: bytes, context: str = "plist") -> dict[str, Any]:
    """Parse Apple plist bytes, automatically handling GSA <dict> fragments without outer <plist> tags."""
    stripped = raw.strip()
    parsed: Any = None
    try:
        parsed = plistlib.loads(stripped)
    except Exception:
        parsed = None

    if parsed is None and (stripped.startswith(b"<dict") or stripped.startswith(b"<array")):
        wrapped = (
            b'<?xml version="1.0" encoding="UTF-8"?>'
            b'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
            b'"http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
            b'<plist version="1.0">' + stripped + b"</plist>"
        )
        try:
            parsed = plistlib.loads(wrapped)
        except Exception:
            parsed = None

    if parsed is None:
        idx = stripped.find(b"<?xml")
        if idx != -1:
            end = stripped.find(b"</plist>", idx)
            if end != -1:
                try:
                    parsed = plistlib.loads(stripped[idx : end + 8])
                except Exception:
                    parsed = None

    if isinstance(parsed, dict):
        return parsed

    preview = stripped[:200].decode("utf-8", errors="replace")
    raise AppleAuthError(f"Unexpected non-dict plist payload during {context}: {preview}")


def _gsa_envelope(anisette: dict[str, str], payload: dict[str, Any]) -> bytes:
    """Build exact GrandSlam XML plist envelope matching AuthKit / isideload cpd schema."""
    cpd = {
        "bootstrap": True,
        "icscrec": True,
        "pbe": False,
        "prkgen": True,
        "svct": "iCloud",
        "loc": anisette.get("loc", "en_US"),
        "X-Apple-Locale": anisette.get("X-Apple-Locale", "en_US"),
        "X-Apple-I-Client-Time": anisette["X-Apple-I-Client-Time"],
        "X-Apple-I-TimeZone": anisette.get("X-Apple-I-TimeZone", "UTC"),
        "X-Apple-I-MD": anisette["X-Apple-I-MD"],
        "X-Apple-I-MD-M": anisette["X-Apple-I-MD-M"],
        "X-Apple-I-MD-RINFO": anisette["X-Apple-I-MD-RINFO"],
        "X-Apple-I-MD-LU": anisette["X-Apple-I-MD-LU"],
        "X-Mme-Device-Id": anisette["X-Mme-Device-Id"],
        "X-Apple-I-SRL-NO": anisette.get("X-Apple-I-SRL-NO", "0"),
    }
    body = {
        "Header": {"Version": "1.0.1"},
        "Request": {
            "cpd": cpd,
            **payload,
        },
    }
    return plistlib.dumps(body, fmt=plistlib.FMT_XML)


def _normalize_expiry_iso(raw_expiry: Any) -> str | None:
    if raw_expiry is None:
        return None
    try:
        ts = float(raw_expiry)
        if ts > 10**12:  # milliseconds
            ts /= 1000.0
        if ts > 0:
            return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat()
    except (TypeError, ValueError, OSError):
        pass
    return None


class AppleAuthError(RuntimeError):
    pass


class AppleSessionExpiredError(AppleAuthError):
    """Raised when Apple Developer Portal rejects an expired GS Xcode token."""


class AppleTwoFactorInvalidCodeError(AppleAuthError):
    """Raised when Apple returns -21669 (wrong 6-digit 2FA code, challenge stays valid)."""


class AppleTwoFactorRequired(Exception):
    def __init__(self, pending_session: dict[str, Any], message: str) -> None:
        super().__init__(message)
        self.pending_session = pending_session


class AppleSession:
    """
    Production Apple GrandSlam SRP-6a + 2FA + Developer Portal client backed exclusively by
    SignForge's Private Anisette v3 per-PC machine identity and LockoutGuard.
    """

    def __init__(
        self,
        email: str,
        adsid: str | None = None,
        token: str | None = None,
        expiry: str | None = None,
        anisette_servers: list[str] | None = None,
    ) -> None:
        self.email = email
        self.adsid = adsid
        self.token = token
        self.expiry = expiry
        self.anisette_servers = anisette_servers

    def is_token_expired(self, skew_seconds: int = 120) -> bool:
        if not self.token:
            return True
        if not self.expiry:
            return False
        try:
            dt = datetime.fromisoformat(self.expiry.replace("Z", "+00:00"))
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            return datetime.now(timezone.utc).timestamp() + skew_seconds >= dt.timestamp()
        except (ValueError, TypeError):
            return True

    async def _fresh_private_anisette(self) -> tuple[dict[str, str], str]:
        """Always fetch a fresh OTP bound to THIS PC's permanent private Anisette v3 adi.pb."""
        return await fetch_anisette_headers(self.anisette_servers)

    async def login(
        self,
        password: str,
        *,
        skip_guard: bool = False,
        _post_2fa: bool = False,
    ) -> dict[str, Any]:
        if not skip_guard:
            _check_lockout_guard(self.email)

        anisette, src = await self._fresh_private_anisette()
        _auth_trace(
            f"login start mode=private_v3 src={src} dev_id={anisette.get('X-Mme-Device-Id')} post_2fa={_post_2fa}"
        )

        usr = srp.User(self.email, bytes(), hash_alg=srp.SHA256, ng_type=srp.NG_2048)
        _, A = usr.start_authentication()

        gsa_headers = {
            "Content-Type": "text/x-xml-plist",
            "Accept": "text/x-xml-plist",
            "Accept-Language": "en-us",
            "Connection": "close",
            "User-Agent": "akd/1.0 CFNetwork/978.0.7 Darwin/18.7.0",
            "X-MMe-Client-Info": anisette["X-MMe-Client-Info"],
            "X-Apple-App-Info": "com.apple.gs.xcode.auth",
            "X-Xcode-Version": XCODE_VERSION,
        }

        async with httpx.AsyncClient(timeout=20.0, verify=_apple_ssl_context()) as client:
            init_xml = _gsa_envelope(
                anisette,
                {
                    "A2k": A,
                    "o": "init",
                    "ps": ["s2k", "s2k_fo"],
                    "u": self.email,
                },
            )
            r1 = await client.post(GSA_URL, content=init_xml, headers=gsa_headers)
            r1.raise_for_status()
            resp1 = _load_apple_plist(r1.content, "GSA init").get("Response")
            if not isinstance(resp1, dict):
                raise AppleAuthError("Apple GSA init returned an unexpected response structure")
            status1 = resp1.get("Status") if isinstance(resp1.get("Status"), dict) else {}
            ec1 = _safe_int(status1.get("ec"), 0)
            if ec1 != 0:
                _trip_lockout_guard(self.email, ec1)
                raise AppleAuthError(
                    f"Apple GSA init failed ({ec1}): {status1.get('em', 'Unknown error')}"
                )

            salt = resp1.get("s")
            B = resp1.get("B")
            iterations = _safe_int(resp1.get("i"), 0)
            protocol = str(resp1.get("sp") or "s2k")
            c_cookie = resp1.get("c")
            if not isinstance(salt, bytes) or not isinstance(B, bytes) or iterations <= 0 or c_cookie is None:
                raise AppleAuthError("Apple GSA init response is missing required SRP parameters")
            _auth_trace(f"init ok sp={protocol} iter={iterations}")

            usr.p = _encrypt_password_apple(password, salt, iterations, protocol)
            M1 = usr.process_challenge(salt, B)
            if M1 is None:
                raise AppleAuthError("SRP-6a challenge processing failed")

            complete_xml = _gsa_envelope(
                anisette,
                {
                    "M1": M1,
                    "c": c_cookie,
                    "o": "complete",
                    "u": self.email,
                },
            )
            r2 = await client.post(GSA_URL, content=complete_xml, headers=gsa_headers)
            r2.raise_for_status()
            resp2 = _load_apple_plist(r2.content, "GSA complete").get("Response")
            if not isinstance(resp2, dict):
                raise AppleAuthError("Apple GSA complete returned an unexpected response structure")
            status2 = resp2.get("Status") if isinstance(resp2.get("Status"), dict) else {}
            ec2 = _safe_int(status2.get("ec"), 0)
            hsc2 = _safe_int(status2.get("hsc"), 200)
            _auth_trace(f"complete status ec={ec2} au={status2.get('au')} hsc={hsc2}")
            if ec2 != 0:
                _trip_lockout_guard(self.email, ec2)
                raise AppleAuthError(
                    f"Apple sign-in failed ({ec2}): {status2.get('em', 'Invalid credentials')}"
                )

            M2 = resp2.get("M2")
            if not M2:
                raise AppleAuthError("Apple did not return SRP-6a server proof (M2)")
            usr.verify_session(M2)
            if not usr.authenticated():
                raise AppleAuthError("SRP-6a server proof verification failed")

            session_key = usr.get_session_key()
            if not session_key:
                raise AppleAuthError("SRP-6a session key derivation failed")

            spd_enc = resp2.get("spd")
            if not isinstance(spd_enc, bytes):
                raise AppleAuthError("Apple did not return encrypted session payload (spd)")
            spd_raw = _decrypt_cbc(session_key, spd_enc)
            spd = _load_apple_plist(spd_raw, "GSA spd")
            _auth_trace(f"spd decrypted keys={sorted(spd.keys())}")

            self.adsid = spd.get("adsid")
            idms_token = spd.get("GsIdmsToken")
            au = status2.get("au")

            needs_2fa = au in ("trustedDeviceSecondaryAuth", "secondaryAuth") or hsc2 == 409
            if needs_2fa:
                if _post_2fa:
                    _trip_lockout_guard(self.email, -22421, force=True)
                    raise AppleAuthError(
                        "Apple still requires 2FA verification after code validation. Wait 60s and sign in again with a fresh code."
                    )
                if not self.adsid or not idms_token:
                    raise AppleAuthError("Apple did not return 2FA identity tokens (adsid / GsIdmsToken)")

                # Apple routinely returns hsc=409 alongside au="trustedDeviceSecondaryAuth" BEFORE pushing the code.
                # Always call trusteddevice push when `au` requests trustedDeviceSecondaryAuth; for SMS-only
                # accounts (`secondaryAuth`), fetch trusted phone numbers and send SMS automatically.
                auth_mode = "trusted_device"
                trusted_phones: list[dict[str, Any]] = []
                default_phone_id: int | None = None
                if au == "secondaryAuth":
                    auth_mode = "sms"
                    trusted_phones = await self.get_trusted_phone_numbers(
                        str(self.adsid), str(idms_token), client=client
                    )
                    default_phone_id = int(trusted_phones[0]["id"]) if trusted_phones else 1
                    default_phone_id, resolved_phones = await self.request_sms_2fa(
                        str(self.adsid), str(idms_token), phone_id=default_phone_id, client=client
                    )
                    if resolved_phones:
                        trusted_phones = resolved_phones
                else:
                    await self.request_2fa_push(str(self.adsid), str(idms_token), client=client)

                raise AppleTwoFactorRequired(
                    pending_session={
                        "email": self.email,
                        "adsid": self.adsid,
                        "idms_token": idms_token,
                        "auth_type": au or "trustedDeviceSecondaryAuth",
                        "auth_mode": auth_mode,
                        "trusted_phones": trusted_phones,
                        "phone_id": default_phone_id,
                    },
                    message=(
                        "Enter the 6-digit verification code sent via SMS to your trusted phone number."
                        if auth_mode == "sms"
                        else "Enter the 6-digit Apple ID verification code sent to your trusted device."
                    ),
                )

            _clear_lockout_guard(self.email)
            return await self._fetch_xcode_token(client, spd)

    async def _build_2fa_headers(
        self, adsid: str, idms_token: str, *, json_mode: bool = False
    ) -> dict[str, str]:
        ani, _ = await self._fresh_private_anisette()
        auth_header = base64.b64encode(f"{adsid}:{idms_token}".encode()).decode()
        ctype = "application/json" if json_mode else "text/x-xml-plist"
        return {
            **ani,
            "X-Apple-App-Info": "com.apple.gs.xcode.auth",
            "X-Xcode-Version": XCODE_VERSION,
            "User-Agent": XCODE_USER_AGENT,
            "Accept-Language": "en-us",
            "Content-Type": ctype,
            "Accept": ctype,
            "Connection": "close",
            "X-Apple-Identity-Token": auth_header,
        }

    async def request_2fa_push(
        self,
        adsid: str,
        idms_token: str,
        *,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        """Trigger Apple's trusted-device 6-digit 2FA popup via /auth/verify/trusteddevice."""
        push_headers = await self._build_2fa_headers(adsid, idms_token, json_mode=False)
        if client is not None:
            push_r = await client.get(GSA_2FA_TD_REQUEST, headers=push_headers)
        else:
            async with httpx.AsyncClient(timeout=20.0, verify=_apple_ssl_context()) as own_client:
                push_r = await own_client.get(GSA_2FA_TD_REQUEST, headers=push_headers)

        _auth_trace(f"trusteddevice push HTTP {push_r.status_code}")
        if push_r.status_code >= 400:
            raise AppleAuthError(
                f"Apple could not push a 2FA code to your trusted device (HTTP {push_r.status_code})."
            )

    async def get_trusted_phone_numbers(
        self,
        adsid: str,
        idms_token: str,
        *,
        client: httpx.AsyncClient | None = None,
    ) -> list[dict[str, Any]]:
        """Query Apple GSA for trusted SMS phone numbers on this account."""
        headers = await self._build_2fa_headers(adsid, idms_token, json_mode=True)
        if client is not None:
            resp = await client.get(GSA_2FA_AUTH_INFO, headers=headers)
        else:
            async with httpx.AsyncClient(timeout=20.0, verify=_apple_ssl_context()) as own_client:
                resp = await own_client.get(GSA_2FA_AUTH_INFO, headers=headers)
        _auth_trace(f"2fa trusted phones HTTP {resp.status_code}")
        try:
            data = resp.json()
            phones = data.get("trustedPhoneNumbers") or []
            return [
                {
                    "id": int(p["id"]),
                    "numberWithDialCode": str(p.get("numberWithDialCode") or p.get("obfuscatedNumber") or f"Phone #{p['id']}"),
                }
                for p in phones
                if isinstance(p, dict) and "id" in p
            ]
        except Exception:
            return []

    async def request_sms_2fa(
        self,
        adsid: str,
        idms_token: str,
        phone_id: int = 1,
        *,
        client: httpx.AsyncClient | None = None,
        _retried: bool = False,
    ) -> tuple[int, list[dict[str, Any]]]:
        """Request a 6-digit SMS 2FA code; returns (resolved_phone_id, trusted_phones)."""
        headers = await self._build_2fa_headers(adsid, idms_token, json_mode=True)
        payload = {"phoneNumber": {"id": int(phone_id)}, "mode": "sms"}
        if client is not None:
            resp = await client.put(GSA_2FA_SMS_SEND, json=payload, headers=headers)
        else:
            async with httpx.AsyncClient(timeout=20.0, verify=_apple_ssl_context()) as own_client:
                resp = await own_client.put(GSA_2FA_SMS_SEND, json=payload, headers=headers)

        _auth_trace(f"sms 2fa request HTTP {resp.status_code} phone_id={phone_id}")
        try:
            body = resp.json()
        except Exception:
            body = {}
        raw_phones = body.get("trustedPhoneNumbers") or []
        parsed_phones = [
            {
                "id": int(p["id"]),
                "numberWithDialCode": str(p.get("numberWithDialCode") or p.get("obfuscatedNumber") or f"Phone #{p['id']}"),
            }
            for p in raw_phones
            if isinstance(p, dict) and "id" in p
        ]

        if 200 <= resp.status_code < 300:
            return int(phone_id), parsed_phones

        # Handle HTTP 412 active challenge or -22979/-22981 (last SMS code still valid)
        svc_errors = body.get("serviceErrors") if isinstance(body, dict) else []
        if svc_errors and isinstance(svc_errors, list) and isinstance(svc_errors[0], dict):
            first = svc_errors[0]
            code = str(first.get("code", ""))
            if code in ("-22979", "-22981"):
                return int(phone_id), parsed_phones
            raise AppleAuthError(
                f"SMS 2FA request failed ({code}): {first.get('message') or first.get('title') or 'Rejected'}"
            )
        if resp.status_code == 412:
            if parsed_phones and not _retried and not any(p["id"] == int(phone_id) for p in parsed_phones):
                return await self.request_sms_2fa(
                    adsid, idms_token, phone_id=parsed_phones[0]["id"], client=client, _retried=True
                )
            if body.get("mode") == "sms":
                return int(phone_id), parsed_phones
        raise AppleAuthError(f"SMS 2FA request failed (HTTP {resp.status_code})")

    async def submit_sms_2fa_code(
        self,
        pending_session: dict[str, Any],
        code: str,
        phone_id: int,
        password: str,
    ) -> dict[str, Any]:
        """Validate a 6-digit SMS 2FA code and complete GrandSlam sign-in."""
        _check_lockout_guard(self.email)
        adsid = pending_session.get("adsid")
        idms_token = pending_session.get("idms_token")
        if not adsid or not idms_token:
            raise AppleAuthError("2FA session is missing Apple identity tokens; please sign in again.")
        headers = await self._build_2fa_headers(str(adsid), str(idms_token), json_mode=True)
        payload = {
            "securityCode": {"code": code.strip()},
            "phoneNumber": {"id": int(phone_id)},
            "mode": "sms",
        }
        async with httpx.AsyncClient(timeout=20.0, verify=_apple_ssl_context()) as client:
            resp = await client.post(GSA_2FA_SMS_VALIDATE, json=payload, headers=headers)
            _auth_trace(f"sms validate HTTP {resp.status_code}")
            if resp.status_code >= 400:
                try:
                    body = resp.json()
                    svc_errors = body.get("serviceErrors") if isinstance(body, dict) else []
                    if svc_errors and isinstance(svc_errors, list) and isinstance(svc_errors[0], dict):
                        first = svc_errors[0]
                        ecode = str(first.get("code", ""))
                        ec_int = _safe_int(ecode, 0)
                        emsg = str(first.get("message") or first.get("title") or "Invalid code")
                        if ec_int in _LOCKOUT_RISK_CODES:
                            _trip_lockout_guard(self.email, ec_int)
                        if ecode == "-21669":
                            if _record_wrong_2fa_attempt(self.email):
                                raise AppleAuthError(
                                    f"Lockout protection active: too many incorrect SMS codes (-21669). Wait {int(_COOLDOWN_SECONDS)}s before retrying."
                                )
                            raise AppleTwoFactorInvalidCodeError(
                                f"Incorrect 6-digit SMS code (-21669): {emsg}"
                            )
                        raise AppleAuthError(f"SMS 2FA failed ({ecode}): {emsg}")
                except AppleAuthError:
                    raise
                except Exception:
                    pass
                raise AppleAuthError(f"SMS 2FA code rejected by Apple (HTTP {resp.status_code})")

        with _LOCKOUT_LOCK:
            _WRONG_2FA_COUNTS.pop(_email_lockout_key(self.email), None)
        return await self.login(password, skip_guard=True, _post_2fa=True)

    async def submit_2fa_code(self, pending_session: dict[str, Any], code: str, password: str) -> dict[str, Any]:
        _check_lockout_guard(self.email)
        # Fresh private v3 OTP from THIS PC's exact same adi.pb & device_id
        fresh_ani, src = await self._fresh_private_anisette()
        adsid = pending_session.get("adsid")
        idms_token = pending_session.get("idms_token")
        if not adsid or not idms_token:
            raise AppleAuthError("2FA session is missing Apple identity tokens; please sign in again.")
        auth_header = base64.b64encode(f"{adsid}:{idms_token}".encode()).decode()

        headers = {
            **fresh_ani,
            "X-Apple-App-Info": "com.apple.gs.xcode.auth",
            "X-Xcode-Version": XCODE_VERSION,
            "User-Agent": XCODE_USER_AGENT,
            "Accept-Language": "en-us",
            "Content-Type": "text/x-xml-plist",
            "Accept": "text/x-xml-plist",
            "Connection": "close",
            "X-Apple-Identity-Token": auth_header,
            "security-code": code.strip(),
        }
        async with httpx.AsyncClient(timeout=20.0, verify=_apple_ssl_context()) as client:
            resp = await client.get(GSA_2FA_TD_VALIDATE, headers=headers)
            _auth_trace(f"validate HTTP {resp.status_code} src={src} len={len(resp.content)}")

            ec_val = 0
            em_val = ""
            content_strip = resp.content.strip()
            try:
                if content_strip.startswith(b"{"):
                    jdata = resp.json()
                    if isinstance(jdata, dict):
                        st = jdata.get("Status") if isinstance(jdata.get("Status"), dict) else {}
                        ec_val = _safe_int(jdata.get("ec", st.get("ec", 0)), 0)
                        em_val = str(jdata.get("em", st.get("em", "")))
                elif content_strip and b"<" in content_strip:
                    vplist = _load_apple_plist(content_strip, "2FA validate")
                    resp_node = vplist.get("Response") if isinstance(vplist.get("Response"), dict) else vplist
                    status_node = resp_node.get("Status") if isinstance(resp_node.get("Status"), dict) else resp_node
                    ec_val = _safe_int(status_node.get("ec", 0), 0)
                    em_val = str(status_node.get("em", ""))
            except Exception:
                pass

            _auth_trace(f"validate parsed ec={ec_val} em={em_val}")
            if ec_val in _LOCKOUT_RISK_CODES:
                _trip_lockout_guard(self.email, ec_val)
            if ec_val == -21669:
                if _record_wrong_2fa_attempt(self.email):
                    raise AppleAuthError(
                        f"Lockout protection active: too many incorrect 2FA codes (-21669). Wait {int(_COOLDOWN_SECONDS)}s before retrying."
                    )
                raise AppleTwoFactorInvalidCodeError(
                    f"Incorrect 6-digit verification code (-21669): {em_val or 'Please check the code and try again.'}"
                )
            if ec_val != 0:
                raise AppleAuthError(f"2FA verification failed ({ec_val}): {em_val or 'Invalid code'}")
            if resp.status_code >= 400:
                raise AppleAuthError(f"2FA code rejected by Apple (HTTP {resp.status_code})")

        with _LOCKOUT_LOCK:
            _WRONG_2FA_COUNTS.pop(_email_lockout_key(self.email), None)
        # Re-authenticate with fresh OTP from the EXACT SAME private PC identity (now trusted!)
        return await self.login(password, skip_guard=True, _post_2fa=True)

    async def _fetch_xcode_token(
        self,
        client: httpx.AsyncClient,
        spd: dict[str, Any],
    ) -> dict[str, Any]:
        app_name = "com.apple.gs.xcode.auth"

        # If Apple already included the xcode token inside spd['t'], use it directly
        t_map = spd.get("t") if isinstance(spd.get("t"), dict) else {}
        existing_node = t_map.get(app_name) if isinstance(t_map.get(app_name), dict) else {}
        if existing_node.get("token"):
            self.token = str(existing_node["token"])
            self.expiry = _normalize_expiry_iso(existing_node.get("expiry"))
            _auth_trace("xcode token found directly in spd['t']")
            return {
                "email": self.email,
                "adsid": self.adsid,
                "token": self.token,
                "expiry": self.expiry,
            }

        sk = spd.get("sk")
        c_val = spd.get("c")
        adsid = spd.get("adsid")
        idms_tok = spd.get("GsIdmsToken")
        if not isinstance(sk, bytes) or c_val is None or not adsid or not idms_tok:
            raise AppleAuthError("Apple GSA session payload is missing required token derivation fields")

        fresh_ani, _ = await self._fresh_private_anisette()
        checksum = hmac.new(sk, f"apptokens{adsid}{app_name}".encode("utf-8"), hashlib.sha256).digest()
        gsa_headers = {
            "Content-Type": "text/x-xml-plist",
            "Accept": "text/x-xml-plist",
            "Accept-Language": "en-us",
            "Connection": "close",
            "User-Agent": "akd/1.0 CFNetwork/978.0.7 Darwin/18.7.0",
            "X-MMe-Client-Info": fresh_ani["X-MMe-Client-Info"],
            "X-Apple-App-Info": "com.apple.gs.xcode.auth",
            "X-Xcode-Version": XCODE_VERSION,
        }
        tok_xml = _gsa_envelope(
            fresh_ani,
            {
                "app": [app_name],
                "c": c_val,
                "checksum": checksum,
                "o": "apptokens",
                "t": idms_tok,
                "u": adsid,
            },
        )
        r = await client.post(GSA_URL, content=tok_xml, headers=gsa_headers)
        r.raise_for_status()
        resp = _load_apple_plist(r.content, "GSA apptokens").get("Response")
        if not isinstance(resp, dict):
            raise AppleAuthError("Apple GSA apptokens returned an unexpected response structure")
        status = resp.get("Status") if isinstance(resp.get("Status"), dict) else {}
        ec = _safe_int(status.get("ec"), 0)
        _auth_trace(f"apptokens status ec={ec} has_et={bool(resp.get('et'))}")
        if ec != 0:
            _trip_lockout_guard(self.email, ec)
            raise AppleAuthError(
                f"Failed to acquire Xcode app token ({ec}): {status.get('em')}"
            )

        et = resp.get("et")
        if isinstance(et, bytes) and et:
            decrypted = _decrypt_gcm_or_cbc(sk, et)
            tok_plist = _load_apple_plist(decrypted, "GSA decrypted apptokens")
            status_code = tok_plist.get("status-code")
            if status_code is not None and _safe_int(status_code, 200) != 200:
                raise AppleAuthError(f"Apple apptokens rejected request (status-code {status_code})")
            dec_t_map = tok_plist.get("t") if isinstance(tok_plist.get("t"), dict) else {}
            tok_node = dec_t_map.get(app_name) if isinstance(dec_t_map.get(app_name), dict) else {}
            if tok_node.get("token"):
                self.token = str(tok_node["token"])
                self.expiry = _normalize_expiry_iso(tok_node.get("expiry"))

        if not self.token:
            raise AppleAuthError("Apple did not return a com.apple.gs.xcode.auth developer token")

        return {
            "email": self.email,
            "adsid": self.adsid,
            "token": self.token,
            "expiry": self.expiry,
        }

    # --- Apple Developer Portal XML-RPC API (verified against production isideload / Xcode) ---
    def _build_portal_request(
        self,
        endpoint: str,
        anisette: dict[str, str],
        extra: dict[str, Any] | None = None,
    ) -> tuple[str, dict[str, str], dict[str, Any]]:
        if not self.token or not self.adsid:
            raise AppleSessionExpiredError("Not authenticated with Apple Developer Services")

        payload = {
            "clientId": DEV_CLIENT_ID,
            "protocolVersion": "QH65B2",
            "requestId": str(uuid.uuid4()).upper(),
            "userLocale": ["en_US"],
            **(extra or {}),
        }
        headers = {
            **anisette,
            "X-Apple-GS-Token": self.token,
            "X-Apple-I-Identity-Id": self.adsid,
            "X-Apple-App-Info": "com.apple.gs.xcode.auth",
            "X-Apple-I-Locale": "en_US",
            "Content-Type": "text/x-xml-plist",
            "Accept": "text/x-xml-plist",
            "Accept-Language": "en-us",
            "Connection": "close",
            "User-Agent": XCODE_USER_AGENT,
            "X-Xcode-Version": XCODE_VERSION,
        }
        url = f"{DEV_PORTAL_BASE}/{endpoint}?clientId={DEV_CLIENT_ID}"
        return url, headers, payload

    async def _portal_request(self, endpoint: str, extra: dict[str, Any] | None = None) -> dict[str, Any]:
        anisette, _ = await self._fresh_private_anisette()
        url, headers, payload = self._build_portal_request(endpoint, anisette, extra)
        async with httpx.AsyncClient(timeout=25.0, verify=_apple_ssl_context()) as client:
            resp = await client.post(
                url,
                content=plistlib.dumps(payload, fmt=plistlib.FMT_XML),
                headers=headers,
            )
            if resp.status_code == 401:
                raise AppleSessionExpiredError("Apple Developer Portal session expired (HTTP 401)")
            resp.raise_for_status()
            data = _load_apple_plist(resp.content, f"Developer Portal {endpoint}")

        raw_code = data.get("resultCode", 0)
        try:
            code = int(raw_code) if raw_code is not None else 0
        except (TypeError, ValueError):
            code = -1

        if code != 0:
            msg = data.get("userString") or data.get("resultString") or "Request rejected"
            if code in _SESSION_EXPIRED_CODES or "session has expired" in str(msg).lower():
                raise AppleSessionExpiredError(f"Apple Developer Portal session expired ({code}): {msg}")
            raise AppleAuthError(f"Apple Developer Portal error ({code}): {msg}")
        return data

    async def list_teams(self) -> list[dict[str, Any]]:
        data = await self._portal_request("listTeams.action")
        return list(data.get("teams") or [])

    async def list_devices(self, team_id: str) -> list[dict[str, Any]]:
        data = await self._portal_request("ios/listDevices.action", {"teamId": team_id})
        return list(data.get("devices") or [])

    async def add_device(self, team_id: str, udid: str, name: str) -> dict[str, Any]:
        clean_name = _sanitize_portal_name(name, fallback="SignForge iPhone", max_len=48)
        try:
            return await self._portal_request(
                "ios/addDevice.action",
                {"teamId": team_id, "deviceNumber": udid, "name": clean_name},
            )
        except AppleAuthError as exc:
            # 35 = A device with number '...' already exists on this team
            if "(35)" in str(exc):
                return {"resultCode": 0, "device": {"deviceNumber": udid, "name": clean_name}}
            raise

    async def list_app_ids(self, team_id: str) -> dict[str, Any]:
        data = await self._portal_request("ios/listAppIds.action", {"teamId": team_id})
        raw_ids = data.get("appIds")
        app_ids = [item for item in raw_ids if isinstance(item, dict)] if isinstance(raw_ids, list) else []
        max_qty = _safe_int(data.get("maxQuantity"), 10)
        avail_qty = _safe_int(data.get("availableQuantity"), max(0, max_qty - len(app_ids)))
        return {
            "app_ids": app_ids,
            "used": len(app_ids),
            "max_quantity": max_qty,
            "available_quantity": avail_qty,
        }

    async def delete_app_id(self, team_id: str, app_id_id: str) -> None:
        await self._portal_request(
            "ios/deleteAppId.action",
            {"teamId": team_id, "appIdId": app_id_id},
        )

    async def ensure_app_id_detail(
        self, team_id: str, bundle_id: str, app_name: str
    ) -> tuple[str, str, dict[str, Any]]:
        """Case-insensitively find or register an App ID, returning (appIdId, exact_identifier, features)."""
        info = await self.list_app_ids(team_id)
        target_lower = bundle_id.lower()
        for item in info["app_ids"]:
            if str(item.get("identifier") or "").lower() == target_lower and item.get("appIdId"):
                feats = item.get("features") if isinstance(item.get("features"), dict) else {}
                return str(item["appIdId"]), str(item["identifier"]), dict(feats)
        safe_name = _sanitize_portal_name(app_name, fallback="SignForge App", max_len=40)
        created = await self._portal_request(
            "ios/addAppId.action",
            {"teamId": team_id, "identifier": bundle_id, "name": safe_name},
        )
        app_id_node = created.get("appId") if isinstance(created.get("appId"), dict) else {}
        if not app_id_node.get("appIdId"):
            raise AppleAuthError("Apple Developer Portal did not return an appIdId when registering App ID")
        feats = app_id_node.get("features") if isinstance(app_id_node.get("features"), dict) else {}
        return str(app_id_node["appIdId"]), str(app_id_node.get("identifier") or bundle_id), dict(feats)

    async def ensure_app_id(self, team_id: str, bundle_id: str, app_name: str) -> str:
        app_id_id, _, _ = await self.ensure_app_id_detail(team_id, bundle_id, app_name)
        return app_id_id

    async def list_app_groups(self, team_id: str) -> list[dict[str, Any]]:
        data = await self._portal_request("ios/listApplicationGroups.action", {"teamId": team_id})
        raw = data.get("applicationGroupList")
        return [g for g in raw if isinstance(g, dict)] if isinstance(raw, list) else []

    async def ensure_app_group(self, team_id: str, name: str, identifier: str) -> str:
        groups = await self.list_app_groups(team_id)
        target_lower = identifier.lower()
        for g in groups:
            if str(g.get("identifier") or "").lower() == target_lower and g.get("applicationGroup"):
                return str(g["applicationGroup"])
        safe_name = _sanitize_portal_name(name, fallback="SignForge Group", max_len=40)
        created = await self._portal_request(
            "ios/addApplicationGroup.action",
            {"teamId": team_id, "name": safe_name, "identifier": identifier},
        )
        grp_node = created.get("applicationGroup") if isinstance(created.get("applicationGroup"), dict) else {}
        if not grp_node.get("applicationGroup"):
            raise AppleAuthError("Apple Developer Portal did not return an applicationGroup ID")
        return str(grp_node["applicationGroup"])

    async def enable_app_groups_on_app_id(self, team_id: str, app_id_id: str) -> None:
        await self._portal_request(
            "ios/updateAppId.action",
            {"teamId": team_id, "appIdId": app_id_id, "APG3427HIY": True},
        )

    async def disable_app_groups_on_app_id(self, team_id: str, app_id_id: str) -> None:
        await self._portal_request(
            "ios/updateAppId.action",
            {"teamId": team_id, "appIdId": app_id_id, "APG3427HIY": False},
        )

    async def assign_app_group_to_app_id(self, team_id: str, app_id_id: str, app_group_id: str) -> None:
        await self._portal_request(
            "ios/assignApplicationGroupToAppId.action",
            {"teamId": team_id, "applicationGroups": app_group_id, "appIdId": app_id_id},
        )

    async def get_cert_machine_id(self, team_id: str, serial_hex: str) -> str | None:
        norm = serial_hex.lstrip("0").upper()
        certs = await self.list_development_certs(team_id)
        for c in certs:
            c_ser = str(c.get("serialNumber") or "").lstrip("0").upper()
            if c_ser == norm and c.get("machineId"):
                return str(c["machineId"])
        return None

    async def list_development_certs(self, team_id: str) -> list[dict[str, Any]]:
        data = await self._portal_request("ios/listAllDevelopmentCerts.action", {"teamId": team_id})
        return list(data.get("certificates") or [])

    async def revoke_development_cert(self, team_id: str, serial_number: str) -> None:
        await self._portal_request(
            "ios/revokeDevelopmentCert.action",
            {"teamId": team_id, "serialNumber": serial_number},
        )

    async def create_dev_certificate_p12(
        self, team_id: str, out_p12_path: Path, p12_password: str = "signforge"
    ) -> Path:
        private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        # RFC 5280 limits X.509 COMMON_NAME (ub-common-name-length) to 64 characters max
        cn_value = f"SignForge ({self.email[:50]})"
        csr = (
            x509.CertificateSigningRequestBuilder()
            .subject_name(
                x509.Name(
                    [
                        x509.NameAttribute(NameOID.COMMON_NAME, cn_value),
                        x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
                    ]
                )
            )
            .sign(private_key, hashes.SHA256())
        )
        csr_pem = csr.public_bytes(serialization.Encoding.PEM).decode("ascii")
        machine_id = str(uuid.uuid4()).upper()

        try:
            resp = await self._portal_request(
                "ios/submitDevelopmentCSR.action",
                {"teamId": team_id, "csrContent": csr_pem, "machineId": machine_id, "machineName": "SignForge PC"},
            )
        except AppleAuthError as exc:
            # 7460 = Account reached active iOS Development certificate limit.
            # Revoke only ONE cert: prefer stale SignForge PC certs FIRST, other machines SECOND,
            # and PROTECT SignForge Mobile certs LAST so PC <-> Mobile never fight in a revoke loop!
            if "(7460)" not in str(exc):
                raise
            old_certs = await self.list_development_certs(team_id)

            def _revoke_priority(c: dict[str, Any]) -> int:
                mname = str(c.get("machineName") or "").strip().lower()
                if mname == "signforge pc":
                    return 0
                if "signforge mobile" in mname:
                    return 2
                return 1

            prioritized = sorted(old_certs, key=_revoke_priority)
            revoked_one = False
            for old_cert in prioritized:
                serial = old_cert.get("serialNumber")
                if not serial:
                    continue
                try:
                    await self.revoke_development_cert(team_id, str(serial))
                    revoked_one = True
                    break
                except AppleAuthError:
                    continue
            if not revoked_one:
                raise AppleAuthError(
                    "Certificate limit reached (7460) and no revocable iOS Development certificate was found on this team."
                )
            resp = await self._portal_request(
                "ios/submitDevelopmentCSR.action",
                {"teamId": team_id, "csrContent": csr_pem, "machineId": machine_id, "machineName": "SignForge PC"},
            )

        cert_request = resp.get("certRequest") or {}
        cert_der = cert_request.get("certContent")
        req_id = cert_request.get("certRequestId")
        expected_pub = private_key.public_key().public_bytes(
            serialization.Encoding.DER,
            serialization.PublicFormat.SubjectPublicKeyInfo,
        )
        if not cert_der:
            certs = await self.list_development_certs(team_id)
            matched = None
            for c in certs:
                raw_c = c.get("certContent")
                if not raw_c:
                    continue
                try:
                    cand_pub = x509.load_der_x509_certificate(raw_c).public_key().public_bytes(
                        serialization.Encoding.DER,
                        serialization.PublicFormat.SubjectPublicKeyInfo,
                    )
                    if cand_pub == expected_pub:
                        matched = c
                        break
                except Exception:
                    continue
            if not matched:
                matched = next(
                    (
                        c
                        for c in certs
                        if c.get("certContent")
                        and (c.get("machineId") == machine_id or (req_id and c.get("certificateId") == req_id))
                    ),
                    None,
                )
            if not matched:
                raise AppleAuthError("Apple did not return matching development certificate content")
            cert_der = matched["certContent"]

        cert = x509.load_der_x509_certificate(cert_der)
        cas: list[x509.Certificate] | None = None
        if APPLE_WWDR_G3_PEM.is_file():
            try:
                cas = [x509.load_pem_x509_certificate(APPLE_WWDR_G3_PEM.read_bytes())]
            except Exception:
                cas = None

        p12_bytes = pkcs12.serialize_key_and_certificates(
            name=b"SignForge Dev Cert",
            key=private_key,
            cert=cert,
            cas=cas,
            encryption_algorithm=serialization.BestAvailableEncryption(p12_password.encode("utf-8")),
        )
        out_p12_path.parent.mkdir(parents=True, exist_ok=True)
        tmp_p12 = out_p12_path.with_suffix(f".{uuid.uuid4().hex[:6]}.tmp")
        try:
            tmp_p12.write_bytes(p12_bytes)
            os.replace(tmp_p12, out_p12_path)
        finally:
            tmp_p12.unlink(missing_ok=True)
        return out_p12_path

    async def download_provisioning_profile(
        self, team_id: str, app_id_id: str, out_profile_path: Path
    ) -> Path:
        resp = await self._portal_request(
            "ios/downloadTeamProvisioningProfile.action",
            {"teamId": team_id, "appIdId": app_id_id},
        )
        prof_node = resp.get("provisioningProfile")
        profile_data = prof_node.get("encodedProfile") if isinstance(prof_node, dict) else None
        if isinstance(profile_data, str) and profile_data:
            try:
                profile_data = base64.b64decode(profile_data)
            except Exception:
                profile_data = None
        if not isinstance(profile_data, (bytes, bytearray)) or not profile_data:
            raise AppleAuthError("Apple did not return encoded provisioning profile")
        out_profile_path.parent.mkdir(parents=True, exist_ok=True)
        out_profile_path.write_bytes(bytes(profile_data))
        return out_profile_path


def _decrypt_gcm_or_cbc(sk: bytes, blob: bytes) -> bytes:
    """Decrypt Apple app-token envelope (AES-256-GCM with 3-byte XYZ header, 16-byte IV, 16-byte tag)."""
    if len(blob) >= 35 and blob[:3] == b"XYZ":
        aad = blob[:3]
        iv = blob[3:19]
        ct = blob[19:-16]
        tag = blob[-16:]
        cipher = Cipher(algorithms.AES(sk), modes.GCM(iv, tag))
        dec = cipher.decryptor()
        dec.authenticate_additional_data(aad)
        return dec.update(ct) + dec.finalize()
    return _decrypt_cbc(sk, blob)


def dump_session_json(session_data: dict[str, Any]) -> str:
    """Serialize and protect Apple session tokens with Windows DPAPI before storing in SQLite."""
    return protect_secret(json.dumps(session_data))


def load_session_json(raw: str | None) -> dict[str, Any]:
    """Load Apple session dict (transparently decrypts DPAPI blobs and legacy plaintext JSON)."""
    if not raw:
        return {}
    try:
        plain = unprotect_secret(raw)
        parsed = json.loads(plain)
        return parsed if isinstance(parsed, dict) else {}
    except Exception:
        return {}
