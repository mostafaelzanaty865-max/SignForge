from __future__ import annotations

import asyncio
import base64
import json
import re
import secrets
import shutil
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

from fastapi import WebSocket

from .apple_gsa import (
    AppleAuthError,
    AppleSession,
    AppleSessionExpiredError,
    AppleTwoFactorRequired,
    dump_session_json,
    load_session_json,
)
from .cert_manager import (
    parse_mobileprovision,
    parse_p12,
    repack_p12_with_password,
    verify_p12_matches_profile,
)
from .config import CERTS_DIR, DEFAULT_ANISETTE_SERVERS, IPA_VAULT_DIR, PROFILES_DIR, TEMP_DIR, ensure_app_dirs
from .db import db, utc_now_iso
from .device_manager import (
    canonical_udid,
    export_pairing_file,
    get_installed_apps_and_profiles,
    install_signed_ipa,
    norm_udid,
    push_bytes_map_to_app_documents,
    push_files_to_app_documents,
)
from .ipa_studio import detect_special_app_in_ipa, inspect_ipa
from .signer import sign_ipa_sync
from .vault import protect_secret, unprotect_secret

_ACCOUNT_LOCKS: dict[str, asyncio.Lock] = {}
_DEVICE_LOCKS: dict[str, asyncio.Lock] = {}


def _get_account_lock(email: str) -> asyncio.Lock:
    key = email.strip().lower()
    lock = _ACCOUNT_LOCKS.get(key)
    if lock is None:
        lock = asyncio.Lock()
        _ACCOUNT_LOCKS[key] = lock
    return lock


def _get_device_lock(udid: str) -> asyncio.Lock:
    key = udid.replace("-", "").upper()
    lock = _DEVICE_LOCKS.get(key)
    if lock is None:
        lock = asyncio.Lock()
        _DEVICE_LOCKS[key] = lock
    return lock


def _safe_filename_stem(raw: str, fallback: str = "app", max_len: int = 80) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "_", (raw or "").strip()).strip("._")
    return (cleaned or fallback)[:max_len]


def _get_or_create_team_p12_password(safe_team: str, p12_path: Path) -> str:
    """Return a per-team vaulted random password for local Apple dev .p12 files (with legacy fallback)."""
    key = f"team_p12_pw_{safe_team}"
    raw_enc = db.get_raw_setting(key)
    if isinstance(raw_enc, str) and raw_enc.strip():
        try:
            pw = unprotect_secret(raw_enc)
            if pw:
                return pw
        except Exception:
            pass
    # Preserve compatibility with pre-v2.1.0 local .p12 files if already present on disk
    if p12_path.is_file():
        try:
            parse_p12(p12_path.read_bytes(), "signforge_local_cert")
            return "signforge_local_cert"
        except Exception:
            pass
    new_pw = secrets.token_urlsafe(24)
    db.update_settings({key: protect_secret(new_pw)})
    return new_pw


def pick_preferred_team(teams: list[dict[str, Any]]) -> tuple[dict[str, Any], str, int]:
    """Select paid Apple Developer / Organization team over a free Personal Team when both exist."""
    for team in teams:
        memberships = team.get("memberships") or []
        is_free = any("free" in str(m.get("name", "")).lower() for m in memberships)
        t_type = str(team.get("type", "")).lower()
        if not is_free and any(k in t_type for k in ("individual", "company", "enterprise")):
            return team, "developer", 999
    t0 = teams[0]
    memberships = t0.get("memberships") or []
    is_free = any("free" in str(m.get("name", "")).lower() for m in memberships)
    t_type = str(t0.get("type", "")).lower()
    if not is_free and any(k in t_type for k in ("individual", "company", "enterprise")):
        return t0, "developer", 999
    return t0, "free", 10


class EventBus:
    """Broadcasts real-time pipeline, device, and 7-Day Shield events to all connected WebSocket clients."""

    def __init__(self) -> None:
        self._clients: set[WebSocket] = set()

    async def connect(self, ws: WebSocket) -> None:
        await ws.accept()
        self._clients.add(ws)

    def disconnect(self, ws: WebSocket) -> None:
        self._clients.discard(ws)

    async def publish(self, event_type: str, data: dict[str, Any]) -> None:
        clients = list(self._clients)
        if not clients:
            return
        message = {"type": event_type, "ts": utc_now_iso(), "data": data}

        async def _send_one(ws: WebSocket) -> WebSocket | None:
            try:
                await asyncio.wait_for(ws.send_json(message), timeout=3.0)
                return None
            except Exception:
                return ws

        results = await asyncio.gather(*(_send_one(ws) for ws in clients))
        for dead_ws in results:
            if dead_ws is not None:
                self._clients.discard(dead_ws)


event_bus = EventBus()


async def ensure_fresh_apple_session(
    acc: dict[str, Any],
    settings: dict[str, Any],
    *,
    force_reauth: bool = False,
) -> AppleSession:
    """Build an AppleSession, transparently refreshing expired tokens via DPAPI + Private v3 identity."""
    sess_data = load_session_json(acc.get("session_json"))
    servers = settings.get("anisette_servers") or []
    preferred = settings.get("anisette_url")
    if preferred and preferred not in servers:
        servers = [preferred] + list(servers)

    apple = AppleSession(
        email=acc["email"],
        adsid=sess_data.get("adsid"),
        token=sess_data.get("token"),
        expiry=sess_data.get("expiry"),
        anisette_servers=servers,
    )

    if not force_reauth and not apple.is_token_expired():
        return apple

    enc_pw = acc.get("encrypted_secret_blob")
    if not enc_pw:
        raise RuntimeError(
            "Apple session expired and password was not saved. Sign in again in Accounts & Certs."
        )
    password = unprotect_secret(enc_pw)
    fresh_sess = await apple.login(password)
    db.upsert_account(
        email=acc["email"],
        team_id=acc.get("team_id"),
        team_name=acc.get("team_name"),
        account_type=acc.get("account_type", "free"),
        encrypted_secret_blob=enc_pw,
        session_json=dump_session_json(fresh_sess),
        app_ids_used=int(acc.get("app_ids_used", 0)),
        app_ids_max=int(acc.get("app_ids_max", 10)),
    )
    return apple


class SideloadPipeline:
    def __init__(self) -> None:
        self._bg_tasks: set[asyncio.Task[Any]] = set()

    def _spawn(self, coro: Any) -> asyncio.Task[Any]:
        task = asyncio.create_task(coro)
        self._bg_tasks.add(task)
        task.add_done_callback(self._bg_tasks.discard)
        return task

    async def start_sideload_job(self, request_payload: dict[str, Any]) -> dict[str, Any]:
        job = db.create_job("sideload", request_payload)
        self._spawn(self._execute_sideload(job["id"], request_payload))
        return job

    async def _log(
        self,
        job_id: str,
        msg: str,
        *,
        stage: str | None = None,
        progress: int | None = None,
        status: str | None = None,
    ) -> None:
        updated = db.update_job(
            job_id,
            status=status,
            stage=stage,
            progress=progress,
            log_line=msg,
        )
        if updated:
            await event_bus.publish("job_update", updated)

    async def _provision_with_apple_id(
        self,
        job_id: str,
        acc: dict[str, Any],
        settings: dict[str, Any],
        udid: str,
        device_name: str,
        target_bundle_id: str,
        target_display_name: str,
        special_app: str | None = None,
        keep_liveprocess: bool = False,
    ) -> tuple[Path, str, Path, str, dict[str, Any] | None, dict[str, Path]]:
        """Register device, App ID, App Group (preserving installed state), optional LiveProcess.appex, dev cert, and fresh profile(s)."""

        async def _run_portal(apple: AppleSession) -> tuple[Path, str, Path, str, dict[str, Any] | None, dict[str, Path]]:
            team_id = acc.get("team_id")
            team_name = acc.get("team_name")
            account_type = acc.get("account_type", "free")
            app_ids_max = int(acc.get("app_ids_max", 10))

            if not team_id:
                teams = await apple.list_teams()
                if not teams:
                    raise RuntimeError("No Apple Developer / Personal Team found on this Apple ID")
                chosen, account_type, app_ids_max = pick_preferred_team(teams)
                team_id = chosen["teamId"]
                team_name = chosen.get("name")

            await self._log(job_id, f"Registering UDID {udid} with Apple team {team_id}", stage="provision", progress=34)
            existing_devices = await apple.list_devices(team_id)
            target_udid_norm = norm_udid(udid)
            if not any(norm_udid(str(d.get("deviceNumber") or "")) == target_udid_norm for d in existing_devices):
                await apple.add_device(team_id, udid, device_name)

            suffix = team_id.lower()
            requested_bundle_id = (
                target_bundle_id
                if target_bundle_id.lower().endswith("." + suffix)
                else f"{target_bundle_id}.{suffix}"
            )

            await self._log(job_id, f"Provisioning App ID {requested_bundle_id}", stage="provision", progress=38)
            app_id_id, effective_bundle_id, portal_features = await apple.ensure_app_id_detail(
                team_id, requested_bundle_id, target_display_name
            )

            # Tri-state check of installed app entitlements on iPhone so in-place renewal NEVER switches
            # an app like AyuGram off `/Library/AppGroupFallback` or wipes existing App Groups!
            installed_groups: list[str] | None = None
            device_query_ok = False
            try:
                dev_snap = await get_installed_apps_and_profiles(udid)
                device_query_ok = not bool(dev_snap.get("busy"))
                if device_query_ok:
                    for dapp in dev_snap.get("apps") or []:
                        if str(dapp.get("bundle_id") or "").lower() == effective_bundle_id.lower():
                            installed_groups = list(dapp.get("application_groups") or [])
                            break
            except Exception:
                device_query_ok = False

            is_special_container = special_app in ("sidestore_lc", "sidestore", "signforge_allinone", "livecontainer")
            target_groups: list[str] | None
            if is_special_container:
                if installed_groups:
                    target_groups = list(installed_groups)
                elif special_app in ("sidestore_lc", "signforge_allinone"):
                    target_groups = [f"group.com.SideStore.SideStore.{team_id}"]
                else:
                    target_groups = [f"group.{effective_bundle_id}"]
            elif installed_groups is not None:
                target_groups = list(installed_groups)  # Empty list = explicitly keep APG3427HIY off!
            elif device_query_ok:
                target_groups = []  # Not installed normal app -> no forced App Group
            else:
                target_groups = None  # Query failed -> do NOT mutate Portal APG3427HIY

            group_identifier: str | None = None
            assigned_group_ids: list[str] = []
            if target_groups:
                await apple.enable_app_groups_on_app_id(team_id, app_id_id)
                for grp_ident in target_groups:
                    await self._log(
                        job_id,
                        f"Configuring Apple App Group {grp_ident}",
                        stage="provision",
                        progress=41,
                    )
                    app_group_id = await apple.ensure_app_group(team_id, target_display_name, grp_ident)
                    await apple.assign_app_group_to_app_id(team_id, app_id_id, app_group_id)
                    if group_identifier is None:
                        group_identifier = grp_ident
                    assigned_group_ids.append(app_group_id)
            elif target_groups == [] and portal_features.get("APG3427HIY") is True:
                try:
                    await apple.disable_app_groups_on_app_id(team_id, app_id_id)
                    await self._log(
                        job_id,
                        f"Kept App Groups disabled on {effective_bundle_id} to preserve private app data container",
                        stage="provision",
                        progress=41,
                    )
                except Exception:
                    pass

            # Provision dedicated <effective_bundle_id>.LiveProcess extension App ID + shared App Group
            # when signing SignForge All-in-One / LiveContainer (unlocks Simultaneous Multi-App Multitask!).
            liveprocess_app_id_id: str | None = None
            liveprocess_bundle_id: str | None = None
            if keep_liveprocess:
                lp_req_id = f"{effective_bundle_id}.LiveProcess"
                await self._log(
                    job_id,
                    f"Provisioning Multitask extension App ID {lp_req_id}",
                    stage="provision",
                    progress=42,
                )
                liveprocess_app_id_id, liveprocess_bundle_id, _ = await apple.ensure_app_id_detail(
                    team_id, lp_req_id, f"{target_display_name} LiveProcess"
                )
                if assigned_group_ids:
                    await apple.enable_app_groups_on_app_id(team_id, liveprocess_app_id_id)
                    for grp_id in assigned_group_ids:
                        await apple.assign_app_group_to_app_id(team_id, liveprocess_app_id_id, grp_id)

            # Refresh real App ID quota count in DB
            try:
                app_id_info = await apple.list_app_ids(team_id)
                db.upsert_account(
                    email=acc["email"],
                    team_id=team_id,
                    team_name=team_name,
                    account_type=account_type,
                    app_ids_used=app_id_info["used"],
                    app_ids_max=max(app_ids_max, app_id_info.get("max_quantity", 10))
                    if account_type == "developer"
                    else app_id_info.get("max_quantity", 10),
                )
            except Exception:
                pass

            safe_team = _safe_filename_stem(str(team_id), "team", 32)
            safe_bid = _safe_filename_stem(effective_bundle_id, "app", 80)
            p12_path = (CERTS_DIR / f"apple_{safe_team}.p12").resolve()
            if not p12_path.is_relative_to(CERTS_DIR.resolve()):
                raise RuntimeError("Invalid team certificate path")
            p12_password = _get_or_create_team_p12_password(safe_team, p12_path)
            need_new_cert = not p12_path.is_file()
            if not need_new_cert:
                try:
                    p12_meta = parse_p12(p12_path.read_bytes(), p12_password)
                    if p12_meta.get("is_expired"):
                        need_new_cert = True
                except Exception:
                    need_new_cert = True

            if need_new_cert:
                await self._log(
                    job_id,
                    "Generating RSA-2048 development certificate via Apple Portal",
                    stage="provision",
                    progress=43,
                )
                await apple.create_dev_certificate_p12(team_id, p12_path, p12_password)

            profile_path = (PROFILES_DIR / f"{safe_team}_{safe_bid}.mobileprovision").resolve()
            if not profile_path.is_relative_to(PROFILES_DIR.resolve()):
                raise RuntimeError("Invalid provisioning profile path")
            tmp_profile = profile_path.with_suffix(f".{uuid.uuid4().hex[:6]}.tmp")
            try:
                await apple.download_provisioning_profile(team_id, app_id_id, tmp_profile)
                tmp_profile.replace(profile_path)
            finally:
                tmp_profile.unlink(missing_ok=True)

            # Critical check: ensure our local .p12 certificate was NOT revoked by another tool (Sideloadly/AltStore)
            p12_meta = parse_p12(p12_path.read_bytes(), p12_password)
            prof_meta = parse_mobileprovision(profile_path.read_bytes())
            if not verify_p12_matches_profile(p12_meta, prof_meta):
                await self._log(
                    job_id,
                    "Local certificate was superseded on Apple Portal — issuing fresh signing certificate",
                    stage="provision",
                    progress=46,
                )
                await apple.create_dev_certificate_p12(team_id, p12_path, p12_password)
                p12_meta = parse_p12(p12_path.read_bytes(), p12_password)
                matched_after_reissue = False
                for dl_try in range(2):
                    tmp_profile = profile_path.with_suffix(f".{uuid.uuid4().hex[:6]}.tmp")
                    try:
                        await apple.download_provisioning_profile(team_id, app_id_id, tmp_profile)
                        tmp_profile.replace(profile_path)
                    finally:
                        tmp_profile.unlink(missing_ok=True)
                    prof_meta = parse_mobileprovision(profile_path.read_bytes())
                    if verify_p12_matches_profile(p12_meta, prof_meta):
                        matched_after_reissue = True
                        break
                    if dl_try == 0:
                        await asyncio.sleep(1.5)
                if not matched_after_reissue:
                    raise RuntimeError(
                        "Apple Portal returned a provisioning profile that does not contain the newly issued signing certificate."
                    )

            extension_profiles: dict[str, Path] = {}
            if liveprocess_app_id_id and liveprocess_bundle_id:
                safe_lp_bid = _safe_filename_stem(liveprocess_bundle_id, "liveprocess", 90)
                lp_profile_path = (PROFILES_DIR / f"{safe_team}_{safe_lp_bid}.mobileprovision").resolve()
                if not lp_profile_path.is_relative_to(PROFILES_DIR.resolve()):
                    raise RuntimeError("Invalid extension provisioning profile path")
                lp_matched = False
                for lp_try in range(2):
                    tmp_lp = lp_profile_path.with_suffix(f".{uuid.uuid4().hex[:6]}.tmp")
                    try:
                        await apple.download_provisioning_profile(team_id, liveprocess_app_id_id, tmp_lp)
                        tmp_lp.replace(lp_profile_path)
                    finally:
                        tmp_lp.unlink(missing_ok=True)
                    lp_meta = parse_mobileprovision(lp_profile_path.read_bytes())
                    if verify_p12_matches_profile(p12_meta, lp_meta):
                        lp_matched = True
                        break
                    if lp_try == 0:
                        await asyncio.sleep(1.5)
                if not lp_matched:
                    raise RuntimeError(
                        "Apple Portal returned a LiveProcess extension profile that does not contain our active signing certificate."
                    )
                extension_profiles[liveprocess_bundle_id] = lp_profile_path
                await self._log(
                    job_id,
                    f"Downloaded verified Multitask profile for {liveprocess_bundle_id}",
                    stage="provision",
                    progress=47,
                )

            special_cfg: dict[str, Any] | None = None
            if special_app:
                machine_id: str | None = None
                if special_app in ("sidestore_lc", "sidestore", "signforge_allinone"):
                    try:
                        machine_id = await apple.get_cert_machine_id(team_id, p12_meta["serial_number"])
                    except Exception:
                        machine_id = None
                special_cfg = {
                    "special_app": special_app,
                    "group_identifier": group_identifier,
                    "device_udid": udid,
                    "anisette_url": settings.get("anisette_url") or DEFAULT_ANISETTE_SERVERS[0],
                    "cert_serial": p12_meta["serial_number"],
                    "machine_id": machine_id,
                }

            await self._log(job_id, "Downloaded verified provisioning profile from Apple", stage="provision", progress=48)
            # Snapshot team p12 & profile(s) into a per-job isolated directory BEFORE releasing _get_account_lock
            # so concurrent jobs on the same Apple ID never overwrite each other's shared cert/profile mid-sign!
            job_creds_dir = TEMP_DIR / f"job_creds_{job_id}"
            job_creds_dir.mkdir(parents=True, exist_ok=True)
            job_p12 = job_creds_dir / p12_path.name
            job_profile = job_creds_dir / profile_path.name
            shutil.copy2(p12_path, job_p12)
            shutil.copy2(profile_path, job_profile)
            job_ext_profiles: dict[str, Path] = {}
            for ext_bid_k, ext_mp_path in extension_profiles.items():
                dst_ext = job_creds_dir / ext_mp_path.name
                shutil.copy2(ext_mp_path, dst_ext)
                job_ext_profiles[ext_bid_k] = dst_ext
            return job_p12, p12_password, job_profile, effective_bundle_id, special_cfg, job_ext_profiles

        # Serialize Apple GSA + Portal provisioning per account to prevent concurrent cert revocations or login races
        async with _get_account_lock(acc["email"]):
            fresh_acc = db.get_account(acc["id"]) or acc
            apple = await ensure_fresh_apple_session(fresh_acc, settings, force_reauth=False)
            try:
                return await _run_portal(apple)
            except AppleSessionExpiredError:
                await self._log(
                    job_id,
                    "Apple session expired — silently refreshing credentials with Private Anisette v3",
                    stage="provision",
                    progress=32,
                )
                fresh_apple = await ensure_fresh_apple_session(fresh_acc, settings, force_reauth=True)
                return await _run_portal(fresh_apple)

    async def _execute_sideload(self, job_id: str, payload: dict[str, Any]) -> None:
        ensure_app_dirs()
        signed_out: Path | None = None
        created_vault_ipa: Path | None = None
        tracked_app_id: str | None = payload.get("tracked_app_id")
        try:
            ipa_path = Path(payload["ipa_path"])
            udid = canonical_udid(str(payload["device_udid"]))
            if not udid:
                raise RuntimeError("Target device UDID is empty")
            device_name = str(payload.get("device_name") or "iPhone")
            signing_mode = payload.get("signing_mode", "certificate")  # 'apple_id' or 'certificate'
            raw_patch = payload.get("patch_options") or {}
            patch_options = dict(raw_patch) if isinstance(raw_patch, dict) else {}
            # Certificate mode uses a static .mobileprovision that cannot be silently renewed without re-import
            auto_refresh = bool(payload.get("auto_refresh", True)) and signing_mode == "apple_id"

            # Stage 1: Inspect IPA
            await self._log(job_id, f"Inspecting IPA: {ipa_path.name}", stage="inspect", progress=10, status="running")
            meta = await asyncio.to_thread(inspect_ipa, ipa_path)
            target_bundle_id = str(patch_options.get("bundle_id") or "").strip() or str(meta.get("bundle_id") or "").strip()
            if not target_bundle_id:
                raise RuntimeError("IPA Info.plist is missing a valid CFBundleIdentifier")
            target_display_name = str(patch_options.get("display_name") or "").strip() or str(meta.get("display_name") or "App")
            await self._log(
                job_id,
                f"Detected {meta['display_name']} v{meta['version']} ({meta['bundle_id']}) [{', '.join(meta['architectures']) or 'unknown'}]",
                stage="inspect",
                progress=20,
            )

            # Reuse existing vaulted IPA during 7-day refreshes instead of duplicating files on disk
            if ipa_path.resolve().parent == IPA_VAULT_DIR.resolve():
                vault_ipa_path = ipa_path.resolve()
            else:
                safe_stem = _safe_filename_stem(target_bundle_id, "app", 80)
                vault_ipa_name = f"{safe_stem}_{uuid.uuid4().hex[:8]}.ipa"
                vault_ipa_path = (IPA_VAULT_DIR / vault_ipa_name).resolve()
                if not vault_ipa_path.is_relative_to(IPA_VAULT_DIR.resolve()):
                    raise RuntimeError("Invalid IPA vault destination path")
                await asyncio.to_thread(shutil.copy2, ipa_path, vault_ipa_path)
                created_vault_ipa = vault_ipa_path

            # Stage 2: Provision (either .p12 + .mobileprovision cert OR Apple ID Personal Team)
            special_app = await asyncio.to_thread(detect_special_app_in_ipa, vault_ipa_path)
            special_app_config: dict[str, Any] | None = {"special_app": special_app} if special_app else None
            if special_app:
                sp_msg = (
                    "Detected SignForge Mobile companion — will auto-deliver Zero-PC pairing file & PC Companion config"
                    if special_app == "signforge_mobile"
                    else f"Detected special app bundle ({special_app}) — enabling App Group + LiveContainer entitlements"
                )
                await self._log(
                    job_id,
                    sp_msg,
                    stage="provision",
                    progress=28,
                )
            await self._log(job_id, f"Preparing signing credentials ({signing_mode})", stage="provision", progress=30)
            p12_path: Path
            p12_password: str
            profile_path: Path
            account_id: str | None = payload.get("account_id")
            cert_id: str | None = payload.get("cert_id")
            install_pkg_type: str | None = "Developer"
            extension_profiles: dict[str, Path] = {}

            if signing_mode == "certificate":
                if not cert_id:
                    raise RuntimeError("No .p12 certificate selected")
                cert = db.get_certificate(cert_id)
                if not cert:
                    raise RuntimeError("Selected certificate not found in vault")
                p12_path = Path(cert["p12_path"])
                p12_password = unprotect_secret(cert.get("encrypted_p12_password") or "")
                profile_path = Path(cert["profile_path"])
                if not p12_path.is_file() or not profile_path.is_file():
                    raise RuntimeError("Certificate .p12 or .mobileprovision file is missing from disk — re-import it in Accounts & Certs")

                # Pre-flight validate expiry, distribution type, and target device UDID before signing
                prof_pre = parse_mobileprovision(profile_path.read_bytes())
                if prof_pre.get("is_expired"):
                    raise RuntimeError(f"Provisioning profile '{cert['name']}' has expired ({prof_pre.get('expiration_date')})")
                p12_pre = parse_p12(p12_path.read_bytes(), p12_password)
                if p12_pre.get("is_expired"):
                    raise RuntimeError(f"Signing certificate '{cert['name']}' has expired ({p12_pre.get('not_after')})")
                prov_udids = {norm_udid(u) for u in (prof_pre.get("provisioned_devices") or [])}
                if not prof_pre.get("provisions_all_devices"):
                    if not prov_udids:
                        raise RuntimeError(
                            f"Provisioning profile '{cert['name']}' is an App Store profile (no provisioned devices) and cannot be sideloaded directly."
                        )
                    if norm_udid(udid) not in prov_udids:
                        raise RuntimeError(
                            f"Target device UDID ({udid}) is not included in provisioning profile '{cert['name']}'."
                        )

                # Use Developer PackageType only for Development certs (get-task-allow=True); use Customer ({}) for Enterprise/Ad-Hoc Distribution
                prof_ents = prof_pre.get("entitlements") or {}
                install_pkg_type = "Developer" if prof_ents.get("get-task-allow") else None

                # Align bundle ID automatically if the profile targets a single explicit App ID
                prof_pattern = (cert.get("bundle_id_pattern") or "").strip()
                if prof_pattern and "*" not in prof_pattern and not patch_options.get("bundle_id"):
                    if prof_pattern != meta["bundle_id"]:
                        patch_options["bundle_id"] = prof_pattern
                        target_bundle_id = prof_pattern
                        await self._log(
                            job_id,
                            f"Aligned Bundle ID to explicit profile App ID -> {prof_pattern}",
                            stage="provision",
                            progress=40,
                        )

                # Single-profile signing strips nested mobileprovisions; auto-strip PlugIns/Watch unless explicitly kept on wildcard profile
                if meta.get("app_extensions_count", 0) > 0 and ("*" not in prof_pattern or "strip_plugins" not in patch_options):
                    patch_options["strip_plugins"] = True
                    await self._log(
                        job_id,
                        f"Auto-stripping {meta['app_extensions_count']} PlugIns extensions for single-profile certificate compatibility",
                        stage="provision",
                        progress=42,
                    )
                if meta.get("has_watch_app") and ("*" not in prof_pattern or "strip_watch" not in patch_options):
                    patch_options["strip_watch"] = True
                    await self._log(
                        job_id,
                        "Auto-stripping Watch/ companion app for single-profile certificate compatibility",
                        stage="provision",
                        progress=42,
                    )

                if special_app in ("sidestore_lc", "sidestore", "signforge_allinone"):
                    settings_c = db.get_settings()
                    app_groups = prof_ents.get("com.apple.security.application-groups")
                    first_group = app_groups[0] if isinstance(app_groups, list) and app_groups else None
                    special_app_config = {
                        "special_app": special_app,
                        "group_identifier": first_group,
                        "device_udid": udid,
                        "anisette_url": settings_c.get("anisette_url") or DEFAULT_ANISETTE_SERVERS[0],
                        "cert_serial": p12_pre.get("serial_number"),
                        "machine_id": None,
                    }

                await self._log(
                    job_id,
                    f"Using certificate '{cert['name']}' (Team {cert.get('team_id') or 'N/A'})",
                    stage="provision",
                    progress=45,
                )
            elif signing_mode == "apple_id":
                if not account_id:
                    raise RuntimeError("No Apple ID account selected")
                acc = db.get_account(account_id)
                if not acc:
                    raise RuntimeError("Selected Apple ID account not found")
                settings = db.get_settings()

                # For SignForge All-in-One / LiveContainer: KEEP PlugIns/LiveProcess.appex so Simultaneous
                # Multi-App Multitask works (running Spotify + WhatsApp together in 1 slot!) while stripping
                # any other unused plugins. For normal apps: strip all PlugIns/ and Watch/.
                has_liveprocess = any(
                    str(p).lower() == "liveprocess.appex" for p in (meta.get("plugins") or [])
                )
                keep_liveprocess = (
                    special_app in ("signforge_allinone", "sidestore_lc", "livecontainer")
                    and has_liveprocess
                )
                if keep_liveprocess:
                    patch_options["strip_plugins"] = True
                    patch_options["keep_plugins"] = ["LiveProcess.appex"]
                    await self._log(
                        job_id,
                        "Preserving PlugIns/LiveProcess.appex for Simultaneous Multi-App Multitask mode",
                        stage="provision",
                        progress=31,
                    )
                elif meta.get("app_extensions_count", 0) > 0 and not patch_options.get("strip_plugins"):
                    patch_options["strip_plugins"] = True
                    await self._log(
                        job_id,
                        f"Auto-stripping {meta['app_extensions_count']} PlugIns extensions for single-profile Apple ID compatibility",
                        stage="provision",
                        progress=31,
                    )
                if meta.get("has_watch_app") and not patch_options.get("strip_watch"):
                    patch_options["strip_watch"] = True
                    await self._log(
                        job_id,
                        "Auto-stripping Watch/ companion app for single-profile Apple ID compatibility",
                        stage="provision",
                        progress=31,
                    )

                (
                    p12_path,
                    p12_password,
                    profile_path,
                    effective_bundle_id,
                    special_app_config,
                    extension_profiles,
                ) = await self._provision_with_apple_id(
                    job_id,
                    acc,
                    settings,
                    udid,
                    device_name,
                    target_bundle_id,
                    target_display_name,
                    special_app=special_app,
                    keep_liveprocess=keep_liveprocess,
                )
                patch_options["bundle_id"] = effective_bundle_id
                target_bundle_id = effective_bundle_id
            else:
                raise RuntimeError(f"Unsupported signing_mode: {signing_mode}")

            # Stage 3 & 4: Patch + Native Sign + Cryptographic Self-Verify
            await self._log(job_id, "Patching bundle and executing native code signing", stage="sign", progress=55)
            signed_out = TEMP_DIR / f"signed_{uuid.uuid4().hex[:8]}_{ipa_path.name}"
            loop = asyncio.get_running_loop()

            def _sync_log(msg: str) -> None:
                asyncio.run_coroutine_threadsafe(self._log(job_id, msg, stage="sign"), loop)

            sign_result = await asyncio.to_thread(
                sign_ipa_sync,
                ipa_path=vault_ipa_path,
                p12_path=p12_path,
                p12_password=p12_password,
                profile_path=profile_path,
                output_ipa_path=signed_out,
                patch_options=patch_options,
                special_app_config=special_app_config,
                extension_profiles=extension_profiles or None,
                log_cb=_sync_log,
            )
            await self._log(
                job_id,
                f"Signed successfully with {sign_result['signer']} ({sign_result['signed_size_bytes']:,} bytes)",
                stage="sign",
                progress=72,
            )

            # Stage 5: Install to connected iPhone
            await self._log(job_id, f"Uploading and installing to {device_name} ({udid})", stage="install", progress=75)
            last_logged_pct = -1

            def _install_progress(pct: int) -> None:
                nonlocal last_logged_pct
                if pct == last_logged_pct:
                    return
                last_logged_pct = pct
                mapped = min(98, 75 + int(pct * 0.23))
                self._spawn(
                    self._log(job_id, f"iOS install progress: {pct}%", stage="install", progress=mapped)
                )

            async with _get_device_lock(udid):
                await install_signed_ipa(
                    udid,
                    signed_out,
                    progress_cb=_install_progress,
                    package_type=install_pkg_type,
                )

                # For SignForge Mobile & SignForge All-in-One, auto-push pairing file + PC Companion config (+ JIT-less cert for Container!)
                if special_app in ("signforge_mobile", "signforge_allinone"):
                    try:
                        from .companion import build_companion_config_payload

                        exported_pair = await export_pairing_file(udid)
                        pair_bytes = await asyncio.to_thread(Path(exported_pair["file_path"]).read_bytes)
                        comp_cfg = build_companion_config_payload(udid=udid, ensure_token=True)
                        cfg_bytes = json.dumps(comp_cfg, indent=2).encode("utf-8")

                        if special_app == "signforge_allinone":
                            jitless_pw = p12_password or secrets.token_urlsafe(16)
                            p12_bytes = await asyncio.to_thread(
                                repack_p12_with_password, p12_path, p12_password, jitless_pw
                            )
                            jitless_payload = json.dumps(
                                {
                                    "p12_b64": base64.b64encode(p12_bytes).decode("ascii"),
                                    "password": jitless_pw,
                                }
                            ).encode("utf-8")
                            push_map = {
                                "SideStore/Documents/ALTPairingFile.mobiledevicepairing": pair_bytes,
                                "pairingFile.mobiledevicepairing": pair_bytes,
                                "SideStore/Documents/companion_config.json": cfg_bytes,
                                "SideStore/Documents/jitless_cert.json": jitless_payload,
                            }
                            log_ok = (
                                f"Pre-configured SignForge All-in-One ({target_bundle_id}) with Zero-PC pairing file, "
                                "PC Companion token, and automatic JIT-less ZSign certificate"
                            )
                        else:
                            push_map = {
                                "ALTPairingFile.mobiledevicepairing": pair_bytes,
                                "companion_config.json": cfg_bytes,
                            }
                            log_ok = (
                                f"Pre-configured SignForge Mobile ({target_bundle_id}) with Zero-PC pairing file + PC Companion token"
                            )

                        await push_bytes_map_to_app_documents(udid, target_bundle_id, push_map)
                        await self._log(job_id, log_ok, stage="install", progress=99)

                        # v2.0.0: Auto-sync SignForge IPA itself into on-device IPA_Vault so Zero-PC
                        # self-renewal works immediately on Day 1 without manual file import!
                        sf_vault_rel = (
                            "SideStore/Documents/IPA_Vault/SignForge-AllInOne.ipa"
                            if special_app == "signforge_allinone"
                            else "IPA_Vault/SignForge-iOS.ipa"
                        )
                        try:
                            await push_files_to_app_documents(
                                udid,
                                target_bundle_id,
                                str(vault_ipa_path),
                                [sf_vault_rel],
                            )
                            await self._log(
                                job_id,
                                f"Auto-synced {vault_ipa_path.name} into iPhone IPA_Vault (Zero-PC self-renewal armed!)",
                                stage="install",
                                progress=99,
                            )
                        except Exception as v_exc:
                            await self._log(
                                job_id,
                                f"Note: SignForge installed (IPA_Vault self-sync skipped: {v_exc})",
                                stage="install",
                                progress=99,
                            )
                    except Exception as sf_exc:
                        await self._log(
                            job_id,
                            f"Note: {special_app} installed (auto-config push skipped: {sf_exc})",
                            stage="install",
                            progress=99,
                        )

                # v2.1.0: For ANY standalone sideloaded app (e.g. AyuGram, EeveeSpotify, Delta, UTM),
                # automatically copy its source .ipa into SignForge Mobile's on-device IPA_Vault so
                # Zero-PC "Renew All" works immediately! Prefer SignForge All-in-One, then SignForge Mobile,
                # falling back cleanly if the first target is unavailable.
                if special_app not in ("signforge_mobile", "signforge_allinone"):
                    try:
                        host_candidates: list[tuple[int, str, bool]] = []
                        seen_hosts: set[str] = set()

                        def _add_host_candidate(bid_val: str, is_container_hint: bool | None = None) -> None:
                            low = bid_val.lower()
                            if low in seen_hosts:
                                return
                            if low.startswith("com.signforge.allinone"):
                                seen_hosts.add(low)
                                host_candidates.append((0, bid_val, True))
                            elif low.startswith("com.signforge.mobile"):
                                seen_hosts.add(low)
                                host_candidates.append((1, bid_val, False))
                            elif low.startswith("com.kdt.livecontainer") and is_container_hint is True:
                                seen_hosts.add(low)
                                host_candidates.append((2, bid_val, True))

                        for rec in db.list_tracked_apps():
                            if norm_udid(rec.get("device_udid")) != norm_udid(udid):
                                continue
                            rbid = str(rec.get("bundle_id") or "")
                            rname = str(rec.get("display_name") or "").lower()
                            _add_host_candidate(rbid, is_container_hint=("signforge" in rname))

                        if not host_candidates:
                            live_info = await get_installed_apps_and_profiles(udid)
                            for inst_app in live_info.get("apps") or []:
                                ibid = str(inst_app.get("bundle_id") or "")
                                iname = str(inst_app.get("display_name") or "").lower()
                                _add_host_candidate(ibid, is_container_hint=("signforge" in iname))

                        host_candidates.sort(key=lambda item: item[0])

                        if host_candidates:
                            safe_app = _safe_filename_stem(target_display_name, "App", 32)
                            # Key filename by target_bundle_id so cloned apps never overwrite each other in IPA_Vault!
                            safe_target_bid = _safe_filename_stem(target_bundle_id, "app", 64)
                            vault_fname = f"{safe_app}_{safe_target_bid}.ipa"
                            synced_host: str | None = None
                            last_vsync_err: Exception | None = None
                            for _prio, sf_host_bid, sf_host_is_container in host_candidates:
                                vault_rel = (
                                    f"SideStore/Documents/IPA_Vault/{vault_fname}"
                                    if sf_host_is_container
                                    else f"IPA_Vault/{vault_fname}"
                                )
                                try:
                                    await push_files_to_app_documents(
                                        udid,
                                        sf_host_bid,
                                        str(vault_ipa_path),
                                        [vault_rel],
                                        skip_if_same_size=True,
                                    )
                                    synced_host = sf_host_bid
                                    break
                                except Exception as host_exc:
                                    last_vsync_err = host_exc
                                    continue
                            if synced_host:
                                await self._log(
                                    job_id,
                                    f"Auto-synced {vault_fname} into iPhone SignForge IPA_Vault ({synced_host})",
                                    stage="install",
                                    progress=99,
                                )
                            elif last_vsync_err is not None:
                                raise last_vsync_err
                    except Exception as vsync_exc:
                        await self._log(
                            job_id,
                            f"Note: app installed (iPhone IPA_Vault auto-sync skipped: {vsync_exc})",
                            stage="install",
                            progress=99,
                        )

                # For SideStore / LiveContainer+SideStore, auto-push pairing file under the same device lock!
                if special_app in ("sidestore_lc", "sidestore"):
                    try:
                        exported_pair = await export_pairing_file(udid)
                        has_rp = bool(exported_pair.get("has_rppairing"))
                        if special_app == "sidestore_lc":
                            targets = ["SideStore/Documents/ALTPairingFile.mobiledevicepairing", "pairingFile.mobiledevicepairing"]
                        else:
                            targets = (
                                ["ALTPairingFile.mobiledevicepairing", "PairingFile_RemoteRP.plist"]
                                if has_rp
                                else ["ALTPairingFile.mobiledevicepairing"]
                            )
                        await push_files_to_app_documents(
                            udid,
                            target_bundle_id,
                            exported_pair["file_path"],
                            targets,
                        )
                        if has_rp:
                            pair_msg = f"Delivered combined iOS RemotePairing + Lockdown file directly to {target_bundle_id}"
                        elif exported_pair.get("requires_usb_for_rppairing"):
                            pair_msg = (
                                f"Delivered Lockdown pairing file to {target_bundle_id} "
                                "(connect via USB once in Zero-PC Lab to add iOS 17.4-27 RemotePairing keys)"
                            )
                        else:
                            pair_msg = f"Delivered Lockdown pairing file directly to {target_bundle_id}"
                        await self._log(job_id, pair_msg, stage="install", progress=99)
                    except Exception as p_exc:
                        await self._log(
                            job_id,
                            f"Note: pairing file saved locally (auto-push skipped: {p_exc})",
                            stage="install",
                            progress=99,
                        )

            # Stage 6: Track in 7-Day Shield DB (use profile metadata from signer result to avoid concurrent overwrite race)
            prof_meta = sign_result.get("profile") or parse_mobileprovision(profile_path.read_bytes())
            expires_at = prof_meta.get("expiration_date") or (
                datetime.now(timezone.utc) + timedelta(days=7)
            ).isoformat()

            existing_tracked = db.get_tracked_app(tracked_app_id) if tracked_app_id else None
            # Also look up any existing tracked row for (udid, target_bundle_id) so we can prune orphaned old vault IPAs
            old_vault_path_str: str | None = None
            for prev_rec in db.list_tracked_apps():
                if (
                    norm_udid(prev_rec.get("device_udid")) == norm_udid(udid)
                    and str(prev_rec.get("bundle_id") or "").lower() == target_bundle_id.lower()
                ):
                    old_vault_path_str = prev_rec.get("ipa_vault_path")
                    break
            preserved_threshold = (
                int(existing_tracked["refresh_threshold_hours"])
                if existing_tracked and existing_tracked.get("refresh_threshold_hours")
                else int(db.get_settings().get("refresh_threshold_hours", 48))
            )

            new_vault_resolved = str(vault_ipa_path.resolve())
            tracked = db.upsert_tracked_app(
                {
                    "device_udid": udid,
                    "device_name": device_name,
                    "bundle_id": target_bundle_id,
                    "original_bundle_id": meta["bundle_id"],
                    "display_name": target_display_name,
                    "version": str(patch_options.get("version") or "").strip() or str(meta.get("version") or ""),
                    "ipa_vault_path": new_vault_resolved,
                    "icon_b64": meta.get("icon_b64"),
                    "signing_mode": signing_mode,
                    "account_id": account_id,
                    "cert_id": cert_id,
                    "patch_options": patch_options,
                    "auto_refresh": auto_refresh,
                    "refresh_threshold_hours": preserved_threshold,
                    "signed_at": utc_now_iso(),
                    "expires_at": expires_at,
                    "last_refresh_status": "active",
                    "last_error": None,
                }
            )

            # Prune superseded PC ipa_vault_path if no tracked app references it anymore
            if old_vault_path_str and old_vault_path_str != new_vault_resolved:
                remaining_apps = db.list_tracked_apps()
                if not any(r.get("ipa_vault_path") == old_vault_path_str for r in remaining_apps):
                    try:
                        old_vp = Path(old_vault_path_str).resolve()
                        if old_vp.parent == IPA_VAULT_DIR.resolve() and old_vp.is_file():
                            old_vp.unlink(missing_ok=True)
                    except OSError:
                        pass

            if tracked_app_id and tracked_app_id != tracked["id"]:
                db.update_tracked_app_fields(
                    tracked_app_id,
                    {"last_refresh_status": "active", "last_error": None},
                )

            created_vault_ipa = None  # Vault IPA is now owned by tracked_app
            tracked_for_job = dict(tracked)
            tracked_for_job.pop("icon_b64", None)
            final_job = db.update_job(
                job_id,
                status="completed",
                stage="done",
                progress=100,
                log_line=f"Installed {target_display_name} and registered in 7-Day Renewal Shield (expires {expires_at})",
                result={"tracked_app": tracked_for_job, "profile": prof_meta},
            )
            if final_job:
                await event_bus.publish("job_update", final_job)
                await event_bus.publish("shield_updated", {"tracked_app": tracked})
        except Exception as exc:
            if created_vault_ipa and created_vault_ipa.is_file():
                try:
                    created_vault_ipa.unlink(missing_ok=True)
                except OSError:
                    pass
            if tracked_app_id:
                err_str = str(exc)
                err_low = err_str.lower()
                is_fatal_auth = isinstance(exc, (AppleTwoFactorRequired, AppleAuthError)) or any(
                    marker in err_low
                    for marker in (
                        "password was not saved",
                        "not found in vault",
                        "account not found",
                        "missing from disk",
                        "has expired",
                        "lockout",
                    )
                )
                patch_fields: dict[str, Any] = {"last_refresh_status": "error", "last_error": err_str}
                if is_fatal_auth:
                    patch_fields["auto_refresh"] = False
                db.update_tracked_app_fields(tracked_app_id, patch_fields)
                await event_bus.publish("shield_updated", {"tracked_app_id": tracked_app_id, "error": err_str})
            failed = db.update_job(
                job_id,
                status="failed",
                stage="error",
                error=str(exc),
                log_line=f"Error: {exc}",
            )
            if failed:
                await event_bus.publish("job_update", failed)
        finally:
            if signed_out and signed_out.exists():
                try:
                    signed_out.unlink()
                except OSError:
                    pass
            job_creds_dir = TEMP_DIR / f"job_creds_{job_id}"
            if job_creds_dir.is_dir():
                shutil.rmtree(job_creds_dir, ignore_errors=True)


pipeline = SideloadPipeline()
