from __future__ import annotations

import asyncio
import hmac
import ipaddress
import os
import re
import secrets
import socket
import subprocess
import sys
import time
import uuid
import zipfile
from pathlib import Path
from typing import Any, Literal
from urllib.parse import urlencode, urljoin, urlparse

import httpx
import uvicorn
from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, Request, UploadFile
from fastapi.responses import FileResponse, JSONResponse
from pydantic import BaseModel, Field

from .auto_refresh import shield_daemon
from .config import (
    APP_VERSION,
    DEFAULT_ANISETTE_SERVERS,
    IPA_VAULT_DIR,
    PAIRINGS_DIR,
    TEMP_DIR,
    ensure_app_dirs,
)
from .db import db
from .device_manager import export_pairing_file, list_devices
from .pipeline import pipeline
from .vault import protect_secret, unprotect_secret

DEFAULT_COMPANION_PORT = 18421
_MAX_COMPANION_UPLOAD_BYTES = 4 * 1024 * 1024 * 1024  # 4 GB
_MAX_REPO_URL_IPA_BYTES = 512 * 1024 * 1024  # 512 MB

# Simple per-client-IP auth failure rate limiter (prevents brute force over LAN)
_AUTH_FAILURES: dict[str, list[float]] = {}
_AUTH_WINDOW_SECONDS = 60.0
_AUTH_MAX_FAILURES = 10


def _detect_local_addresses() -> dict[str, Any]:
    """Detect primary LAN IPv4 and optional Tailscale CGNAT IPv4 without sending network packets."""
    primary_lan: str | None = None
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            sock.connect(("192.0.2.1", 80))
            primary_lan = sock.getsockname()[0]
        finally:
            sock.close()
    except OSError:
        primary_lan = None

    all_ips: list[str] = []
    tailscale_ip: str | None = None
    cgnat_net = ipaddress.ip_network("100.64.0.0/10")

    try:
        hostname = socket.gethostname()
        for info in socket.getaddrinfo(hostname, None, socket.AF_INET):
            addr = info[4][0]
            try:
                ip = ipaddress.ip_address(addr)
            except ValueError:
                continue
            if ip.is_loopback or ip.is_link_local or ip.is_unspecified:
                continue
            if addr not in all_ips:
                all_ips.append(addr)
            if ip in cgnat_net and tailscale_ip is None:
                tailscale_ip = addr
    except OSError:
        pass

    if primary_lan and primary_lan not in all_ips:
        try:
            ip_p = ipaddress.ip_address(primary_lan)
            if not ip_p.is_loopback and not ip_p.is_link_local:
                all_ips.insert(0, primary_lan)
        except ValueError:
            primary_lan = None

    if not primary_lan:
        non_ts = [ip for ip in all_ips if ip != tailscale_ip]
        primary_lan = non_ts[0] if non_ts else (tailscale_ip or "127.0.0.1")

    return {
        "pc_name": socket.gethostname(),
        "lan_ip": primary_lan,
        "tailscale_ip": tailscale_ip,
        "all_ips": all_ips,
    }


def _validate_public_https_url(raw_url: str) -> str:
    """Validate an external repo IPA download URL and block SSRF into non-global/private/CGNAT/loopback hosts."""
    clean = (raw_url or "").strip()
    parsed = urlparse(clean)
    if parsed.scheme != "https" or not parsed.hostname:
        raise ValueError("Repo IPA URL must use https:// with a valid hostname")
    host = parsed.hostname.lower().strip(".")
    if host in ("localhost", "127.0.0.1", "::1") or host.endswith(".local") or host.endswith(".internal"):
        raise ValueError("Localhost and local network addresses are not permitted")
    try:
        ip = ipaddress.ip_address(host)
        if not ip.is_global:
            raise ValueError("Private, CGNAT, or reserved IP addresses are not permitted")
        return clean
    except ValueError as exc:
        if "not permitted" in str(exc):
            raise
    # Resolve hostname and verify every returned IP is globally routable (fail CLOSED on DNS errors!)
    try:
        infos = socket.getaddrinfo(host, parsed.port or 443, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise ValueError(f"Could not resolve repository host '{host}': {exc}") from exc
    if not infos:
        raise ValueError(f"Repository host '{host}' returned no DNS records")
    for info in infos:
        addr = info[4][0]
        try:
            resolved_ip = ipaddress.ip_address(addr)
        except ValueError:
            continue
        if not resolved_ip.is_global:
            raise ValueError("Hostname resolved to a private, CGNAT, or reserved IP address (not permitted)")
    return clean


def _get_or_create_companion_token(rotate: bool = False) -> str:
    """Retrieve (or generate/rotate) the DPAPI-protected 256-bit Companion Bearer token."""
    if not rotate:
        enc = db.get_raw_setting("companion_token_enc")
        if isinstance(enc, str) and enc.strip():
            try:
                token = unprotect_secret(enc)
                if token and len(token) >= 24:
                    return token
            except Exception:
                pass
    new_token = secrets.token_urlsafe(32)
    db.update_settings({"companion_token_enc": protect_secret(new_token)})
    return new_token


def get_companion_port() -> int:
    settings = db.get_settings()
    try:
        port = int(settings.get("companion_port", DEFAULT_COMPANION_PORT))
        if 1024 <= port <= 65535:
            return port
    except (TypeError, ValueError):
        pass
    return DEFAULT_COMPANION_PORT


# Cached read-only Windows Firewall check (never alters system state)
_FIREWALL_CACHE: tuple[float, int, bool] | None = None


def _check_windows_firewall_rule(port: int) -> bool | None:
    """Read-only check whether a Windows Firewall inbound rule exists for the Companion Bridge port."""
    global _FIREWALL_CACHE
    if sys.platform != "win32":
        return None
    now = time.monotonic()
    if _FIREWALL_CACHE and _FIREWALL_CACHE[1] == port and (now - _FIREWALL_CACHE[0]) < 30.0:
        return _FIREWALL_CACHE[2]
    try:
        creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        proc = subprocess.run(
            ["netsh", "advfirewall", "firewall", "show", "rule", "name=SignForge Companion Bridge"],
            capture_output=True,
            text=True,
            timeout=1.5,
            creationflags=creationflags,
        )
        present = proc.returncode == 0 and str(port) in (proc.stdout or "")
    except Exception:
        present = False
    _FIREWALL_CACHE = (now, port, present)
    return present


def build_companion_config_payload(udid: str | None = None, *, ensure_token: bool = False) -> dict[str, Any]:
    """Build the JSON configuration pushed into SignForge Mobile /Documents/ or encoded in QR."""
    settings = db.get_settings()
    net = _detect_local_addresses()
    port = get_companion_port()
    token = _get_or_create_companion_token(rotate=False) if ensure_token else None
    if not token:
        enc = db.get_raw_setting("companion_token_enc")
        if isinstance(enc, str) and enc.strip():
            try:
                token = unprotect_secret(enc)
            except Exception:
                token = None

    return {
        "schema_version": 2,
        "host": net["lan_ip"],
        "tailscale_host": net["tailscale_ip"],
        "all_ips": net["all_ips"],
        "port": port,
        "token": token or "",
        "pc_name": net["pc_name"],
        "device_udid": udid,
        "anisette_url": settings.get("anisette_url") or DEFAULT_ANISETTE_SERVERS[0],
    }


def build_pairing_uri(cfg: dict[str, Any]) -> str:
    params: dict[str, str] = {
        "host": str(cfg.get("host") or ""),
        "port": str(cfg.get("port") or DEFAULT_COMPANION_PORT),
        "token": str(cfg.get("token") or ""),
        "pc": str(cfg.get("pc_name") or "SignForge-PC"),
    }
    if cfg.get("tailscale_host"):
        params["ts"] = str(cfg["tailscale_host"])
    all_ips = [str(ip) for ip in (cfg.get("all_ips") or []) if ip]
    if all_ips:
        params["ips"] = ",".join(all_ips[:6])
    if cfg.get("anisette_url"):
        params["ani"] = str(cfg["anisette_url"])
    return f"signforge://pair?{urlencode(params)}"


class CompanionPatchOptions(BaseModel):
    """Strict allowlist for remote LAN Companion patch options (blocks local filesystem inject_dylibs)."""

    model_config = {"extra": "forbid"}

    display_name: str | None = None
    bundle_id: str | None = None
    version: str | None = None
    minimum_os_version: str | None = None
    enable_file_sharing: bool | None = None
    remove_supported_devices: bool | None = None
    strip_plugins: bool | None = None
    strip_watch: bool | None = None


class CompanionSideloadUrlRequest(BaseModel):
    url: str = Field(min_length=8)
    filename: str = Field(default="repo_app.ipa")
    device_udid: str = Field(min_length=4)
    device_name: str | None = None
    signing_mode: Literal["apple_id", "certificate"] = "apple_id"
    account_id: str | None = None
    cert_id: str | None = None
    auto_refresh: bool = True
    patch_options: CompanionPatchOptions = Field(default_factory=CompanionPatchOptions)


def _check_rate_limit(client_ip: str) -> None:
    now = time.monotonic()
    history = [ts for ts in _AUTH_FAILURES.get(client_ip, []) if now - ts < _AUTH_WINDOW_SECONDS]
    if history:
        _AUTH_FAILURES[client_ip] = history
    else:
        _AUTH_FAILURES.pop(client_ip, None)
    if len(history) >= _AUTH_MAX_FAILURES:
        raise HTTPException(
            status_code=429,
            detail="Too many invalid pairing token attempts — wait 60 seconds and try again.",
        )


def _record_auth_failure(client_ip: str) -> None:
    now = time.monotonic()
    history = [ts for ts in _AUTH_FAILURES.get(client_ip, []) if now - ts < _AUTH_WINDOW_SECONDS]
    history.append(now)
    _AUTH_FAILURES[client_ip] = history


def create_companion_app() -> FastAPI:
    """Create the isolated least-privilege FastAPI app served ONLY when Companion Bridge is enabled."""
    c_app = FastAPI(title="SignForge Companion Bridge", version=APP_VERSION, docs_url=None, redoc_url=None)

    async def require_bearer(
        request: Request,
        authorization: str | None = Header(default=None),
    ) -> None:
        client_ip = request.client.host if request.client else "unknown"
        _check_rate_limit(client_ip)

        expected = _get_or_create_companion_token(rotate=False)
        if not authorization or not authorization.lower().startswith("bearer "):
            _record_auth_failure(client_ip)
            raise HTTPException(status_code=401, detail="Missing Companion Bearer token")
        provided = authorization[7:].strip()
        if not provided or not hmac.compare_digest(provided.encode("utf-8"), expected.encode("utf-8")):
            _record_auth_failure(client_ip)
            raise HTTPException(status_code=401, detail="Invalid Companion Bearer token")

    @c_app.get("/companion/ping", dependencies=[Depends(require_bearer)])
    async def companion_ping() -> dict[str, Any]:
        net = _detect_local_addresses()
        try:
            devices = await list_devices()
        except Exception:
            devices = []
        return {
            "ok": True,
            "app": "SignForge",
            "version": APP_VERSION,
            "pc_name": net["pc_name"],
            "lan_ip": net["lan_ip"],
            "tailscale_ip": net["tailscale_ip"],
            "all_ips": net["all_ips"],
            "shield_running": shield_daemon.is_running,
            "devices_count": len(devices),
        }

    @c_app.get("/companion/shield", dependencies=[Depends(require_bearer)])
    async def companion_shield() -> dict[str, Any]:
        try:
            raw_view = await shield_daemon.get_unified_shield_view()
            sanitized_apps = []
            for a in raw_view.get("apps") or []:
                cleaned = dict(a)
                for hidden_key in ("ipa_vault_path", "account_id", "cert_id", "patch_options"):
                    cleaned.pop(hidden_key, None)
                sanitized_apps.append(cleaned)
            return {
                **raw_view,
                "apps": sanitized_apps,
            }
        except Exception as exc:
            raise HTTPException(status_code=500, detail=f"Failed to load Shield view: {exc}")

    @c_app.get("/companion/devices", dependencies=[Depends(require_bearer)])
    async def companion_devices() -> dict[str, Any]:
        try:
            return {"devices": await list_devices()}
        except Exception as exc:
            raise HTTPException(status_code=500, detail=str(exc))

    @c_app.get("/companion/accounts", dependencies=[Depends(require_bearer)])
    async def companion_accounts() -> dict[str, Any]:
        raw = db.list_accounts()
        safe = [
            {
                "id": a.get("id"),
                "email": a.get("email"),
                "team_id": a.get("team_id"),
                "team_name": a.get("team_name"),
                "account_type": a.get("account_type", "free"),
                "app_ids_used": int(a.get("app_ids_used") or 0),
                "app_ids_max": int(a.get("app_ids_max") or 10),
                "has_saved_password": bool(a.get("has_saved_password")),
            }
            for a in raw
        ]
        return {"accounts": safe}

    @c_app.get("/companion/certificates", dependencies=[Depends(require_bearer)])
    async def companion_certificates() -> dict[str, Any]:
        raw = db.list_certificates()
        safe = [
            {
                "id": c.get("id"),
                "name": c.get("name"),
                "team_id": c.get("team_id"),
                "bundle_id_pattern": c.get("bundle_id_pattern"),
                "expires_at": c.get("expires_at"),
                "is_free_7day": bool(c.get("is_free_7day")),
            }
            for c in raw
        ]
        return {"certificates": safe}

    @c_app.post("/companion/shield/refresh/{app_id}", dependencies=[Depends(require_bearer)])
    async def companion_refresh_one(app_id: str) -> dict[str, Any]:
        try:
            job = await shield_daemon.refresh_single_app(app_id)
        except Exception as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        if not job:
            raise HTTPException(
                status_code=400,
                detail="App cannot be refreshed right now (already refreshing or cached IPA missing).",
            )
        return {"job": _sanitize_job(job)}

    @c_app.post("/companion/shield/refresh-all", dependencies=[Depends(require_bearer)])
    async def companion_refresh_all() -> dict[str, Any]:
        try:
            return await shield_daemon.scan_and_refresh_due(trigger_auto=True, manual=True)
        except Exception as exc:
            raise HTTPException(status_code=500, detail=str(exc))

    @c_app.post("/companion/ipa/sideload", dependencies=[Depends(require_bearer)])
    async def companion_upload_and_sideload(
        file: UploadFile = File(...),
        device_udid: str = Form(...),
        device_name: str = Form("iPhone"),
        signing_mode: str = Form("apple_id"),
        account_id: str | None = Form(None),
        cert_id: str | None = Form(None),
        auto_refresh: bool = Form(True),
        display_name: str | None = Form(None),
        bundle_id: str | None = Form(None),
    ) -> dict[str, Any]:
        ensure_app_dirs()
        if not (file.filename or "").lower().endswith(".ipa"):
            raise HTTPException(status_code=400, detail="Only .ipa files are supported")

        resolved_mode, resolved_acc, resolved_cert = _resolve_signing_target(
            signing_mode, account_id, cert_id
        )

        raw_name = Path(file.filename or "mobile_upload.ipa").name
        stem = re.sub(r"[^A-Za-z0-9._-]+", "_", Path(raw_name).stem).strip("._") or "mobile_upload"
        dest = TEMP_DIR / f"upload_companion_{uuid.uuid4().hex[:8]}_{stem[:64]}.ipa"
        total = 0
        try:
            with dest.open("wb") as fp:
                while True:
                    chunk = await file.read(1024 * 1024)
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > _MAX_COMPANION_UPLOAD_BYTES:
                        raise ValueError("Uploaded IPA exceeds 4 GB safety limit")
                    await asyncio.to_thread(fp.write, chunk)
            if not zipfile.is_zipfile(dest):
                raise ValueError("Uploaded file is not a valid IPA archive")
        except Exception as exc:
            dest.unlink(missing_ok=True)
            raise HTTPException(status_code=400, detail=str(exc))

        patch_options: dict[str, Any] = {}
        if display_name and display_name.strip():
            patch_options["display_name"] = display_name.strip()
        if bundle_id and bundle_id.strip():
            patch_options["bundle_id"] = bundle_id.strip()

        job = await pipeline.start_sideload_job(
            {
                "ipa_path": str(dest.resolve()),
                "device_udid": device_udid.strip(),
                "device_name": device_name.strip() or "iPhone",
                "signing_mode": resolved_mode,
                "account_id": resolved_acc,
                "cert_id": resolved_cert,
                "auto_refresh": bool(auto_refresh),
                "patch_options": patch_options,
            }
        )
        return {"job": _sanitize_job(job)}

    @c_app.post("/companion/ipa/sideload-url", dependencies=[Depends(require_bearer)])
    async def companion_sideload_url(body: CompanionSideloadUrlRequest) -> dict[str, Any]:
        ensure_app_dirs()
        try:
            clean_url = await asyncio.to_thread(_validate_public_https_url, body.url)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))

        resolved_mode, resolved_acc, resolved_cert = _resolve_signing_target(
            body.signing_mode, body.account_id, body.cert_id
        )

        stem = re.sub(r"[^A-Za-z0-9._-]+", "_", Path(body.filename or "repo_app.ipa").stem).strip("._") or "repo_app"
        tmp_dest = TEMP_DIR / f".companion_{stem[:40]}_{uuid.uuid4().hex[:8]}.part"
        final_dest = TEMP_DIR / f"upload_repo_{uuid.uuid4().hex[:8]}_{stem[:64]}.ipa"

        async def _check_redirect(response: httpx.Response) -> None:
            if response.is_redirect and "location" in response.headers:
                next_url = urljoin(str(response.url), response.headers["location"])
                await asyncio.to_thread(_validate_public_https_url, next_url)

        total = 0
        try:
            async with httpx.AsyncClient(
                timeout=120.0,
                follow_redirects=True,
                max_redirects=5,
                event_hooks={"response": [_check_redirect]},
            ) as client:
                async with client.stream("GET", clean_url, headers={"User-Agent": f"SignForge/{APP_VERSION}"}) as resp:
                    resp.raise_for_status()
                    await asyncio.to_thread(_validate_public_https_url, str(resp.url))
                    with tmp_dest.open("wb") as fp:
                        async for chunk in resp.aiter_bytes(chunk_size=131072):
                            total += len(chunk)
                            if total > _MAX_REPO_URL_IPA_BYTES:
                                raise ValueError("Repo IPA exceeds 512 MB safety limit")
                            fp.write(chunk)
            if not zipfile.is_zipfile(tmp_dest):
                raise ValueError("Downloaded URL is not a valid IPA archive")
            os.replace(tmp_dest, final_dest)
        except Exception as exc:
            tmp_dest.unlink(missing_ok=True)
            final_dest.unlink(missing_ok=True)
            raise HTTPException(status_code=400, detail=f"Failed to fetch repo IPA: {exc}")

        job = await pipeline.start_sideload_job(
            {
                "ipa_path": str(final_dest.resolve()),
                "device_udid": body.device_udid.strip(),
                "device_name": (body.device_name or "iPhone").strip(),
                "signing_mode": resolved_mode,
                "account_id": resolved_acc,
                "cert_id": resolved_cert,
                "auto_refresh": bool(body.auto_refresh),
                "patch_options": body.patch_options.model_dump(exclude_none=True),
            }
        )
        return {"job": _sanitize_job(job)}

    @c_app.get("/companion/jobs/{job_id}", dependencies=[Depends(require_bearer)])
    async def companion_get_job(job_id: str) -> dict[str, Any]:
        job = db.get_job(job_id)
        if not job:
            raise HTTPException(status_code=404, detail="Job not found")
        return {"job": _sanitize_job(job)}

    @c_app.get("/companion/pairing-file/{udid}", dependencies=[Depends(require_bearer)])
    async def companion_get_pairing_file(udid: str):
        try:
            exported = await export_pairing_file(udid, PAIRINGS_DIR)
            file_path = Path(exported["file_path"]).resolve()
            if not file_path.is_file():
                raise HTTPException(status_code=404, detail="Exported pairing file not found")
            return FileResponse(
                str(file_path),
                media_type="application/octet-stream",
                filename="ALTPairingFile.mobiledevicepairing",
                headers={
                    "X-SignForge-Has-RPPairing": "1" if exported.get("has_rppairing") else "0",
                    "Cache-Control": "no-store",
                },
            )
        except HTTPException:
            raise
        except Exception as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @c_app.exception_handler(404)
    async def companion_404(_request: Request, _exc: Any):
        return JSONResponse(status_code=404, content={"detail": "Companion endpoint not found"})

    return c_app


def _resolve_signing_target(
    signing_mode: str,
    account_id: str | None,
    cert_id: str | None,
) -> tuple[str, str | None, str | None]:
    mode = "certificate" if signing_mode == "certificate" else "apple_id"
    if mode == "certificate":
        if cert_id:
            return mode, None, cert_id
        certs = db.list_certificates()
        if certs:
            return mode, None, certs[0]["id"]
        raise HTTPException(status_code=400, detail="No .p12 certificate configured on SignForge PC")
    if account_id:
        return mode, account_id, None
    accounts = db.list_accounts()
    if accounts:
        return mode, accounts[0]["id"], None
    certs = db.list_certificates()
    if certs:
        return "certificate", None, certs[0]["id"]
    raise HTTPException(
        status_code=400,
        detail="No Apple ID or certificate configured on SignForge PC — add one in Accounts & Certs first.",
    )


def _sanitize_job(job: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": job.get("id"),
        "kind": job.get("kind"),
        "status": job.get("status"),
        "stage": job.get("stage"),
        "progress": int(job.get("progress") or 0),
        "logs": list(job.get("logs") or [])[-80:],
        "error": job.get("error"),
        "created_at": job.get("created_at"),
        "updated_at": job.get("updated_at"),
    }


class CompanionBridgeManager:
    """Manages the opt-in LAN / Tailscale Companion HTTP server lifecycle cleanly inside FastAPI's event loop."""

    def __init__(self) -> None:
        self._server: uvicorn.Server | None = None
        self._task: asyncio.Task[Any] | None = None
        self._port: int = DEFAULT_COMPANION_PORT
        self._last_error: str | None = None
        self._lock = asyncio.Lock()

    @property
    def is_running(self) -> bool:
        return self._task is not None and not self._task.done() and self._server is not None

    async def start_if_enabled(self) -> None:
        settings = db.get_settings()
        if bool(settings.get("companion_enabled", False)):
            try:
                await self.start(port=get_companion_port())
            except Exception as exc:
                # Never crash main SignForge startup if LAN companion port is already occupied
                self._last_error = str(exc)

    async def start(self, port: int | None = None) -> dict[str, Any]:
        async with self._lock:
            target_port = int(port or get_companion_port())
            if not (1024 <= target_port <= 65535):
                raise ValueError("Companion port must be between 1024 and 65535")

            # Ensure a cryptographic token exists before listening on LAN
            _get_or_create_companion_token(rotate=False)

            if self.is_running and self._port == target_port:
                return self.get_status()

            await self._stop_unlocked()
            self._last_error = None
            self._port = target_port

            c_app = create_companion_app()
            config = uvicorn.Config(
                c_app,
                host="0.0.0.0",
                port=target_port,
                log_level="warning",
                use_colors=False,
                access_log=False,
            )
            server = uvicorn.Server(config)
            # Prevent uvicorn from hijacking process signal handlers
            server.install_signal_handlers = lambda: None  # type: ignore[method-assign]
            self._server = server

            async def _run() -> None:
                try:
                    await server.serve()
                except SystemExit as exc:
                    self._last_error = (
                        f"Companion Bridge failed to bind port {target_port} (already in use; code {exc.code})"
                    )
                except Exception as exc:
                    self._last_error = str(exc)

            self._task = asyncio.create_task(_run())
            # Briefly wait for the socket to bind (or fail immediately on port conflict)
            for _ in range(25):
                if server.started:
                    break
                if self._task.done():
                    break
                await asyncio.sleep(0.08)

            if self._task.done() and not server.started:
                err = self._last_error or f"Failed to bind Companion Bridge on port {target_port}"
                self._server = None
                self._task = None
                raise RuntimeError(err)

            db.update_settings({"companion_enabled": True, "companion_port": target_port})
            return self.get_status()

    async def stop(self) -> dict[str, Any]:
        async with self._lock:
            await self._stop_unlocked()
            db.update_settings({"companion_enabled": False})
            return self.get_status()

    async def shutdown(self) -> None:
        """Stop listener on engine exit WITHOUT flipping persisted companion_enabled setting."""
        async with self._lock:
            await self._stop_unlocked()

    async def _stop_unlocked(self) -> None:
        if self._server is not None:
            self._server.should_exit = True
        if self._task is not None:
            try:
                await asyncio.wait_for(self._task, timeout=3.0)
            except (asyncio.TimeoutError, Exception, SystemExit):
                self._task.cancel()
        self._server = None
        self._task = None

    async def rotate_token(self) -> dict[str, Any]:
        async with self._lock:
            _get_or_create_companion_token(rotate=True)
            return await self.get_status_async()

    async def get_status_async(self) -> dict[str, Any]:
        port = self._port if self.is_running else get_companion_port()
        fw_present = await asyncio.to_thread(_check_windows_firewall_rule, port)
        return self._build_status(port=port, firewall_rule_present=fw_present)

    def get_status(self) -> dict[str, Any]:
        port = self._port if self.is_running else get_companion_port()
        return self._build_status(port=port, firewall_rule_present=_check_windows_firewall_rule(port))

    def _build_status(self, *, port: int, firewall_rule_present: bool | None) -> dict[str, Any]:
        settings = db.get_settings()
        enabled = bool(settings.get("companion_enabled", False))
        net = _detect_local_addresses()
        cfg = build_companion_config_payload(ensure_token=enabled)
        cfg["port"] = port
        uri = build_pairing_uri(cfg) if cfg.get("token") else ""
        fw_cmd = (
            f'New-NetFirewallRule -DisplayName "SignForge Companion Bridge" '
            f'-Direction Inbound -Protocol TCP -LocalPort {port} -Action Allow'
        )
        return {
            "enabled": enabled,
            "running": self.is_running,
            "port": port,
            "pc_name": net["pc_name"],
            "lan_ip": net["lan_ip"],
            "tailscale_ip": net["tailscale_ip"],
            "all_ips": net["all_ips"],
            "token": cfg.get("token") or "",
            "pairing_uri": uri,
            "firewall_rule_present": firewall_rule_present,
            "firewall_command": fw_cmd,
            "last_error": self._last_error,
        }


companion_bridge = CompanionBridgeManager()
