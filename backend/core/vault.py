from __future__ import annotations

import binascii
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
_CRYPT32 = None
_KERNEL32 = None


def _dpapi_available() -> bool:
    return os.name == "nt" and hasattr(ctypes, "windll")


def _get_win32_dpapi():
    global _CRYPT32, _KERNEL32
    if _CRYPT32 is None or _KERNEL32 is None:
        crypt32 = ctypes.WinDLL("crypt32", use_last_error=True)
        crypt32.CryptProtectData.argtypes = [
            ctypes.POINTER(DATA_BLOB),
            wintypes.LPCWSTR,
            ctypes.POINTER(DATA_BLOB),
            ctypes.c_void_p,
            ctypes.c_void_p,
            wintypes.DWORD,
            ctypes.POINTER(DATA_BLOB),
        ]
        crypt32.CryptProtectData.restype = wintypes.BOOL
        crypt32.CryptUnprotectData.argtypes = [
            ctypes.POINTER(DATA_BLOB),
            ctypes.POINTER(wintypes.LPWSTR),
            ctypes.POINTER(DATA_BLOB),
            ctypes.c_void_p,
            ctypes.c_void_p,
            wintypes.DWORD,
            ctypes.POINTER(DATA_BLOB),
        ]
        crypt32.CryptUnprotectData.restype = wintypes.BOOL

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.LocalFree.argtypes = [ctypes.c_void_p]
        kernel32.LocalFree.restype = ctypes.c_void_p

        _CRYPT32 = crypt32
        _KERNEL32 = kernel32
    return _CRYPT32, _KERNEL32


def protect_secret(plaintext: str) -> str:
    """Encrypt a secret string using Windows DPAPI tied to the current Windows user."""
    if not plaintext:
        return ""
    raw = plaintext.encode("utf-8")
    if not _dpapi_available():
        return "plain:" + base64.b64encode(raw).decode("ascii")

    crypt32, kernel32 = _get_win32_dpapi()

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
        try:
            raw = base64.b64decode(blob[6:], validate=True)
        except (binascii.Error, ValueError) as exc:
            raise ValueError("Corrupted vault secret encoding") from exc
        return raw.decode("utf-8")
    if not blob.startswith(_PREFIX):
        return blob
    if not _dpapi_available():
        raise RuntimeError("Cannot decrypt Windows DPAPI secret on non-Windows platform")

    raw_b64 = blob[len(_PREFIX) :]
    if not raw_b64:
        raise ValueError("Empty Windows DPAPI vault secret")
    try:
        encrypted = base64.b64decode(raw_b64, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise ValueError("Corrupted Windows DPAPI vault secret encoding") from exc
    if not encrypted:
        raise ValueError("Empty Windows DPAPI vault secret payload")

    crypt32, kernel32 = _get_win32_dpapi()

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
        raise OSError(
            f"Windows DPAPI could not decrypt this saved secret (Win32 error {err}). "
            "If this database was copied from another PC or Windows user profile, remove and re-add the account/certificate."
        )

    try:
        decrypted = ctypes.string_at(out_blob.pbData, out_blob.cbData)
    finally:
        kernel32.LocalFree(out_blob.pbData)

    return decrypted.decode("utf-8")
