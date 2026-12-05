from __future__ import annotations

import asyncio
import os
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .db import db, utc_now_iso
from .device_manager import get_installed_apps_and_profiles, list_devices, norm_udid
from .pipeline import event_bus, pipeline

_FAILURE_BACKOFF_SECONDS = 1800.0  # 30 minutes backoff after an auto-refresh error


def compute_expiry_stats(
    expires_at_iso: str | None,
    *,
    signed_at_iso: str | None = None,
    is_free_7day: bool | None = None,
) -> dict[str, Any]:
    if not expires_at_iso:
        return {
            "remaining_seconds": None,
            "remaining_hours": None,
            "percent_remaining": 0,
            "health": "unknown",
        }
    try:
        dt = datetime.fromisoformat(expires_at_iso.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
    except (ValueError, TypeError):
        return {
            "remaining_seconds": None,
            "remaining_hours": None,
            "percent_remaining": 0,
            "health": "unknown",
        }

    now = datetime.now(timezone.utc)
    rem_sec = max(0, int((dt - now).total_seconds()))
    rem_hours = round(rem_sec / 3600.0, 2)

    # Derive true lifetime from signed_at -> expires_at when available (avoids 240h cliff on 1-year certs!)
    total_hours: float | None = None
    if signed_at_iso:
        try:
            start_dt = datetime.fromisoformat(signed_at_iso.replace("Z", "+00:00"))
            if start_dt.tzinfo is None:
                start_dt = start_dt.replace(tzinfo=timezone.utc)
            span_h = (dt - start_dt).total_seconds() / 3600.0
            if span_h >= 1.0:
                total_hours = span_h
        except (ValueError, TypeError):
            pass
    if total_hours is None:
        if is_free_7day is True:
            total_hours = 168.0
        elif is_free_7day is False:
            total_hours = 8760.0
        else:
            total_hours = 168.0 if rem_hours <= 168.0 else 8760.0

    pct = min(100, max(0, int((rem_hours / total_hours) * 100)))

    if rem_sec == 0:
        health = "expired"
    elif rem_hours <= 48:
        health = "warning"
    else:
        health = "healthy"

    return {
        "remaining_seconds": rem_sec,
        "remaining_hours": rem_hours,
        "percent_remaining": pct,
        "health": health,
    }


def _sanitize_ps_toast(text: str) -> str:
    clean = str(text or "")
    for ch in ("'", '"', "`", "$", "\r", "\n", "\x00"):
        clean = clean.replace(ch, " ")
    return " ".join(clean.split())[:160]


def send_windows_toast(title: str, body: str) -> None:
    """Fire a lightweight native Windows notification passing text strictly via environment variables (zero injection)."""
    if sys.platform != "win32":
        return
    safe_title = _sanitize_ps_toast(title)
    safe_body = _sanitize_ps_toast(body)
    ps = (
        "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > $null; "
        "$tpl = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent("
        "[Windows.UI.Notifications.ToastTemplateType]::ToastText02); "
        "$nodes = $tpl.GetElementsByTagName('text'); "
        "$nodes.Item(0).AppendChild($tpl.CreateTextNode($env:SF_TOAST_TITLE)) > $null; "
        "$nodes.Item(1).AppendChild($tpl.CreateTextNode($env:SF_TOAST_BODY)) > $null; "
        "$toast = [Windows.UI.Notifications.ToastNotification]::new($tpl); "
        "[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('SignForge').Show($toast)"
    )
    env = os.environ.copy()
    env["SF_TOAST_TITLE"] = safe_title
    env["SF_TOAST_BODY"] = safe_body
    try:
        subprocess.Popen(
            ["powershell", "-NoProfile", "-Command", ps],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env=env,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
    except Exception:
        pass


class AutoRefreshDaemon:
    """7-Day Renewal Shield: monitors USB/Wi-Fi devices and re-signs apps before Apple's 7-day expiry."""

    def __init__(self) -> None:
        self._task: asyncio.Task[None] | None = None
        self._running = False
        self.last_scan_at: str | None = None
        self.last_scan_summary: str = "Idle"
        self._alerted_ids: set[str] = set()
        self._failure_backoff: dict[str, float] = {}
        self._scan_lock = asyncio.Lock()

    @property
    def is_running(self) -> bool:
        return bool(self._running and self._task is not None and not self._task.done())

    def start(self) -> None:
        try:
            db.recover_interrupted_state()
        except Exception:
            pass
        if self._task is None or self._task.done():
            self._running = True
            self._task = asyncio.create_task(self._loop())

    async def stop(self) -> None:
        self._running = False
        if self._task and not self._task.done():
            self._task.cancel()
            try:
                await self._task
            except asyncio.CancelledError:
                pass

    async def _loop(self) -> None:
        while self._running:
            interval = 60
            try:
                settings = db.get_settings()
                interval = max(20, min(86400, int(settings.get("check_interval_seconds", 60))))
                if settings.get("auto_refresh_enabled", True):
                    await self.scan_and_refresh_due(trigger_auto=True)
            except Exception as exc:
                self.last_scan_summary = f"Scan warning: {exc}"
            await asyncio.sleep(interval)

    async def scan_and_refresh_due(self, trigger_auto: bool = True, manual: bool = False) -> dict[str, Any]:
        async with self._scan_lock:
            return await self._scan_and_refresh_due_locked(trigger_auto=trigger_auto, manual=manual)

    async def _scan_and_refresh_due_locked(self, trigger_auto: bool = True, manual: bool = False) -> dict[str, Any]:
        settings = db.get_settings()
        try:
            threshold_hours = max(1, min(168, int(settings.get("refresh_threshold_hours", 48))))
        except (TypeError, ValueError):
            threshold_hours = 48
        try:
            low_alert_hours = max(1, min(168, int(settings.get("notify_low_expiry_hours", 24))))
        except (TypeError, ValueError):
            low_alert_hours = 24
        notify_enabled = bool(settings.get("notify_on_refresh", True))
        wifi_allowed = bool(settings.get("wifi_silent_refresh", True))

        tracked = db.list_tracked_apps()
        refreshed_jobs: list[str] = []
        due_unreachable: list[str] = []
        now_mono = time.monotonic()

        # On automatic background ticks, avoid waking Wi-Fi iPhones if zero Apple ID apps are due!
        due_apple_ids = False
        for app in tracked:
            if app.get("last_refresh_status") == "refreshing":
                continue
            if app.get("signing_mode") != "apple_id" or not app.get("auto_refresh"):
                continue
            st = compute_expiry_stats(app.get("expires_at"), signed_at_iso=app.get("signed_at"))
            if st["remaining_hours"] is None:
                continue
            if st["remaining_hours"] <= int(app.get("refresh_threshold_hours") or threshold_hours):
                if not manual and app.get("last_refresh_status") == "error":
                    until = self._failure_backoff.get(app["id"])
                    if until is not None and now_mono < until:
                        continue
                due_apple_ids = True
                break

        if manual or (trigger_auto and due_apple_ids):
            connected = await list_devices()
        else:
            connected = []
        connected_by_udid = {
            norm_udid(d["udid"]): d
            for d in connected
            if d.get("paired") and (wifi_allowed or d.get("connection_type") == "USB")
        }

        for app in tracked:
            # Skip apps already being refreshed
            if app.get("last_refresh_status") == "refreshing":
                continue

            stats = compute_expiry_stats(app.get("expires_at"), signed_at_iso=app.get("signed_at"))
            rem_h = stats["remaining_hours"]
            if rem_h is None:
                continue

            app_threshold = int(app.get("refresh_threshold_hours") or threshold_hours)
            is_due = rem_h <= app_threshold

            if not is_due:
                self._alerted_ids.discard(app["id"])
                self._failure_backoff.pop(app["id"], None)
                continue

            # Backoff automatic retries after failure so we never spam Apple every 60s
            if not manual and app.get("last_refresh_status") == "error":
                until = self._failure_backoff.get(app["id"])
                if until is None:
                    self._failure_backoff[app["id"]] = now_mono + _FAILURE_BACKOFF_SECONDS
                    continue
                if now_mono < until:
                    continue

            # Static .p12/.mobileprovision certificates cannot be silently extended; warn once instead of looping!
            if app.get("signing_mode") != "apple_id":
                if rem_h <= low_alert_hours and app["id"] not in self._alerted_ids:
                    self._alerted_ids.add(app["id"])
                    if notify_enabled:
                        send_windows_toast(
                            "SignForge Certificate Alert",
                            f"{app['display_name']} certificate expires in {int(rem_h)}h. Import a fresh profile in Accounts & Certs.",
                        )
                continue

            if is_due and app.get("auto_refresh") and trigger_auto:
                app_norm_udid = norm_udid(app["device_udid"])
                ipa_vault_path = app.get("ipa_vault_path")
                if not ipa_vault_path or not Path(ipa_vault_path).is_file():
                    db.update_tracked_app_fields(
                        app["id"],
                        {
                            "auto_refresh": False,
                            "last_refresh_status": "error",
                            "last_error": "Cached source IPA is missing from local vault — reinstall via Workbench to re-enable auto-refresh.",
                        },
                    )
                    continue

                if app_norm_udid in connected_by_udid:
                    job = await self.refresh_single_app(app["id"])
                    if job:
                        refreshed_jobs.append(job["id"])
                        self._alerted_ids.discard(app["id"])
                        if notify_enabled:
                            send_windows_toast(
                                "SignForge 7-Day Shield",
                                f"Auto-refresh started for {app['display_name']} ({connected_by_udid[app_norm_udid]['connection_type']})",
                            )
                elif rem_h <= low_alert_hours and app["id"] not in self._alerted_ids:
                    due_unreachable.append(app["display_name"])
                    self._alerted_ids.add(app["id"])
                    if notify_enabled:
                        send_windows_toast(
                            "SignForge Renewal Alert",
                            f"{app['display_name']} expires in {int(rem_h)}h. Connect your iPhone via Wi-Fi or USB.",
                        )

        self.last_scan_at = utc_now_iso()
        self.last_scan_summary = (
            f"Scanned {len(tracked)} tracked apps, {len(connected_by_udid)} reachable devices, "
            f"{len(refreshed_jobs)} auto-refreshes triggered"
        )
        await event_bus.publish(
            "shield_scan",
            {
                "last_scan_at": self.last_scan_at,
                "summary": self.last_scan_summary,
                "connected_devices": len(connected_by_udid),
                "refreshed_jobs": refreshed_jobs,
            },
        )
        return {
            "last_scan_at": self.last_scan_at,
            "connected_devices": len(connected_by_udid),
            "refreshed_jobs": refreshed_jobs,
            "due_unreachable": due_unreachable,
        }

    async def refresh_single_app(self, app_id: str) -> dict[str, Any] | None:
        # Atomically claim the app so concurrent background & manual refresh triggers never launch duplicate jobs
        app = db.claim_app_for_refresh(app_id)
        if not app:
            return None
        ipa_path = app.get("ipa_vault_path")
        if not ipa_path or not Path(ipa_path).is_file():
            db.update_tracked_app_fields(
                app_id,
                {"last_refresh_status": "error", "last_error": "Cached IPA missing in vault"},
            )
            return None

        self._failure_backoff.pop(app_id, None)
        try:
            return await pipeline.start_sideload_job(
                {
                    "tracked_app_id": app_id,
                    "ipa_path": ipa_path,
                    "device_udid": app["device_udid"],
                    "device_name": app.get("device_name") or "iPhone",
                    "signing_mode": app["signing_mode"],
                    "account_id": app.get("account_id"),
                    "cert_id": app.get("cert_id"),
                    "patch_options": app.get("patch_options") or {},
                    "auto_refresh": app.get("auto_refresh", True),
                }
            )
        except Exception as exc:
            db.update_tracked_app_fields(
                app_id,
                {"last_refresh_status": "error", "last_error": str(exc)},
            )
            raise

    async def get_unified_shield_view(self) -> dict[str, Any]:
        """Merge SignForge tracked apps with live on-device sideloaded apps from misagent."""
        tracked = db.list_tracked_apps()
        connected = await list_devices()
        paired_norms = {norm_udid(d["udid"]) for d in connected if d.get("paired")}

        merged: list[dict[str, Any]] = []
        seen_keys: set[tuple[str, str]] = set()

        for app in tracked:
            stats = compute_expiry_stats(app.get("expires_at"), signed_at_iso=app.get("signed_at"))
            app_norm = norm_udid(app["device_udid"])
            seen_keys.add((app_norm, str(app["bundle_id"]).lower()))
            merged.append(
                {
                    **app,
                    "source": "signforge",
                    "device_online": app_norm in paired_norms,
                    **stats,
                }
            )

        # Also inspect connected iPhones so apps signed by Sideloadly/AltStore appear on the Shield radar too!
        for dev in connected:
            if not dev.get("paired"):
                continue
            dev_norm = norm_udid(dev["udid"])
            try:
                dev_info = await get_installed_apps_and_profiles(dev["udid"])
                for dapp in dev_info["apps"]:
                    if not dapp.get("is_sideloaded"):
                        continue
                    dapp_bid_low = str(dapp["bundle_id"]).lower()
                    key = (dev_norm, dapp_bid_low)
                    if key in seen_keys:
                        for item in merged:
                            if norm_udid(item["device_udid"]) == dev_norm and str(item["bundle_id"]).lower() == dapp_bid_low:
                                if not item.get("icon_b64") and dapp.get("icon_b64"):
                                    item["icon_b64"] = dapp["icon_b64"]
                                live_exp = dapp.get("expiration_date")
                                if live_exp:
                                    # Persist fresher Zero-PC mobile renewal expiry back into SQLite
                                    # so PC auto-refresh won't unnecessarily re-sign an already-renewed app!
                                    try:
                                        live_dt = datetime.fromisoformat(live_exp.replace("Z", "+00:00"))
                                        if live_dt.tzinfo is None:
                                            live_dt = live_dt.replace(tzinfo=timezone.utc)
                                        old_iso = item.get("expires_at")
                                        old_dt = (
                                            datetime.fromisoformat(old_iso.replace("Z", "+00:00"))
                                            if old_iso
                                            else None
                                        )
                                        if old_dt is not None and old_dt.tzinfo is None:
                                            old_dt = old_dt.replace(tzinfo=timezone.utc)
                                        if old_dt is None or live_dt > old_dt:
                                            patch_fields: dict[str, Any] = {
                                                "expires_at": live_exp,
                                            }
                                            # Never overwrite an active PC refresh in progress
                                            if item.get("last_refresh_status") != "refreshing":
                                                patch_fields["last_refresh_status"] = "active"
                                                patch_fields["last_error"] = None
                                                item["last_refresh_status"] = "active"
                                                item["last_error"] = None
                                            if dapp.get("creation_date"):
                                                patch_fields["signed_at"] = dapp["creation_date"]
                                            db.update_tracked_app_fields(item["id"], patch_fields)
                                    except (ValueError, TypeError):
                                        pass
                                    item["expires_at"] = live_exp
                                    item.update(
                                        compute_expiry_stats(
                                            live_exp,
                                            signed_at_iso=dapp.get("creation_date") or item.get("signed_at"),
                                            is_free_7day=dapp.get("is_free_7day"),
                                        )
                                    )
                        continue

                    stats = compute_expiry_stats(
                        dapp.get("expiration_date"),
                        signed_at_iso=dapp.get("creation_date"),
                        is_free_7day=dapp.get("is_free_7day"),
                    )
                    merged.append(
                        {
                            "id": f"live:{dev['udid']}:{dapp['bundle_id']}",
                            "device_udid": dev["udid"],
                            "device_name": dev["name"],
                            "bundle_id": dapp["bundle_id"],
                            "display_name": dapp["display_name"],
                            "version": dapp["version"],
                            "icon_b64": dapp.get("icon_b64"),
                            "signing_mode": "external",
                            "auto_refresh": False,
                            "refresh_threshold_hours": 48,
                            "signed_at": dapp.get("creation_date"),
                            "expires_at": dapp.get("expiration_date"),
                            "last_refresh_status": "detected_on_device",
                            "last_error": None,
                            "source": "device_live",
                            "device_online": True,
                            "team_name": dapp.get("team_name"),
                            "is_free_7day": dapp.get("is_free_7day"),
                            **stats,
                        }
                    )
            except Exception:
                continue

        merged.sort(key=lambda x: (x["remaining_seconds"] if x["remaining_seconds"] is not None else 10**9))

        accounts = db.list_accounts()
        total_app_ids_used = sum(int(a.get("app_ids_used") or 0) for a in accounts)
        total_app_ids_max = sum(int(a.get("app_ids_max") or 10) for a in accounts) if accounts else 10

        return {
            "daemon_running": self.is_running,
            "last_scan_at": self.last_scan_at,
            "last_scan_summary": self.last_scan_summary,
            "settings": db.get_settings(),
            "stats": {
                "active_sideloaded": len(merged),
                "expiring_soon": sum(1 for a in merged if a["health"] in ("warning", "expired")),
                "next_expiry_seconds": next(
                    (a["remaining_seconds"] for a in merged if a["remaining_seconds"] is not None),
                    None,
                ),
                "app_ids_used": total_app_ids_used,
                "app_ids_max": total_app_ids_max,
            },
            "apps": merged,
        }


shield_daemon = AutoRefreshDaemon()
