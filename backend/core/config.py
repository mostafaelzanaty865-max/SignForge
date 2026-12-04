from __future__ import annotations

import os
import shutil
import sys
from pathlib import Path

APP_VERSION = "2.0.3"

IS_FROZEN = bool(getattr(sys, "frozen", False))
BUNDLE_DIR = Path(getattr(sys, "_MEIPASS", Path(__file__).resolve().parents[1]))
EXE_DIR = Path(sys.executable).resolve().parent if IS_FROZEN else Path(__file__).resolve().parents[2]

PROJECT_ROOT = EXE_DIR if IS_FROZEN else Path(__file__).resolve().parents[2]
BACKEND_ROOT = BUNDLE_DIR if IS_FROZEN else PROJECT_ROOT / "backend"
BIN_DIR = EXE_DIR / "bin" if IS_FROZEN else PROJECT_ROOT / "bin"


def _resolve_frontend_dist() -> Path:
    candidates = [
        BUNDLE_DIR / "frontend_dist",
        EXE_DIR / "frontend_dist",
        EXE_DIR.parent / "frontend_dist",
        PROJECT_ROOT / "frontend" / "dist",
    ]
    for c in candidates:
        if c.is_dir() and (c / "index.html").is_file():
            return c
    return PROJECT_ROOT / "frontend" / "dist"


def _resolve_cert_file(name: str) -> Path:
    candidates = [
        Path(__file__).resolve().parent / "certs" / name,
        BUNDLE_DIR / "core" / "certs" / name,
        EXE_DIR / "certs" / name,
    ]
    for c in candidates:
        if c.is_file():
            return c
    return Path(__file__).resolve().parent / "certs" / name


FRONTEND_DIST = _resolve_frontend_dist()
APPLE_ROOTS_PEM = _resolve_cert_file("apple_roots.pem")
APPLE_WWDR_G3_PEM = _resolve_cert_file("apple_wwdr_g3.pem")

def _resolve_app_data_dir() -> Path:
    override = (os.environ.get("SIGNFORGE_DATA_DIR") or "").strip()
    if override:
        return Path(override)
    if sys.platform == "win32":
        return Path(os.environ.get("LOCALAPPDATA") or str(Path.home())) / "SignForge"
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "SignForge"
    xdg = (os.environ.get("XDG_CONFIG_HOME") or "").strip()
    return (Path(xdg) if xdg else Path.home() / ".config") / "SignForge"


APP_DATA_DIR = _resolve_app_data_dir()
DB_PATH = APP_DATA_DIR / "signforge.db"
CERTS_DIR = APP_DATA_DIR / "certs"
PROFILES_DIR = APP_DATA_DIR / "profiles"
IPA_VAULT_DIR = APP_DATA_DIR / "ipa_vault"
PAIRINGS_DIR = APP_DATA_DIR / "pairings"
CACHE_DIR = APP_DATA_DIR / "cache"
TEMP_DIR = APP_DATA_DIR / "temp"

ANISETTE_REGISTRY_URL = "https://servers.sidestore.io/servers.json"

# Mutually-compatible Apple ADI (Windows/macOS) Anisette v3 endpoints
DEFAULT_ANISETTE_SERVERS = [
    "https://ani.jkcoxson.com",
    "https://new.ani.sidestore.io",
    "https://mac-ani.jkcoxson.com",
]

def _parse_backend_port() -> int:
    raw = (os.environ.get("SIGNFORGE_PORT") or "18420").strip()
    try:
        port = int(raw)
        if 1 <= port <= 65535:
            return port
    except ValueError:
        pass
    return 18420


BACKEND_HOST = "127.0.0.1"
BACKEND_PORT = _parse_backend_port()


def ensure_app_dirs() -> None:
    for directory in (
        APP_DATA_DIR,
        CERTS_DIR,
        PROFILES_DIR,
        IPA_VAULT_DIR,
        PAIRINGS_DIR,
        CACHE_DIR,
        TEMP_DIR,
    ):
        directory.mkdir(parents=True, exist_ok=True)


def find_signer_binary() -> tuple[str | None, str | None]:
    """Return (kind, path) for the preferred available native signer binary (rcodesign preferred over zsign)."""
    search_roots = [
        EXE_DIR,
        EXE_DIR.parent,
        BUNDLE_DIR,
        BIN_DIR,
        PROJECT_ROOT / "bin",
    ]
    # Always prefer rcodesign across ALL search roots before falling back to zsign
    exe_ext = ".exe" if sys.platform == "win32" else ""
    for kind, rel_paths in (
        ("rcodesign", (Path("bin") / f"rcodesign{exe_ext}", Path(f"rcodesign{exe_ext}"))),
        ("zsign", (Path("bin") / f"zsign{exe_ext}", Path(f"zsign{exe_ext}"))),
    ):
        seen: set[Path] = set()
        for root in search_roots:
            for rel in rel_paths:
                candidate = (root / rel).resolve()
                if candidate in seen:
                    continue
                seen.add(candidate)
                if candidate.is_file():
                    return kind, str(candidate)
        found = shutil.which(kind)
        if found:
            return kind, found

    return None, None
