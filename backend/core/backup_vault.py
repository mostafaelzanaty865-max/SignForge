# Copyright (c) 2026 Mostafa Elzanaty
# SPDX-License-Identifier: GPL-3.0-or-later

"""Encrypted SignForge Configuration Backup & Restore (`.sfbak`).

Uses PBKDF2-HMAC-SHA256 (600,000 iterations) + AES-256-GCM authenticated encryption
to safely export & restore non-credential SignForge preferences (subscribed open-source
repo sources, Shield policy, Anisette servers, notification settings) across machines.
Apple ID passwords and P12 private keys are intentionally excluded from backups.
"""

from __future__ import annotations

import base64
import json
import os
from datetime import datetime, timezone
from typing import Any

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC

BACKUP_FORMAT = "signforge-backup-v1"
_PBKDF2_ITERS = 600_000
_MIN_PASSPHRASE_LEN = 6


def _derive_key(passphrase: str, salt: bytes) -> bytes:
    kdf = PBKDF2HMAC(
        algorithm=hashes.SHA256(),
        length=32,
        salt=salt,
        iterations=_PBKDF2_ITERS,
    )
    return kdf.derive(passphrase.encode("utf-8"))


_SECRET_MARKERS = ("password", "p12", "private_key", "spd", "token")


def _strip_sensitive_recursive(obj: Any) -> Any:
    if isinstance(obj, dict):
        return {
            k: _strip_sensitive_recursive(v)
            for k, v in obj.items()
            if not any(secret in str(k).lower() for secret in _SECRET_MARKERS)
        }
    if isinstance(obj, list):
        return [_strip_sensitive_recursive(item) for item in obj]
    return obj


def encrypt_backup_payload(payload: dict[str, Any], passphrase: str) -> dict[str, Any]:
    """Encrypt a JSON-serializable SignForge settings dictionary into a `.sfbak` envelope."""
    clean_pass = (passphrase or "").strip()
    if len(clean_pass) < _MIN_PASSPHRASE_LEN:
        raise ValueError(f"Backup passphrase must be at least {_MIN_PASSPHRASE_LEN} characters long")

    # Recursively strip any accidental sensitive keys at every nesting depth before serialization
    safe_payload = _strip_sensitive_recursive(payload)
    plaintext = json.dumps(safe_payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")

    salt = os.urandom(16)
    nonce = os.urandom(12)
    key = _derive_key(clean_pass, salt)
    aad = BACKUP_FORMAT.encode("ascii")
    ciphertext = AESGCM(key).encrypt(nonce, plaintext, aad)

    return {
        "format": BACKUP_FORMAT,
        "created_at": datetime.now(timezone.utc).isoformat(),
        "kdf": "pbkdf2-hmac-sha256",
        "iterations": _PBKDF2_ITERS,
        "cipher": "aes-256-gcm",
        "salt_b64": base64.b64encode(salt).decode("ascii"),
        "nonce_b64": base64.b64encode(nonce).decode("ascii"),
        "ciphertext_b64": base64.b64encode(ciphertext).decode("ascii"),
    }


def decrypt_backup_payload(envelope: dict[str, Any], passphrase: str) -> dict[str, Any]:
    """Authenticate and decrypt a `.sfbak` envelope back into a settings dictionary."""
    if not isinstance(envelope, dict) or envelope.get("format") != BACKUP_FORMAT:
        raise ValueError("Invalid or unsupported SignForge backup format")
    clean_pass = (passphrase or "").strip()
    if not clean_pass:
        raise ValueError("Passphrase is required to decrypt backup")

    try:
        salt = base64.b64decode(str(envelope["salt_b64"]), validate=True)
        nonce = base64.b64decode(str(envelope["nonce_b64"]), validate=True)
        ciphertext = base64.b64decode(str(envelope["ciphertext_b64"]), validate=True)
    except Exception as exc:
        raise ValueError("Corrupted backup encoding") from exc

    if len(salt) != 16 or len(nonce) != 12 or len(ciphertext) < 17:
        raise ValueError("Invalid backup cryptographic parameters")

    iters = int(envelope.get("iterations") or _PBKDF2_ITERS)
    if iters < 100_000 or iters > 2_000_000:
        raise ValueError("Unsupported KDF iteration count in backup")

    kdf = PBKDF2HMAC(algorithm=hashes.SHA256(), length=32, salt=salt, iterations=iters)
    key = kdf.derive(clean_pass.encode("utf-8"))
    aad = BACKUP_FORMAT.encode("ascii")

    try:
        plaintext = AESGCM(key).decrypt(nonce, ciphertext, aad)
    except Exception as exc:
        raise ValueError("Incorrect passphrase or tampered backup file") from exc

    decoded = json.loads(plaintext.decode("utf-8"))
    if not isinstance(decoded, dict):
        raise ValueError("Backup payload root is not an object")
    return decoded
