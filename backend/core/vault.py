from __future__ import annotations

import ctypes
import ctypes.wintypes as wintypes
import base64
import os


class DATA_BLOB(ctypes.Structure):
    _fields_ = [
        ("cbData", wintypes.DWORD),
        ("pbData", ctypes.POINTER(ctypes.c_char)),
    ]


_PREFIX = "dpapi:"


def _dpapi_available() -> bool:
    return os.name == "nt" and hasattr(ctypes, "windll")


def protect_secret(plaintext: str) -> str:
    """Encrypt a secret string using Windows DPAPI tied to the current Windows user."""
    if not plaintext:
        return ""
    raw = plaintext.encode("utf-8")
    if not _dpapi_available():
        return "plain:" + base64.b64encode(raw).decode("ascii")

    crypt32 = ctypes.WinDLL("crypt32", use_last_error=True)
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

    buf = ctypes.create_string_buffer(raw, len(raw))
    in_blob = DATA_BLOB(len(raw), buf)
    out_blob = DATA_BLOB()

    # CRYPTPROTECT_UI_FORBIDDEN = 0x1
    ok = crypt32.CryptProtectData(
        ctypes.byref(in_blob),
        "SignForgeVault",
        None,
        None,
        None,
        0x1,
        ctypes.byref(out_blob),
    )
    if not ok:
        err = ctypes.get_last_error()
        raise OSError(f"Windows DPAPI CryptProtectData failed (Win32 error {err})")

    try:
        encrypted = ctypes.string_at(out_blob.pbData, out_blob.cbData)
    finally:
        kernel32.LocalFree(out_blob.pbData)

    return _PREFIX + base64.b64encode(encrypted).decode("ascii")


def unprotect_secret(blob: str) -> str:
    """Decrypt a secret previously encrypted by protect_secret."""
    if not blob:
        return ""
    if blob.startswith("plain:"):
        return base64.b64decode(blob[6:]).decode("utf-8")
    if not blob.startswith(_PREFIX):
        return blob
    if not _dpapi_available():
        raise RuntimeError("Cannot decrypt Windows DPAPI secret on non-Windows platform")

    encrypted = base64.b64decode(blob[len(_PREFIX) :])
    crypt32 = ctypes.WinDLL("crypt32", use_last_error=True)
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

    buf = ctypes.create_string_buffer(encrypted, len(encrypted))
    in_blob = DATA_BLOB(len(encrypted), buf)
    out_blob = DATA_BLOB()

    ok = crypt32.CryptUnprotectData(
        ctypes.byref(in_blob),
        None,
        None,
        None,
        None,
        0x1,
        ctypes.byref(out_blob),
    )
    if not ok:
        err = ctypes.get_last_error()
        raise OSError(f"Windows DPAPI CryptUnprotectData failed (Win32 error {err})")

    try:
        decrypted = ctypes.string_at(out_blob.pbData, out_blob.cbData)
    finally:
        kernel32.LocalFree(out_blob.pbData)

    return decrypted.decode("utf-8")
