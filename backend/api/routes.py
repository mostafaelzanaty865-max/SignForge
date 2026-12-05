from __future__ import annotations

import asyncio
import ipaddress
import os
import re
import signal
import socket
import time
import uuid
from pathlib import Path
from typing import Any, Literal
from urllib.parse import urljoin, urlparse

import httpx
from fastapi import APIRouter, File, Form, HTTPException, Query, UploadFile, WebSocket, WebSocketDisconnect
from pydantic import BaseModel, Field, field_validator

from core.anisette import (
    get_private_identity_status,
    probe_anisette_servers,
    provision_private_v3_identity,
)
from core.apple_gsa import (
    AppleAuthError,
    AppleSession,
    AppleSessionExpiredError,
    AppleTwoFactorInvalidCodeError,
    AppleTwoFactorRequired,
    dump_session_json,
)
from core.auto_refresh import shield_daemon
from core.backup_vault import decrypt_backup_payload, encrypt_backup_payload
from core.cert_manager import parse_mobileprovision, parse_p12, verify_p12_matches_profile
from core.companion import companion_bridge
from core.config import (
    APP_VERSION,
    CACHE_DIR,
    CERTS_DIR,
    IPA_VAULT_DIR,
    PROFILES_DIR,
    TEMP_DIR,
    ensure_app_dirs,
    find_signer_binary,
)
from core.db import db
from core.device_manager import (
    enable_wifi_sync,
    export_pairing_file,
    get_installed_apps_and_profiles,
    list_devices,
    pair_device,
    uninstall_app,
)
from core.doctor import run_diagnostics
from core.ipa_studio import inspect_ipa
from core.jit_enabler import enable_jit_for_app, list_jit_apps, mount_ddi_for_device
from core.live_container import download_ecosystem_ipa, generate_device_pairing, get_zeropc_status
from core.pipeline import ensure_fresh_apple_session, event_bus, pick_preferred_team, pipeline
from core.repo_directory import (
    CURATED_OPEN_SOURCE_REPOS,
    compute_app_updates,
    fetch_repo_catalog,
    parse_saved_repo_urls,
    validate_public_https_url,
)
from core.update_checker import check_signforge_update
from core.vault import protect_secret, unprotect_secret

router = APIRouter()

# In-memory transient 2FA challenge sessions keyed by challenge_id (10-minute TTL, bounded max size)
_PENDING_2FA: dict[str, dict[str, Any]] = {}
_PENDING_2FA_TTL_SECONDS = 600.0
_PENDING_2FA_MAX = 32
_MAX_IPA_UPLOAD_BYTES = 4 * 1024 * 1024 * 1024  # 4 GB
_MAX_CERT_UPLOAD_BYTES = 10 * 1024 * 1024  # 10 MB


def _prune_pending_2fa() -> None:
    now = time.monotonic()
    expired = [k for k, v in _PENDING_2FA.items() if now - float(v.get("created_at", 0.0)) > _PENDING_2FA_TTL_SECONDS]
    for k in expired:
        _PENDING_2FA.pop(k, None)
    if len(_PENDING_2FA) >= _PENDING_2FA_MAX:
        oldest = sorted(_PENDING_2FA.items(), key=lambda kv: float(kv[1].get("created_at", 0.0)))
        for k, _ in oldest[: len(_PENDING_2FA) - _PENDING_2FA_MAX + 1]:
            _PENDING_2FA.pop(k, None)


def _validate_anisette_url(raw: str) -> str:
    clean = (raw or "").strip().rstrip("/")
    parsed = urlparse(clean)
    if parsed.scheme != "https" or not parsed.hostname:
        raise ValueError("Anisette server URLs must use https:// with a valid hostname")
    host = parsed.hostname.lower().strip(".")
    if host in ("localhost", "127.0.0.1", "::1") or host.endswith(".local") or host.endswith(".internal"):
        raise ValueError("Localhost is not allowed as an Anisette server URL")
    try:
        ip = ipaddress.ip_address(host)
        if not ip.is_global:
            raise ValueError("Private, CGNAT, or link-local IP addresses are not allowed for Anisette servers")
        return clean
    except ValueError as exc:
        if "not allowed" in str(exc):
            raise
    try:
        infos = socket.getaddrinfo(host, parsed.port or 443, type=socket.SOCK_STREAM)
    except OSError:
        infos = []
    for info in infos:
        try:
            if not ipaddress.ip_address(info[4][0]).is_global:
                raise ValueError("Anisette server resolved to a private or non-global IP address (not allowed)")
        except ValueError as exc:
            if "not allowed" in str(exc):
                raise
    return clean


def _is_local_ws_host(host_header: str | None) -> bool:
    if not host_header:
        return True
    host_only = host_header.strip().lower()
    if host_only.startswith("["):
        host_only = host_only.split("]", 1)[0] + "]"
    elif ":" in host_only:
        host_only = host_only.rsplit(":", 1)[0]
    return host_only in {"127.0.0.1", "localhost", "[::1]", "testserver"}


def _is_local_ws_origin(origin: str | None) -> bool:
    if not origin:
        return True
    if origin in ("http://tauri.localhost", "https://tauri.localhost", "tauri://localhost"):
        return True
    try:
        parsed = urlparse(origin)
        return parsed.scheme in ("http", "https") and parsed.hostname in ("127.0.0.1", "localhost")
    except Exception:
        return False


def _prune_old_temp_uploads(max_age_seconds: float = 86400.0) -> None:
    now = time.time()
    try:
        for p in TEMP_DIR.glob("upload_*.ipa"):
            if p.is_file() and (now - p.stat().st_mtime) > max_age_seconds:
                p.unlink(missing_ok=True)
    except OSError:
        pass


def _reject_unc_path(raw: str) -> str:
    clean = (raw or "").strip()
    if clean.startswith("\\\\") or clean.startswith("//"):
        raise ValueError("Network/UNC paths are not permitted")
    return clean


class InspectPathRequest(BaseModel):
    ipa_path: str = Field(min_length=1)

    @field_validator("ipa_path")
    @classmethod
    def _val_ipa_path(cls, v: str) -> str:
        return _reject_unc_path(v)


class SideloadRequest(BaseModel):
    ipa_path: str = Field(min_length=1)
    device_udid: str = Field(min_length=1)
    device_name: str | None = None
    signing_mode: Literal["apple_id", "certificate"] = "apple_id"
    account_id: str | None = None
    cert_id: str | None = None
    auto_refresh: bool = True
    patch_options: dict[str, Any] = Field(default_factory=dict)

    @field_validator("ipa_path")
    @classmethod
    def _val_ipa_path(cls, v: str) -> str:
        return _reject_unc_path(v)


class AccountLoginRequest(BaseModel):
    email: str = Field(min_length=3)
    password: str = Field(min_length=1)
    save_password_for_auto_refresh: bool = True

    @field_validator("email")
    @classmethod
    def _val_email(cls, v: str) -> str:
        clean = v.strip()
        if not clean or "@" not in clean:
            raise ValueError("A valid Apple ID email address is required")
        return clean


class Account2FARequest(BaseModel):
    challenge_id: str = Field(min_length=1)
    code: str = Field(min_length=1)
    mode: Literal["trusted_device", "sms"] | None = None
    phone_id: int | None = None


class Account2FAResendRequest(BaseModel):
    challenge_id: str = Field(min_length=1)
    phone_id: int | None = None


class UninstallRequest(BaseModel):
    bundle_id: str = Field(min_length=1)


class WifiSyncRequest(BaseModel):
    enabled: bool = True


class ShieldAppPatchRequest(BaseModel):
    auto_refresh: bool | None = None
    refresh_threshold_hours: int | None = Field(default=None, ge=1, le=168)


class DownloadEcosystemRequest(BaseModel):
    url: str = Field(min_length=1)
    filename: str = Field(min_length=1)


class CompanionEnableRequest(BaseModel):
    port: int | None = Field(default=None, ge=1024, le=65535)


class SettingsPatchRequest(BaseModel):
    auto_refresh_enabled: bool | None = None
    refresh_threshold_hours: int | None = Field(default=None, ge=1, le=168)
    check_interval_seconds: int | None = Field(default=None, ge=20, le=86400)
    notify_on_refresh: bool | None = None
    notify_low_expiry_hours: int | None = Field(default=None, ge=1, le=168)
    wifi_silent_refresh: bool | None = None
    anisette_url: str | None = None
    anisette_servers: list[str] | None = None
    language: str | None = None

    @field_validator("anisette_url")
    @classmethod
    def _val_url(cls, v: str | None) -> str | None:
        return _validate_anisette_url(v) if v is not None else None

    @field_validator("anisette_servers")
    @classmethod
    def _val_servers(cls, v: list[str] | None) -> list[str] | None:
        if v is None:
            return None
        return [_validate_anisette_url(u) for u in v[:10]]

    @field_validator("language")
    @classmethod
    def _val_lang(cls, v: str | None) -> str | None:
        if v is not None and v not in ("ar", "en"):
            raise ValueError("language must be 'ar' or 'en'")
        return v


# --- Health ---
@router.get("/api/health")
async def health() -> dict[str, Any]:
    kind, path = find_signer_binary()
    return {
        "status": "ok",
        "app": "SignForge",
        "version": APP_VERSION,
        "signer": kind,
        "signer_ready": bool(path),
        "shield_daemon_running": shield_daemon.is_running,
        "companion_running": companion_bridge.is_running,
    }


@router.post("/api/system/shutdown")
async def api_system_shutdown() -> dict[str, Any]:
    """Gracefully shut down the SignForge engine (used by Tauri desktop shell before process exit)."""
    async def _trigger_exit() -> None:
        await asyncio.sleep(0.15)
        try:
            await companion_bridge.shutdown()
            await shield_daemon.stop()
        except Exception:
            pass
        try:
            os.kill(os.getpid(), signal.SIGTERM)
        except Exception:
            os._exit(0)

    asyncio.create_task(_trigger_exit())
    return {"ok": True}


# --- Devices ---
@router.get("/api/devices")
async def api_list_devices() -> dict[str, Any]:
    try:
        devices = await list_devices()
        return {"devices": devices}
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to discover connected devices: {exc}")


@router.post("/api/devices/{udid}/pair")
async def api_device_pair(udid: str) -> dict[str, Any]:
    try:
        return await pair_device(udid)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.get("/api/devices/{udid}/apps")
async def api_device_apps(udid: str) -> dict[str, Any]:
    try:
        return await get_installed_apps_and_profiles(udid)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/devices/{udid}/uninstall")
async def api_device_uninstall(udid: str, body: UninstallRequest) -> dict[str, Any]:
    try:
        await uninstall_app(udid, body.bundle_id)
        return {"ok": True, "bundle_id": body.bundle_id}
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/devices/{udid}/wifi-sync")
async def api_device_wifi_sync(udid: str, body: WifiSyncRequest) -> dict[str, Any]:
    try:
        state = await enable_wifi_sync(udid, body.enabled)
        return {"ok": True, "wifi_sync_enabled": state}
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/devices/{udid}/pairing-file")
async def api_export_pairing(udid: str) -> dict[str, Any]:
    try:
        return await export_pairing_file(udid)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


# --- IPA Inspector ---
@router.post("/api/ipa/inspect-path")
async def api_inspect_ipa_path(body: InspectPathRequest) -> dict[str, Any]:
    try:
        return await asyncio.to_thread(inspect_ipa, body.ipa_path)
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/ipa/inspect-upload")
async def api_inspect_ipa_upload(file: UploadFile = File(...)) -> dict[str, Any]:
    ensure_app_dirs()
    _prune_old_temp_uploads()
    if not (file.filename or "").lower().endswith(".ipa"):
        raise HTTPException(status_code=400, detail="Only .ipa files are supported")
    raw_stem = Path(file.filename or "app.ipa").stem
    clean_stem = re.sub(r"[^A-Za-z0-9._-]+", "_", raw_stem).strip("._") or "app"
    safe_name = f"upload_{uuid.uuid4().hex[:8]}_{clean_stem[:64]}.ipa"
    dest = TEMP_DIR / safe_name
    total = 0
    try:
        with dest.open("wb") as fp:
            while True:
                chunk = await file.read(1024 * 1024)
                if not chunk:
                    break
                total += len(chunk)
                if total > _MAX_IPA_UPLOAD_BYTES:
                    raise ValueError("IPA file exceeds 4 GB upload limit")
                await asyncio.to_thread(fp.write, chunk)
        return await asyncio.to_thread(inspect_ipa, dest)
    except Exception as exc:
        if dest.exists():
            dest.unlink(missing_ok=True)
        raise HTTPException(status_code=400, detail=str(exc))


# --- Jobs & Sideloading Pipeline ---
@router.post("/api/jobs/sideload")
async def api_start_sideload(body: SideloadRequest) -> dict[str, Any]:
    if not Path(body.ipa_path).is_file():
        raise HTTPException(status_code=404, detail=f"IPA file not found: {body.ipa_path}")
    try:
        job = await pipeline.start_sideload_job(body.model_dump())
        return {"job": job}
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.get("/api/jobs")
async def api_list_jobs(limit: int = Query(default=25, ge=1, le=200)) -> dict[str, Any]:
    return {"jobs": db.list_jobs(limit=limit)}


@router.get("/api/jobs/{job_id}")
async def api_get_job(job_id: str) -> dict[str, Any]:
    job = db.get_job(job_id)
    if not job:
        raise HTTPException(status_code=404, detail="Job not found")
    return {"job": job}


# --- Apple ID Accounts ---
@router.get("/api/accounts")
async def api_list_accounts() -> dict[str, Any]:
    return {"accounts": db.list_accounts()}


@router.post("/api/accounts/login")
async def api_account_login(body: AccountLoginRequest) -> dict[str, Any]:
    _prune_pending_2fa()
    settings = db.get_settings()
    servers = settings.get("anisette_servers") or []
    preferred = settings.get("anisette_url")
    if preferred and preferred not in servers:
        servers = [preferred] + list(servers)

    apple = AppleSession(email=body.email.strip(), anisette_servers=servers)
    try:
        session = await apple.login(body.password)
    except AppleTwoFactorRequired as tfa:
        try:
            enc_pw = protect_secret(body.password)
        except Exception as exc:
            raise HTTPException(status_code=500, detail=f"Failed to protect credentials in Windows vault: {exc}")
        challenge_id = str(uuid.uuid4())
        _PENDING_2FA[challenge_id] = {
            "pending": tfa.pending_session,
            "encrypted_password": enc_pw,
            "save_password": body.save_password_for_auto_refresh,
            "servers": servers,
            "created_at": time.monotonic(),
            "lock": asyncio.Lock(),
        }
        return {
            "status": "2fa_required",
            "challenge_id": challenge_id,
            "auth_mode": tfa.pending_session.get("auth_mode", "trusted_device"),
            "trusted_phones": tfa.pending_session.get("trusted_phones", []),
            "phone_id": tfa.pending_session.get("phone_id"),
            "message": str(tfa),
        }
    except (AppleAuthError, Exception) as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    try:
        enc_pw = protect_secret(body.password) if body.save_password_for_auto_refresh else None
        return await _finalize_apple_account(
            apple=apple,
            session=session,
            encrypted_password=enc_pw,
            clear_secret=(not body.save_password_for_auto_refresh),
        )
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to save Apple ID session: {exc}")


@router.post("/api/accounts/2fa/resend")
async def api_account_2fa_resend(body: Account2FAResendRequest) -> dict[str, Any]:
    _prune_pending_2fa()
    entry = _PENDING_2FA.get(body.challenge_id)
    if not entry:
        raise HTTPException(status_code=404, detail="2FA challenge expired or not found")

    lock: asyncio.Lock = entry.setdefault("lock", asyncio.Lock())
    async with lock:
        if body.challenge_id not in _PENDING_2FA:
            raise HTTPException(status_code=404, detail="2FA challenge expired or not found")
        pending = entry["pending"]
        apple = AppleSession(email=pending["email"], anisette_servers=entry["servers"])
        try:
            if pending.get("auth_mode") == "sms" or body.phone_id is not None:
                phone_id = int(body.phone_id or pending.get("phone_id") or 1)
                resolved_pid, resolved_phones = await apple.request_sms_2fa(
                    str(pending["adsid"]), str(pending["idms_token"]), phone_id=phone_id
                )
                pending["phone_id"] = resolved_pid
                if resolved_phones:
                    pending["trusted_phones"] = resolved_phones
            else:
                await apple.request_2fa_push(str(pending["adsid"]), str(pending["idms_token"]))
            entry["created_at"] = time.monotonic()
            return {"ok": True}
        except Exception as exc:
            raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/accounts/2fa/sms-send")
async def api_account_2fa_sms_send(body: Account2FAResendRequest) -> dict[str, Any]:
    _prune_pending_2fa()
    entry = _PENDING_2FA.get(body.challenge_id)
    if not entry:
        raise HTTPException(status_code=404, detail="2FA challenge expired or not found")

    lock: asyncio.Lock = entry.setdefault("lock", asyncio.Lock())
    async with lock:
        if body.challenge_id not in _PENDING_2FA:
            raise HTTPException(status_code=404, detail="2FA challenge expired or not found")
        pending = entry["pending"]
        apple = AppleSession(email=pending["email"], anisette_servers=entry["servers"])
        try:
            phones = pending.get("trusted_phones") or await apple.get_trusted_phone_numbers(
                str(pending["adsid"]), str(pending["idms_token"])
            )
            phone_id = int(body.phone_id or (phones[0]["id"] if phones else 1))
            resolved_pid, resolved_phones = await apple.request_sms_2fa(
                str(pending["adsid"]), str(pending["idms_token"]), phone_id=phone_id
            )
            if resolved_phones:
                phones = resolved_phones
            pending["auth_mode"] = "sms"
            pending["trusted_phones"] = phones
            pending["phone_id"] = resolved_pid
            entry["created_at"] = time.monotonic()
            return {"ok": True, "auth_mode": "sms", "phone_id": resolved_pid, "trusted_phones": phones}
        except Exception as exc:
            raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/accounts/2fa")
async def api_account_2fa(body: Account2FARequest) -> dict[str, Any]:
    _prune_pending_2fa()
    entry = _PENDING_2FA.get(body.challenge_id)
    if not entry:
        raise HTTPException(status_code=404, detail="2FA challenge expired or not found")

    lock: asyncio.Lock = entry.setdefault("lock", asyncio.Lock())
    if lock.locked():
        raise HTTPException(status_code=409, detail="Verification already in progress")

    async with lock:
        if body.challenge_id not in _PENDING_2FA:
            raise HTTPException(status_code=404, detail="2FA challenge expired or not found")
        pending = entry["pending"]
        try:
            password = unprotect_secret(entry["encrypted_password"])
        except Exception as exc:
            _PENDING_2FA.pop(body.challenge_id, None)
            raise HTTPException(status_code=400, detail=f"Could not unlock temporary 2FA session: {exc}")
        apple = AppleSession(email=pending["email"], anisette_servers=entry["servers"])
        mode = body.mode or pending.get("auth_mode") or "trusted_device"
        try:
            if mode == "sms":
                phone_id = int(body.phone_id or pending.get("phone_id") or 1)
                session = await apple.submit_sms_2fa_code(pending, body.code, phone_id, password)
            else:
                session = await apple.submit_2fa_code(pending, body.code, password)
            _PENDING_2FA.pop(body.challenge_id, None)
        except AppleTwoFactorInvalidCodeError as exc:
            # Wrong 6-digit code (-21669): keep challenge open so the user can fix the typo
            raise HTTPException(status_code=400, detail=str(exc))
        except (httpx.HTTPError, asyncio.TimeoutError, OSError) as exc:
            # Transient network error: keep challenge open so the user can retry
            raise HTTPException(status_code=400, detail=f"Network error during 2FA verification: {exc}")
        except Exception as exc:
            _PENDING_2FA.pop(body.challenge_id, None)
            raise HTTPException(status_code=400, detail=str(exc))

    try:
        return await _finalize_apple_account(
            apple=apple,
            session=session,
            encrypted_password=entry["encrypted_password"] if entry["save_password"] else None,
            clear_secret=(not entry["save_password"]),
        )
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to save Apple ID session: {exc}")


@router.post("/api/accounts/{account_id}/sync")
async def api_sync_account(account_id: str) -> dict[str, Any]:
    acc = db.get_account(account_id)
    if not acc:
        raise HTTPException(status_code=404, detail="Account not found")
    settings = db.get_settings()
    try:
        apple = await ensure_fresh_apple_session(acc, settings, force_reauth=False)
        try:
            teams = await apple.list_teams()
        except AppleSessionExpiredError:
            apple = await ensure_fresh_apple_session(acc, settings, force_reauth=True)
            teams = await apple.list_teams()
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    session_data = {
        "email": apple.email,
        "adsid": apple.adsid,
        "token": apple.token,
        "expiry": apple.expiry,
    }
    try:
        return await _finalize_apple_account(
            apple=apple,
            session=session_data,
            encrypted_password=acc.get("encrypted_secret_blob"),
            prefetched_teams=teams,
        )
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to save synced account metadata: {exc}")


async def _finalize_apple_account(
    *,
    apple: AppleSession,
    session: dict[str, Any],
    encrypted_password: str | None,
    prefetched_teams: list[dict[str, Any]] | None = None,
    clear_secret: bool = False,
) -> dict[str, Any]:
    existing_acc = db.get_account_by_email(apple.email)
    team_id = existing_acc.get("team_id") if existing_acc else None
    team_name = existing_acc.get("team_name") if existing_acc else None
    account_type = (existing_acc.get("account_type") or "free") if existing_acc else "free"
    app_ids_used = int(existing_acc.get("app_ids_used") or 0) if existing_acc else 0
    app_ids_max = int(existing_acc.get("app_ids_max") or 10) if existing_acc else 10
    portal_warning: str | None = None
    try:
        teams = prefetched_teams if prefetched_teams is not None else await apple.list_teams()
        if teams:
            chosen, account_type, app_ids_max = pick_preferred_team(teams)
            team_id = chosen.get("teamId")
            team_name = chosen.get("name")
            if team_id:
                app_id_info = await apple.list_app_ids(team_id)
                app_ids_used = app_id_info["used"]
                if account_type != "developer":
                    app_ids_max = app_id_info.get("max_quantity", 10)
    except Exception as exc:
        portal_warning = str(exc)

    account = db.upsert_account(
        email=apple.email,
        team_id=team_id,
        team_name=team_name,
        account_type=account_type,
        encrypted_secret_blob=encrypted_password,
        session_json=dump_session_json(session),
        app_ids_used=app_ids_used,
        app_ids_max=app_ids_max,
        clear_secret=clear_secret,
    )
    out: dict[str, Any] = {"status": "authenticated", "account": account}
    if portal_warning:
        out["warning"] = portal_warning
    return out


@router.delete("/api/accounts/{account_id}")
async def api_delete_account(account_id: str) -> dict[str, Any]:
    # Atomically deletes account and pauses auto-refresh on tracked apps in one SQLite transaction
    deleted = db.delete_account(account_id)
    if not deleted:
        raise HTTPException(status_code=404, detail="Account not found")
    return {"ok": True}


# --- 1-Year / Custom Certificates (.p12 + .mobileprovision) ---
@router.get("/api/certificates")
async def api_list_certificates() -> dict[str, Any]:
    return {"certificates": db.list_certificates()}


@router.post("/api/certificates/import")
async def api_import_certificate(
    name: str = Form(...),
    p12_password: str = Form(""),
    p12_file: UploadFile = File(...),
    profile_file: UploadFile = File(...),
) -> dict[str, Any]:
    ensure_app_dirs()
    p12_bytes = await p12_file.read(_MAX_CERT_UPLOAD_BYTES + 1)
    profile_bytes = await profile_file.read(_MAX_CERT_UPLOAD_BYTES + 1)
    if len(p12_bytes) > _MAX_CERT_UPLOAD_BYTES or len(profile_bytes) > _MAX_CERT_UPLOAD_BYTES:
        raise HTTPException(status_code=400, detail="Certificate or profile exceeds 10 MB size limit")

    try:
        p12_meta = parse_p12(p12_bytes, p12_password)
        prof_meta = parse_mobileprovision(profile_bytes)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Invalid certificate or provisioning profile: {exc}")

    if not verify_p12_matches_profile(p12_meta, prof_meta):
        raise HTTPException(
            status_code=400,
            detail="The selected .p12 certificate does not match any DeveloperCertificate inside the .mobileprovision profile.",
        )

    uid = uuid.uuid4().hex[:10]
    p12_dest = CERTS_DIR / f"cert_{uid}.p12"
    prof_dest = PROFILES_DIR / f"prof_{uid}.mobileprovision"
    try:
        p12_dest.write_bytes(p12_bytes)
        prof_dest.write_bytes(profile_bytes)
        cert_record = db.insert_certificate(
            {
                "name": name.strip() or prof_meta["name"],
                "team_id": prof_meta.get("team_id") or p12_meta.get("team_id"),
                "common_name": p12_meta.get("common_name"),
                "p12_path": str(p12_dest.resolve()),
                "encrypted_p12_password": protect_secret(p12_password),
                "profile_path": str(prof_dest.resolve()),
                "bundle_id_pattern": prof_meta.get("bundle_id_pattern"),
                "expires_at": prof_meta.get("expiration_date") or p12_meta.get("not_after"),
                "is_free_7day": prof_meta.get("is_free_7day", False),
                "udids": prof_meta.get("provisioned_devices", []),
                "entitlements": prof_meta.get("entitlements", {}),
            }
        )
    except Exception as exc:
        p12_dest.unlink(missing_ok=True)
        prof_dest.unlink(missing_ok=True)
        raise HTTPException(status_code=400, detail=f"Failed to store certificate: {exc}")
    return {"certificate": cert_record, "p12": p12_meta, "profile": prof_meta}


@router.delete("/api/certificates/{cert_id}")
async def api_delete_certificate(cert_id: str) -> dict[str, Any]:
    cert = db.get_certificate(cert_id)
    if not cert:
        raise HTTPException(status_code=404, detail="Certificate not found")
    for p_str, allowed_dir in (
        (cert.get("p12_path"), CERTS_DIR.resolve()),
        (cert.get("profile_path"), PROFILES_DIR.resolve()),
    ):
        if p_str:
            try:
                target = Path(p_str).resolve()
                if target.is_relative_to(allowed_dir):
                    target.unlink(missing_ok=True)
            except OSError:
                pass
    db.delete_certificate(cert_id)
    return {"ok": True}


# --- 7-Day Renewal Shield ---
@router.get("/api/shield/apps")
async def api_shield_apps() -> dict[str, Any]:
    try:
        return await shield_daemon.get_unified_shield_view()
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to load 7-Day Shield status: {exc}")


@router.post("/api/shield/refresh-all")
async def api_shield_refresh_all() -> dict[str, Any]:
    try:
        return await shield_daemon.scan_and_refresh_due(trigger_auto=True, manual=True)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Shield scan failed: {exc}")


@router.post("/api/shield/refresh/{app_id}")
async def api_shield_refresh_one(app_id: str) -> dict[str, Any]:
    try:
        job = await shield_daemon.refresh_single_app(app_id)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    if not job:
        raise HTTPException(status_code=400, detail="App cannot be refreshed (already refreshing, not tracked by SignForge, or cached IPA missing)")
    return {"job": job}


@router.patch("/api/shield/apps/{app_id}")
async def api_shield_patch_app(app_id: str, body: ShieldAppPatchRequest) -> dict[str, Any]:
    updated = db.update_tracked_app_fields(app_id, body.model_dump(exclude_none=True))
    if not updated:
        raise HTTPException(status_code=404, detail="Tracked app not found")
    return {"app": updated}


@router.delete("/api/shield/apps/{app_id}")
async def api_shield_delete_app(app_id: str) -> dict[str, Any]:
    app = db.get_tracked_app(app_id)
    if not app:
        raise HTTPException(status_code=404, detail="Tracked app not found")
    ok = db.delete_tracked_app(app_id)
    if not ok:
        raise HTTPException(status_code=404, detail="Tracked app not found")

    # Remove cached IPA from vault if no other tracked app references it
    vault_path_str = app.get("ipa_vault_path")
    if vault_path_str:
        remaining = db.list_tracked_apps()
        still_used = any(r.get("ipa_vault_path") == vault_path_str for r in remaining)
        if not still_used:
            try:
                vp = Path(vault_path_str).resolve()
                if vp.parent == IPA_VAULT_DIR.resolve() and vp.is_file():
                    vp.unlink(missing_ok=True)
            except OSError:
                pass

    return {"ok": True}


@router.get("/api/shield/settings")
async def api_get_settings() -> dict[str, Any]:
    return {"settings": db.get_settings()}


@router.patch("/api/shield/settings")
async def api_patch_settings(body: SettingsPatchRequest) -> dict[str, Any]:
    return {"settings": db.update_settings(body.model_dump(exclude_none=True))}


# --- Zero-PC Mode (SideStore + LiveContainer + Pairing Files) ---
@router.get("/api/zeropc/status")
async def api_zeropc_status() -> dict[str, Any]:
    try:
        return await get_zeropc_status()
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to load Zero-PC status: {exc}")


@router.post("/api/zeropc/export-pairing/{udid}")
async def api_zeropc_export_pairing(udid: str) -> dict[str, Any]:
    try:
        return await generate_device_pairing(udid)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/zeropc/download-ipa")
async def api_zeropc_download_ipa(body: DownloadEcosystemRequest) -> dict[str, Any]:
    try:
        res = await download_ecosystem_ipa(body.url, body.filename)
        meta = await asyncio.to_thread(inspect_ipa, res["file_path"])
        return {"download": res, "ipa": meta}
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


# --- SignForge Mobile Companion Bridge (Opt-In LAN / Tailscale) ---
@router.get("/api/companion/status")
async def api_companion_status() -> dict[str, Any]:
    return {"companion": await companion_bridge.get_status_async()}


@router.post("/api/companion/enable")
async def api_companion_enable(body: CompanionEnableRequest | None = None) -> dict[str, Any]:
    try:
        port = body.port if body else None
        status = await companion_bridge.start(port=port)
        return {"companion": status}
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/companion/disable")
async def api_companion_disable() -> dict[str, Any]:
    try:
        status = await companion_bridge.stop()
        return {"companion": status}
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/companion/rotate-token")
async def api_companion_rotate_token() -> dict[str, Any]:
    try:
        status = await companion_bridge.rotate_token()
        return {"companion": status}
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


# --- System Doctor & Anisette ---
@router.get("/api/doctor/run")
async def api_doctor_run() -> dict[str, Any]:
    try:
        return await run_diagnostics()
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Diagnostics failed: {exc}")


# --- v1.5.0: Tweak Upload (.dylib / .deb) ---
_MAX_TWEAK_UPLOAD_BYTES = 128 * 1024 * 1024  # 128 MB


@router.post("/api/ipa/upload-tweak")
async def api_upload_tweak(file: UploadFile = File(...)) -> dict[str, Any]:
    ensure_app_dirs()
    orig_name = Path(file.filename or "tweak.dylib").name
    low = orig_name.lower()
    if not (low.endswith(".dylib") or low.endswith(".deb")):
        raise HTTPException(status_code=400, detail="Only .dylib and .deb tweak payloads are supported for upload")
    safe_name = re.sub(r"[^A-Za-z0-9._+-]", "_", orig_name)
    tweaks_dir = TEMP_DIR / "tweaks"
    tweaks_dir.mkdir(parents=True, exist_ok=True)
    dst = tweaks_dir / f"{uuid.uuid4().hex[:8]}_{safe_name}"
    total = 0
    try:
        with dst.open("wb") as out:
            while True:
                chunk = await file.read(1024 * 512)
                if not chunk:
                    break
                total += len(chunk)
                if total > _MAX_TWEAK_UPLOAD_BYTES:
                    raise HTTPException(status_code=413, detail="Tweak file exceeds 128 MB limit")
                out.write(chunk)
    except HTTPException:
        dst.unlink(missing_ok=True)
        raise
    except Exception as exc:
        dst.unlink(missing_ok=True)
        raise HTTPException(status_code=500, detail=f"Failed saving tweak file: {exc}")
    return {
        "ok": True,
        "file_path": str(dst),
        "file_name": orig_name,
        "file_size_bytes": total,
    }


# --- v1.5.0: 1-Tap JIT Enabler (PC USB / Wi-Fi / RSD) ---
class JitEnableRequest(BaseModel):
    device_udid: str = Field(..., min_length=6, max_length=128)
    bundle_id: str = Field(..., min_length=3, max_length=255)


@router.get("/api/jit/apps/{udid}")
async def api_jit_list_apps(udid: str) -> dict[str, Any]:
    try:
        return await list_jit_apps(udid)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/jit/enable")
async def api_jit_enable(body: JitEnableRequest) -> dict[str, Any]:
    try:
        return await enable_jit_for_app(body.device_udid, body.bundle_id)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/jit/mount-ddi/{udid}")
async def api_jit_mount_ddi(udid: str) -> dict[str, Any]:
    try:
        res = await mount_ddi_for_device(udid)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    if not res.get("ok"):
        raise HTTPException(status_code=400, detail=str(res.get("detail") or "Failed to mount Developer Disk Image"))
    return res


# --- v1.5.0: Curated Open-Source Repo Directory & Smart Update Tracker ---
class RepoSubscribeRequest(BaseModel):
    url: str = Field(..., min_length=8, max_length=1024)
    name: str | None = Field(default=None, max_length=128)


class RepoDownloadRequest(BaseModel):
    download_url: str = Field(..., min_length=8, max_length=2048)
    app_name: str = Field(default="app", max_length=128)


@router.get("/api/repos/directory")
async def api_repos_directory() -> dict[str, Any]:
    settings = db.get_settings()
    subscribed = parse_saved_repo_urls(settings.get("repo_sources_json"))
    return {
        "curated": CURATED_OPEN_SOURCE_REPOS,
        "subscribed": subscribed,
    }


@router.post("/api/repos/subscribe")
async def api_repos_subscribe(body: RepoSubscribeRequest) -> dict[str, Any]:
    try:
        safe_url = validate_public_https_url(body.url)
        catalog = await asyncio.to_thread(fetch_repo_catalog, safe_url)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    settings = db.get_settings()
    subscribed = parse_saved_repo_urls(settings.get("repo_sources_json"))
    if not any(r["url"].rstrip("/").lower() == safe_url.rstrip("/").lower() for r in subscribed):
        subscribed.append(
            {
                "id": uuid.uuid4().hex[:10],
                "name": (body.name or catalog.get("name") or "Custom Repo").strip(),
                "url": safe_url,
            }
        )
        db.update_settings({"repo_sources_json": subscribed})
    return {"ok": True, "catalog": catalog, "subscribed": subscribed}


@router.delete("/api/repos/subscribe")
async def api_repos_unsubscribe(url: str = Query(..., min_length=8)) -> dict[str, Any]:
    settings = db.get_settings()
    subscribed = parse_saved_repo_urls(settings.get("repo_sources_json"))
    target = url.strip().rstrip("/").lower()
    updated = [r for r in subscribed if r["url"].rstrip("/").lower() != target]
    db.update_settings({"repo_sources_json": updated})
    return {"ok": True, "subscribed": updated}


@router.get("/api/repos/catalog")
async def api_repos_catalog() -> dict[str, Any]:
    settings = db.get_settings()
    subscribed = parse_saved_repo_urls(settings.get("repo_sources_json"))

    async def _load_one(entry: dict[str, str]) -> dict[str, Any]:
        try:
            cat = await asyncio.to_thread(fetch_repo_catalog, entry["url"])
            cat["error"] = None
            return cat
        except Exception as exc:
            return {
                "name": entry.get("name") or entry["url"],
                "url": entry["url"],
                "app_count": 0,
                "apps": [],
                "error": str(exc),
            }

    catalogs = await asyncio.gather(*(_load_one(r) for r in subscribed))
    tracked = db.list_tracked_apps()
    updates = compute_app_updates(tracked, list(catalogs))
    return {
        "catalogs": list(catalogs),
        "updates": updates,
        "curated": CURATED_OPEN_SOURCE_REPOS,
    }


@router.post("/api/repos/download-ipa")
async def api_repos_download_ipa(body: RepoDownloadRequest) -> dict[str, Any]:
    ensure_app_dirs()
    try:
        safe_url = await asyncio.to_thread(validate_public_https_url, body.download_url)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    safe_stem = re.sub(r"[^A-Za-z0-9._-]", "_", body.app_name or "repo_app")[:64]
    out_path = CACHE_DIR / f"{safe_stem}_{uuid.uuid4().hex[:6]}.ipa"
    max_bytes = 2 * 1024 * 1024 * 1024  # 2 GB
    total = 0

    async def _check_redirect(response: httpx.Response) -> None:
        if response.is_redirect and "location" in response.headers:
            next_url = urljoin(str(response.url), response.headers["location"])
            await asyncio.to_thread(validate_public_https_url, next_url)

    try:
        async with httpx.AsyncClient(
            timeout=120.0,
            follow_redirects=True,
            max_redirects=5,
            event_hooks={"response": [_check_redirect]},
        ) as client:
            async with client.stream("GET", safe_url, headers={"User-Agent": f"SignForge/{APP_VERSION}"}) as resp:
                resp.raise_for_status()
                await asyncio.to_thread(validate_public_https_url, str(resp.url))
                with out_path.open("wb") as f:
                    async for chunk in resp.aiter_bytes(1024 * 512):
                        total += len(chunk)
                        if total > max_bytes:
                            raise ValueError("Downloaded IPA exceeds 2 GB safety limit")
                        f.write(chunk)
        meta = await asyncio.to_thread(inspect_ipa, out_path)
        return {"ok": True, "file_path": str(out_path), "ipa": meta}
    except Exception as exc:
        out_path.unlink(missing_ok=True)
        raise HTTPException(status_code=400, detail=f"Failed downloading repo IPA: {exc}")


# --- v1.5.0: Encrypted Profile Backup & Restore (.sfbak) ---
class BackupExportRequest(BaseModel):
    passphrase: str = Field(..., min_length=6, max_length=256)


class BackupImportRequest(BaseModel):
    passphrase: str = Field(..., min_length=1, max_length=256)
    envelope: dict[str, Any]


@router.post("/api/backup/export")
async def api_backup_export(body: BackupExportRequest) -> dict[str, Any]:
    try:
        settings = db.get_settings()
        payload = {
            "app_version": APP_VERSION,
            "settings": {
                "auto_refresh_enabled": settings.get("auto_refresh_enabled", True),
                "refresh_threshold_hours": settings.get("refresh_threshold_hours", 48),
                "check_interval_seconds": settings.get("check_interval_seconds", 1800),
                "notify_on_refresh": settings.get("notify_on_refresh", True),
                "notify_low_expiry_hours": settings.get("notify_low_expiry_hours", 24),
                "wifi_silent_refresh": settings.get("wifi_silent_refresh", True),
                "anisette_url": settings.get("anisette_url"),
                "anisette_servers": settings.get("anisette_servers"),
                "language": settings.get("language", "en"),
            },
            "repo_sources": parse_saved_repo_urls(settings.get("repo_sources_json")),
        }
        envelope = await asyncio.to_thread(encrypt_backup_payload, payload, body.passphrase)
        return {"ok": True, "filename": f"SignForge-Backup-v{APP_VERSION}.sfbak", "envelope": envelope}
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/api/backup/import")
async def api_backup_import(body: BackupImportRequest) -> dict[str, Any]:
    try:
        restored = await asyncio.to_thread(decrypt_backup_payload, body.envelope, body.passphrase)
        patch: dict[str, Any] = {}
        raw_settings = restored.get("settings")
        if isinstance(raw_settings, dict):
            allowed = {
                "auto_refresh_enabled",
                "refresh_threshold_hours",
                "check_interval_seconds",
                "notify_on_refresh",
                "notify_low_expiry_hours",
                "wifi_silent_refresh",
                "anisette_url",
                "anisette_servers",
                "language",
            }
            filtered = {k: v for k, v in raw_settings.items() if k in allowed and v is not None}
            if filtered:
                # Enforce exact SettingsPatchRequest + SSRF Anisette URL validation on imported backups!
                validated_settings = await asyncio.to_thread(SettingsPatchRequest.model_validate, filtered)
                patch.update(validated_settings.model_dump(exclude_none=True))
        raw_repos = restored.get("repo_sources")
        if isinstance(raw_repos, list):
            valid_repos: list[dict[str, str]] = []
            for r in raw_repos[:25]:
                if not isinstance(r, dict) or not isinstance(r.get("url"), str):
                    continue
                safe_repo_url = await asyncio.to_thread(validate_public_https_url, r["url"])
                valid_repos.append(
                    {
                        "id": str(r.get("id") or uuid.uuid4().hex[:10])[:64],
                        "name": str(r.get("name") or urlparse(safe_repo_url).hostname or "Repo").strip()[:128],
                        "url": safe_repo_url,
                    }
                )
            patch["repo_sources_json"] = valid_repos
        updated = db.update_settings(patch) if patch else db.get_settings()
        return {"ok": True, "restored_keys": sorted(patch.keys()), "settings": updated}
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


# --- v1.5.0: In-App Release Update Checker ---
@router.get("/api/app/check-update")
async def api_app_check_update(force: bool = False) -> dict[str, Any]:
    return await asyncio.to_thread(check_signforge_update, APP_VERSION, force=force)


@router.get("/api/anisette/probe")
async def api_anisette_probe() -> dict[str, Any]:
    try:
        settings = db.get_settings()
        servers = settings.get("anisette_servers") or []
        return {"servers": await probe_anisette_servers(servers)}
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Anisette probe failed: {exc}")


@router.get("/api/anisette/identity")
async def api_anisette_identity() -> dict[str, Any]:
    return get_private_identity_status()


@router.post("/api/anisette/provision")
async def api_anisette_provision(force: bool = False) -> dict[str, Any]:
    try:
        await provision_private_v3_identity(force_reprovision=force)
        return get_private_identity_status()
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


# --- Live WebSocket Event Stream ---
@router.websocket("/ws/events")
async def ws_events(ws: WebSocket) -> None:
    if not _is_local_ws_host(ws.headers.get("host")):
        await ws.close(code=1008)
        return
    origin = ws.headers.get("origin")
    if not _is_local_ws_origin(origin):
        await ws.close(code=1008)
        return
    await event_bus.connect(ws)
    try:
        await ws.send_json(
            {
                "type": "connected",
                "data": {"shield_running": shield_daemon.is_running},
            }
        )
        while True:
            try:
                msg = await asyncio.wait_for(ws.receive_text(), timeout=60.0)
                if msg == "ping":
                    await ws.send_json({"type": "pong"})
            except asyncio.TimeoutError:
                await asyncio.wait_for(ws.send_json({"type": "ping"}), timeout=5.0)
    except WebSocketDisconnect:
        pass
    except Exception:
        pass
    finally:
        event_bus.disconnect(ws)
