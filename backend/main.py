from __future__ import annotations

import asyncio
import os
import shutil
import signal
import sys
import time
from contextlib import asynccontextmanager
from urllib.parse import urlparse

from fastapi import FastAPI, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

from api.routes import router
from core.auto_refresh import shield_daemon
from core.companion import companion_bridge
from core.config import (
    APP_DATA_DIR,
    APP_VERSION,
    BACKEND_HOST,
    BACKEND_PORT,
    CACHE_DIR,
    FRONTEND_DIST,
    TEMP_DIR,
    ensure_app_dirs,
)

ALLOWED_ORIGINS = [
    f"http://{BACKEND_HOST}:{BACKEND_PORT}",
    f"http://localhost:{BACKEND_PORT}",
    "http://127.0.0.1:5173",
    "http://localhost:5173",
    "http://tauri.localhost",
    "https://tauri.localhost",
    "tauri://localhost",
]

_ALLOWED_HOSTS = {"127.0.0.1", "localhost", "[::1]", "testserver"}


def is_allowed_origin(origin: str | None) -> bool:
    """Allow only local loopback and Tauri origins so external websites cannot invoke SignForge APIs."""
    if not origin:
        return True
    if origin in ALLOWED_ORIGINS:
        return True
    try:
        parsed = urlparse(origin)
        if parsed.scheme in ("http", "https") and parsed.hostname in ("127.0.0.1", "localhost"):
            return True
    except Exception:
        pass
    return False


def is_allowed_host(host_header: str | None) -> bool:
    """Block DNS-rebinding attacks by requiring loopback Host headers."""
    if not host_header:
        return True
    host_only = host_header.strip().lower()
    if host_only.startswith("["):
        host_only = host_only.split("]", 1)[0] + "]"
    elif ":" in host_only:
        host_only = host_only.rsplit(":", 1)[0]
    return host_only in _ALLOWED_HOSTS


def _prune_stale_temp_artifacts() -> None:
    """Clean up leftover signing workspaces (ephemeral signing.pem), uploads, tweaks, and stale cache."""
    now = time.time()
    for pattern in ("upload_*.ipa", "signed_*.ipa"):
        for old_file in TEMP_DIR.glob(pattern):
            try:
                old_file.unlink(missing_ok=True)
            except OSError:
                pass
    for prefix in ("signforge_*", "job_creds_*"):
        for old_dir in TEMP_DIR.glob(prefix):
            if old_dir.is_dir():
                shutil.rmtree(old_dir, ignore_errors=True)
    tweaks_dir = TEMP_DIR / "tweaks"
    if tweaks_dir.is_dir():
        for tw in tweaks_dir.iterdir():
            try:
                if tw.is_file() and (now - tw.stat().st_mtime) > 86400.0:
                    tw.unlink(missing_ok=True)
            except OSError:
                pass
    for cached_ipa in CACHE_DIR.glob("*.ipa"):
        try:
            if cached_ipa.is_file() and (now - cached_ipa.stat().st_mtime) > 86400.0:
                cached_ipa.unlink(missing_ok=True)
        except OSError:
            pass


def _is_pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    if os.name == "nt":
        return True  # Windows uses Job Object JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


async def _watch_parent_pid(parent_pid: int) -> None:
    """Exit cleanly on macOS/Linux if the spawning Tauri desktop process terminates abruptly."""
    while True:
        await asyncio.sleep(3.0)
        if not _is_pid_alive(parent_pid):
            try:
                await companion_bridge.shutdown()
                await shield_daemon.stop()
            except Exception:
                pass
            try:
                os.kill(os.getpid(), signal.SIGTERM)
            except Exception:
                os._exit(0)
            return


@asynccontextmanager
async def lifespan(_app: FastAPI):
    ensure_app_dirs()
    _prune_stale_temp_artifacts()
    shield_daemon.start()
    try:
        await companion_bridge.start_if_enabled()
    except Exception:
        pass
    watchdog_task: asyncio.Task[None] | None = None
    raw_ppid = (os.environ.get("SIGNFORGE_PARENT_PID") or "").strip()
    if raw_ppid.isdigit() and os.name != "nt":
        watchdog_task = asyncio.create_task(_watch_parent_pid(int(raw_ppid)))
    try:
        yield
    finally:
        if watchdog_task and not watchdog_task.done():
            watchdog_task.cancel()
        await companion_bridge.shutdown()
        await shield_daemon.stop()


app = FastAPI(
    title="SignForge Engine",
    version=APP_VERSION,
    lifespan=lifespan,
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=ALLOWED_ORIGINS,
    allow_origin_regex=r"^https?://(127\.0\.0\.1|localhost)(:\d+)?$",
    allow_credentials=False,
    allow_methods=["GET", "POST", "PATCH", "DELETE", "OPTIONS"],
    allow_headers=["Content-Type", "Accept"],
)


@app.middleware("http")
async def enforce_local_origin(request: Request, call_next):
    if not is_allowed_host(request.headers.get("host")):
        return JSONResponse(status_code=403, content={"detail": "Non-local Host header is forbidden"})
    origin = request.headers.get("origin")
    if request.method in ("POST", "PUT", "PATCH", "DELETE") and origin and not is_allowed_origin(origin):
        return JSONResponse(status_code=403, content={"detail": "Cross-origin requests are forbidden"})
    response = await call_next(request)
    response.headers.setdefault("X-Content-Type-Options", "nosniff")
    response.headers.setdefault("X-Frame-Options", "DENY")
    response.headers.setdefault("Referrer-Policy", "no-referrer")
    response.headers.setdefault(
        "Content-Security-Policy",
        "default-src 'self'; img-src 'self' data: https:; style-src 'self' 'unsafe-inline'; "
        "script-src 'self'; connect-src 'self' ws://127.0.0.1:* ws://localhost:* http://127.0.0.1:* http://localhost:*; "
        "frame-ancestors 'none'",
    )
    return response


app.include_router(router)

if (FRONTEND_DIST / "index.html").is_file():
    assets_dir = FRONTEND_DIST / "assets"
    if assets_dir.is_dir():
        app.mount("/assets", StaticFiles(directory=str(assets_dir)), name="assets")

    @app.get("/{full_path:path}")
    async def serve_spa(full_path: str):
        if full_path == "api" or full_path.startswith("api/"):
            raise HTTPException(status_code=404, detail="API endpoint not found")
        dist_root = FRONTEND_DIST.resolve()
        candidate = (dist_root / full_path).resolve()
        if full_path and candidate.is_relative_to(dist_root) and candidate.is_file():
            return FileResponse(str(candidate))
        return FileResponse(str(dist_root / "index.html"), headers={"Cache-Control": "no-cache"})


def _ensure_stdio_for_windowless_exe() -> None:
    """
    On Windows GUI executables (PyInstaller console=False), sys.stdout and sys.stderr are None,
    which crashes Uvicorn's ColourizedFormatter (.isatty()). Redirect safely to engine.log or devnull.
    """
    if sys.stdout is not None and sys.stderr is not None:
        return
    try:
        ensure_app_dirs()
        log_fp = (APP_DATA_DIR / "engine.log").open("a", encoding="utf-8", buffering=1)
    except Exception:
        log_fp = open(os.devnull, "w", encoding="utf-8")
    if sys.stdout is None:
        sys.stdout = log_fp
    if sys.stderr is None:
        sys.stderr = log_fp


if __name__ == "__main__":
    _ensure_stdio_for_windowless_exe()
    import uvicorn

    uvicorn.run(
        app,
        host=BACKEND_HOST,
        port=BACKEND_PORT,
        reload=False,
        log_level="warning",
        use_colors=False,
    )
