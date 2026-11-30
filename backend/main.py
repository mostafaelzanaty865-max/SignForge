from __future__ import annotations

from contextlib import asynccontextmanager
from urllib.parse import urlparse

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

from api.routes import router
from core.auto_refresh import shield_daemon
from core.config import BACKEND_HOST, BACKEND_PORT, FRONTEND_DIST, ensure_app_dirs

ALLOWED_ORIGINS = [
    f"http://{BACKEND_HOST}:{BACKEND_PORT}",
    f"http://localhost:{BACKEND_PORT}",
    "http://127.0.0.1:5173",
    "http://localhost:5173",
    "http://tauri.localhost",
    "https://tauri.localhost",
    "tauri://localhost",
]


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


@asynccontextmanager
async def lifespan(_app: FastAPI):
    ensure_app_dirs()
    shield_daemon.start()
    try:
        yield
    finally:
        await shield_daemon.stop()


app = FastAPI(
    title="SignForge Engine",
    version="1.0.0",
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
    origin = request.headers.get("origin")
    if request.method in ("POST", "PUT", "PATCH", "DELETE") and origin and not is_allowed_origin(origin):
        return JSONResponse(status_code=403, content={"detail": "Cross-origin requests are forbidden"})
    return await call_next(request)


app.include_router(router)

if FRONTEND_DIST.is_dir():
    assets_dir = FRONTEND_DIST / "assets"
    if assets_dir.is_dir():
        app.mount("/assets", StaticFiles(directory=str(assets_dir)), name="assets")

    @app.get("/{full_path:path}")
    async def serve_spa(full_path: str):
        dist_root = FRONTEND_DIST.resolve()
        candidate = (dist_root / full_path).resolve()
        if full_path and candidate.is_relative_to(dist_root) and candidate.is_file():
            return FileResponse(str(candidate))
        return FileResponse(str(dist_root / "index.html"))


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host=BACKEND_HOST, port=BACKEND_PORT, reload=False, log_level="warning")
