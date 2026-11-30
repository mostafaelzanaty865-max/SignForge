from __future__ import annotations

import asyncio
import plistlib
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

from pymobiledevice3 import lockdown, usbmux
from pymobiledevice3.remote.tunnel_service import (
    RemotePairingCompletedError,
    RemotePairingLockdownService,
)
from pymobiledevice3.services.diagnostics import DiagnosticsService
from pymobiledevice3.services.house_arrest import HouseArrestService
from pymobiledevice3.services.installation_proxy import InstallationProxyService
from pymobiledevice3.services.misagent import MisagentService

from .cert_manager import parse_mobileprovision
from .config import PAIRINGS_DIR, ensure_app_dirs

# Friendly marketing names for iPhones (iPhone 8 -> 17 series) and iPads (6th gen -> M4/M5)
_MODEL_MAP: dict[str, str] = {
    # iPhones
    "iPhone10,1": "iPhone 8",
    "iPhone10,4": "iPhone 8",
    "iPhone10,2": "iPhone 8 Plus",
    "iPhone10,5": "iPhone 8 Plus",
    "iPhone10,3": "iPhone X",
    "iPhone10,6": "iPhone X",
    "iPhone11,2": "iPhone XS",
    "iPhone11,4": "iPhone XS Max",
    "iPhone11,6": "iPhone XS Max",
    "iPhone11,8": "iPhone XR",
    "iPhone12,1": "iPhone 11",
    "iPhone12,3": "iPhone 11 Pro",
    "iPhone12,5": "iPhone 11 Pro Max",
    "iPhone12,8": "iPhone SE (2nd gen)",
    "iPhone13,1": "iPhone 12 mini",
    "iPhone13,2": "iPhone 12",
    "iPhone13,3": "iPhone 12 Pro",
    "iPhone13,4": "iPhone 12 Pro Max",
    "iPhone14,2": "iPhone 13 Pro",
    "iPhone14,3": "iPhone 13 Pro Max",
    "iPhone14,4": "iPhone 13 mini",
    "iPhone14,5": "iPhone 13",
    "iPhone14,6": "iPhone SE (3rd gen)",
    "iPhone14,7": "iPhone 14",
    "iPhone14,8": "iPhone 14 Plus",
    "iPhone15,2": "iPhone 14 Pro",
    "iPhone15,3": "iPhone 14 Pro Max",
    "iPhone15,4": "iPhone 15",
    "iPhone15,5": "iPhone 15 Plus",
    "iPhone16,1": "iPhone 15 Pro",
    "iPhone16,2": "iPhone 15 Pro Max",
    "iPhone17,1": "iPhone 16 Pro",
    "iPhone17,2": "iPhone 16 Pro Max",
    "iPhone17,3": "iPhone 16",
    "iPhone17,4": "iPhone 16 Plus",
    "iPhone17,5": "iPhone 16e",
    "iPhone18,1": "iPhone 17 Pro",
    "iPhone18,2": "iPhone 17 Pro Max",
    "iPhone18,3": "iPhone 17",
    "iPhone18,4": "iPhone 17 Air",
    # iPads
    "iPad7,5": "iPad (6th gen)",
    "iPad7,6": "iPad (6th gen)",
    "iPad7,11": "iPad (7th gen)",
    "iPad7,12": "iPad (7th gen)",
    "iPad11,1": "iPad mini (5th gen)",
    "iPad11,2": "iPad mini (5th gen)",
    "iPad11,3": "iPad Air (3rd gen)",
    "iPad11,4": "iPad Air (3rd gen)",
    "iPad11,6": "iPad (8th gen)",
    "iPad11,7": "iPad (8th gen)",
    "iPad12,1": "iPad (9th gen)",
    "iPad12,2": "iPad (9th gen)",
    "iPad13,1": "iPad Air (4th gen)",
    "iPad13,2": "iPad Air (4th gen)",
    "iPad13,4": "iPad Pro 11-inch (M1)",
    "iPad13,5": "iPad Pro 11-inch (M1)",
    "iPad13,6": "iPad Pro 11-inch (M1)",
    "iPad13,7": "iPad Pro 11-inch (M1)",
    "iPad13,8": "iPad Pro 12.9-inch (M1)",
    "iPad13,9": "iPad Pro 12.9-inch (M1)",
    "iPad13,10": "iPad Pro 12.9-inch (M1)",
    "iPad13,11": "iPad Pro 12.9-inch (M1)",
    "iPad13,16": "iPad Air (M1)",
    "iPad13,17": "iPad Air (M1)",
    "iPad13,18": "iPad (10th gen)",
    "iPad13,19": "iPad (10th gen)",
    "iPad14,1": "iPad mini (6th gen)",
    "iPad14,2": "iPad mini (6th gen)",
    "iPad14,3": "iPad Pro 11-inch (M2)",
    "iPad14,4": "iPad Pro 11-inch (M2)",
    "iPad14,5": "iPad Pro 12.9-inch (M2)",
    "iPad14,6": "iPad Pro 12.9-inch (M2)",
    "iPad14,8": "iPad Air 11-inch (M2)",
    "iPad14,9": "iPad Air 11-inch (M2)",
    "iPad14,10": "iPad Air 13-inch (M2)",
    "iPad14,11": "iPad Air 13-inch (M2)",
    "iPad15,3": "iPad Air 11-inch (M3)",
    "iPad15,4": "iPad Air 11-inch (M3)",
    "iPad15,5": "iPad Air 13-inch (M3)",
    "iPad15,6": "iPad Air 13-inch (M3)",
    "iPad15,7": "iPad (A16)",
    "iPad15,8": "iPad (A16)",
    "iPad16,1": "iPad mini (A17 Pro)",
    "iPad16,2": "iPad mini (A17 Pro)",
    "iPad16,3": "iPad Pro 11-inch (M4)",
    "iPad16,4": "iPad Pro 11-inch (M4)",
    "iPad16,5": "iPad Pro 13-inch (M4)",
    "iPad16,6": "iPad Pro 13-inch (M4)",
}


def friendly_model_name(product_type: str | None) -> str:
    if not product_type:
        return "iPhone"
    return _MODEL_MAP.get(product_type, product_type)


async def _connect_lockdown(
    udid: str | None = None,
    connection_type: str | None = None,
    *,
    autopair: bool = False,
    timeout: float = 8.0,
):
    return await asyncio.wait_for(
        lockdown.create_using_usbmux(
            serial=udid,
            autopair=autopair,
            connection_type=connection_type,
        ),
        timeout=timeout,
    )


async def pair_device(udid: str) -> dict[str, Any]:
    """Explicitly trigger iOS 'Trust This Computer' pairing over USB/Wi-Fi."""
    async with await _connect_lockdown(udid, autopair=True, timeout=25.0) as client:
        paired = bool(getattr(client, "paired", False))
        if not paired:
            await asyncio.wait_for(client.pair(), timeout=20.0)
            paired = bool(getattr(client, "paired", True))
        name = str(await asyncio.wait_for(client.get_value(key="DeviceName"), timeout=5.0) or "iPhone")
        canonical_udid = str(getattr(client, "udid", None) or udid)
        return {"ok": paired, "paired": paired, "udid": canonical_udid, "name": name}


async def _probe_single_device(serial: str, conn_type: str) -> dict[str, Any]:
    info: dict[str, Any] = {
        "udid": serial,
        "connection_type": conn_type,
        "name": "iPhone",
        "product_type": "",
        "model_name": "iPhone",
        "ios_version": "",
        "build_version": "",
        "battery_level": None,
        "battery_charging": None,
        "wifi_sync_enabled": False,
        "developer_mode_enabled": None,
        "paired": False,
        "error": None,
    }
    try:
        async with await _connect_lockdown(serial, conn_type) as client:
            is_paired = bool(getattr(client, "paired", False))
            info["paired"] = is_paired
            all_vals = await asyncio.wait_for(client.get_value(), timeout=5.0)
            if isinstance(all_vals, dict):
                info["udid"] = str(all_vals.get("UniqueDeviceID") or getattr(client, "udid", None) or serial)
                info["name"] = str(all_vals.get("DeviceName", "iPhone"))
                ptype = str(all_vals.get("ProductType", ""))
                info["product_type"] = ptype
                info["model_name"] = friendly_model_name(ptype)
                info["ios_version"] = str(all_vals.get("ProductVersion", ""))
                info["build_version"] = str(all_vals.get("BuildVersion", ""))

            if not is_paired:
                info["error"] = "Device not trusted yet. Unlock your iPhone and tap 'Trust This Computer'."
                return info

            try:
                info["wifi_sync_enabled"] = bool(
                    await asyncio.wait_for(client.get_enable_wifi_connections(), timeout=3.0)
                )
            except Exception:
                pass

            try:
                info["developer_mode_enabled"] = bool(
                    await asyncio.wait_for(client.get_developer_mode_status(), timeout=3.0)
                )
            except Exception:
                pass

            try:
                async with DiagnosticsService(client) as diag:
                    batt = await asyncio.wait_for(diag.get_battery(), timeout=3.0)
                    if isinstance(batt, dict):
                        lvl = batt.get("CurrentCapacity", batt.get("BatteryCurrentCapacity"))
                        chg = batt.get("IsCharging", batt.get("BatteryIsCharging"))
                        if lvl is not None:
                            info["battery_level"] = int(lvl)
                        if chg is not None:
                            info["battery_charging"] = bool(chg)
            except Exception:
                pass

            if info["battery_level"] is None:
                try:
                    batt_vals = await asyncio.wait_for(
                        client.get_value(domain="com.apple.mobile.battery"), timeout=3.0
                    )
                    if isinstance(batt_vals, dict):
                        if batt_vals.get("BatteryCurrentCapacity") is not None:
                            info["battery_level"] = int(batt_vals["BatteryCurrentCapacity"])
                        if batt_vals.get("BatteryIsCharging") is not None:
                            info["battery_charging"] = bool(batt_vals["BatteryIsCharging"])
                except Exception:
                    pass
    except Exception as exc:
        info["error"] = str(exc)

    return info


async def list_devices() -> list[dict[str, Any]]:
    """Discover all USB and Wi-Fi iOS devices currently visible to usbmuxd in parallel."""
    try:
        mux_devices = await asyncio.wait_for(usbmux.list_devices(), timeout=4.0)
    except Exception:
        return []

    # Deduplicate by normalized dashless serial (A12+ USB vs Wi-Fi can differ by hyphen), preferring USB
    by_norm_serial: dict[str, Any] = {}
    for dev in mux_devices:
        serial = getattr(dev, "serial", "")
        norm = serial.replace("-", "").upper()
        conn = getattr(dev, "connection_type", "USB")
        if norm not in by_norm_serial or conn == "USB":
            by_norm_serial[norm] = dev

    if not by_norm_serial:
        return []

    async def _bounded_probe(dev: Any) -> dict[str, Any]:
        serial = getattr(dev, "serial", "")
        conn = getattr(dev, "connection_type", "USB")
        try:
            return await asyncio.wait_for(_probe_single_device(serial, conn), timeout=12.0)
        except Exception as exc:
            return {
                "udid": serial,
                "connection_type": conn,
                "name": "iPhone",
                "product_type": "",
                "model_name": "iPhone",
                "ios_version": "",
                "build_version": "",
                "battery_level": None,
                "battery_charging": None,
                "wifi_sync_enabled": False,
                "developer_mode_enabled": None,
                "paired": False,
                "error": str(exc) or "Device probe timed out",
            }

    results = list(await asyncio.gather(*(_bounded_probe(dev) for dev in by_norm_serial.values())))
    results.sort(key=lambda d: (0 if d["connection_type"] == "USB" else 1, d["name"].lower()))
    return results


async def enable_wifi_sync(udid: str, enabled: bool = True) -> bool:
    async with await _connect_lockdown(udid) as client:
        await client.set_enable_wifi_connections(enabled)
        if enabled:
            try:
                await client.set_value(
                    True,
                    domain="com.apple.mobile.wireless_lockdown",
                    key="EnableWifiDebugging",
                )
            except Exception:
                pass
        return bool(await client.get_enable_wifi_connections())


async def get_installed_apps_and_profiles(udid: str) -> dict[str, Any]:
    """Return user apps on the device merged with real provisioning profile expirations from misagent."""
    async with await _connect_lockdown(udid) as client:
        apps_raw: dict[str, dict[str, Any]] = {}
        async with InstallationProxyService(client) as installer:
            apps_raw = await asyncio.wait_for(
                installer.get_apps(application_type="User"), timeout=15.0
            )

        profiles_parsed: list[dict[str, Any]] = []
        try:
            async with MisagentService(client) as mis:
                raw_profiles = await asyncio.wait_for(mis.copy_all(), timeout=15.0)
                for prof in raw_profiles:
                    try:
                        parsed = parse_mobileprovision(prof.buf)
                        profiles_parsed.append(parsed)
                    except Exception:
                        continue
        except Exception:
            pass

    # Index profiles by exact bundle id and wildcard pattern
    exact_profiles: dict[str, dict[str, Any]] = {}
    wildcard_profiles: list[dict[str, Any]] = []
    for p in profiles_parsed:
        pat = p.get("bundle_id_pattern") or ""
        if "*" in pat:
            wildcard_profiles.append(p)
        elif pat:
            prev = exact_profiles.get(pat)
            if not prev or (p.get("remaining_seconds", 0) > prev.get("remaining_seconds", 0)):
                exact_profiles[pat] = p

    apps_list: list[dict[str, Any]] = []
    for bundle_id, meta in apps_raw.items():
        signer = meta.get("SignerIdentity") or ""
        is_app_store = "Apple iPhone OS Application Signing" in signer
        is_dev_signer = (not is_app_store) and (
            "Apple Development" in signer
            or "iPhone Developer" in signer
            or "Apple Distribution" in signer
            or "iPhone Distribution" in signer
        )

        matched_profile = exact_profiles.get(bundle_id)
        if not matched_profile and is_dev_signer:
            app_team = str((meta.get("Entitlements") or {}).get("com.apple.developer.team-identifier") or "")
            for wp in wildcard_profiles:
                prefix = (wp.get("bundle_id_pattern") or "").replace("*", "")
                if (not prefix or bundle_id.startswith(prefix)) and (
                    not app_team or not wp.get("team_id") or wp.get("team_id") == app_team
                ):
                    matched_profile = wp
                    break

        is_sideloaded = (not is_app_store) and (bool(matched_profile) or is_dev_signer)

        apps_list.append(
            {
                "bundle_id": bundle_id,
                "display_name": str(
                    meta.get("CFBundleDisplayName")
                    or meta.get("CFBundleName")
                    or bundle_id.split(".")[-1]
                ),
                "version": str(meta.get("CFBundleShortVersionString") or meta.get("CFBundleVersion") or ""),
                "signer_identity": signer,
                "is_sideloaded": is_sideloaded,
                "profile_name": matched_profile.get("name") if matched_profile else None,
                "team_id": matched_profile.get("team_id") if matched_profile else None,
                "team_name": matched_profile.get("team_name") if matched_profile else None,
                "creation_date": matched_profile.get("creation_date") if matched_profile else None,
                "expiration_date": matched_profile.get("expiration_date") if matched_profile else None,
                "remaining_seconds": matched_profile.get("remaining_seconds") if matched_profile else None,
                "days_remaining": matched_profile.get("days_remaining") if matched_profile else None,
                "is_free_7day": matched_profile.get("is_free_7day") if matched_profile else None,
                "is_expired": matched_profile.get("is_expired") if matched_profile else None,
            }
        )

    # Sort sideloaded first (soonest expiry first), then App Store apps alphabetically
    apps_list.sort(
        key=lambda a: (
            0 if a["is_sideloaded"] else 1,
            a["remaining_seconds"] if a["remaining_seconds"] is not None else 10**9,
            a["display_name"].lower(),
        )
    )

    return {
        "udid": udid,
        "total_user_apps": len(apps_list),
        "sideloaded_count": sum(1 for a in apps_list if a["is_sideloaded"]),
        "profiles_count": len(profiles_parsed),
        "apps": apps_list,
        "profiles": profiles_parsed,
    }


async def install_signed_ipa(
    udid: str,
    signed_ipa_path: str | Path,
    progress_cb: Callable[[int], Any] | None = None,
) -> None:
    """Install a signed .ipa package onto the connected iOS device over USB or Wi-Fi."""
    ipa_file = Path(signed_ipa_path)
    # Scale timeout smoothly for huge game IPAs (minimum 10 min, up to 30 min)
    size_mb = ipa_file.stat().st_size / (1024 * 1024) if ipa_file.is_file() else 0
    timeout_s = max(600.0, min(1800.0, 300.0 + size_mb * 1.5))
    async with await _connect_lockdown(udid) as client:
        async with InstallationProxyService(client) as installer:
            def _handler(pct: int) -> None:
                if progress_cb:
                    progress_cb(int(pct))

            await asyncio.wait_for(
                installer.install_from_local(
                    str(ipa_file),
                    cmd="Install",
                    handler=_handler,
                ),
                timeout=timeout_s,
            )


async def uninstall_app(udid: str, bundle_id: str) -> None:
    async with await _connect_lockdown(udid) as client:
        async with InstallationProxyService(client) as installer:
            await asyncio.wait_for(installer.uninstall(bundle_id), timeout=60.0)


async def export_pairing_file(udid: str, out_dir: Path | None = None) -> dict[str, Any]:
    """
    Export a combined Lockdown + iOS 17.4-27 RemotePairing (.mobiledevicepairing) file for
    SideStore/LiveContainer and enable EnableWifiDebugging (matching iloader/idevice_pair).
    """
    ensure_app_dirs()
    target_dir = out_dir or PAIRINGS_DIR
    target_dir.mkdir(parents=True, exist_ok=True)

    async with await _connect_lockdown(udid) as client:
        pair_record = getattr(client, "pair_record", None)
        if not pair_record:
            await client.fetch_pair_record()
            pair_record = getattr(client, "pair_record", None)
        if not isinstance(pair_record, dict) or not pair_record:
            raise RuntimeError(
                "Could not read pairing record from device. Unlock the iPhone and trust this PC first."
            )

        # Enable BOTH Wi-Fi Connections and EnableWifiDebugging (required by SideStore / LocalDevVPN on iOS 17-27)
        try:
            await client.set_enable_wifi_connections(True)
        except Exception:
            pass
        try:
            await client.set_value(
                True,
                domain="com.apple.mobile.wireless_lockdown",
                key="EnableWifiDebugging",
            )
        except Exception:
            pass

        device_name = str(await client.get_value(key="DeviceName") or "iPhone")
        wifi_mac = await client.get_value(key="WiFiAddress")

        canonical_udid = str(getattr(client, "udid", None) or udid)
        exported = dict(pair_record)
        exported["UDID"] = canonical_udid
        if wifi_mac and "WiFiMACAddress" not in exported:
            exported["WiFiMACAddress"] = wifi_mac

        # Generate/verify promptless iOS 17.4-27 RemotePairing (RPPairing) credentials over USB lockdown
        has_rppairing = False
        try:
            rp = await RemotePairingLockdownService.create(client)
            try:
                try:
                    await asyncio.wait_for(rp.connect(autopair=True), timeout=15.0)
                except RemotePairingCompletedError:
                    pass

                # CRITICAL: On subsequent exports, pymobiledevice3 validates against the cached pair_record
                # on disk without updating rp.ed25519_private_key. Always prefer the persisted pair_record keys!
                cached_rp: dict[str, Any] = {}
                if isinstance(getattr(rp, "pair_record", None), dict) and rp.pair_record:
                    cached_rp = dict(rp.pair_record)
                elif getattr(rp, "pair_record_path", None) and Path(rp.pair_record_path).is_file():
                    cached_rp = plistlib.loads(Path(rp.pair_record_path).read_bytes())

                pub_key = cached_rp.get("public_key") or rp.ed25519_private_key.public_key().public_bytes_raw()
                priv_key = cached_rp.get("private_key") or rp.ed25519_private_key.private_bytes_raw()
                host_ident = cached_rp.get("host_identifier") or cached_rp.get("identifier") or rp.identifier
                alt_irk = cached_rp.get("peer_alt_irk") or cached_rp.get("alt_irk") or rp.peer_alt_irk

                exported["public_key"] = pub_key
                exported["private_key"] = priv_key
                exported["identifier"] = host_ident
                if alt_irk:
                    exported["alt_irk"] = alt_irk
                has_rppairing = True
            finally:
                await rp.close()
        except Exception:
            # Older iOS (<17.4) or wireless-only connection falls back to standard Lockdown pairing
            pass

        safe_udid = canonical_udid.replace("-", "")[:12]
        ts = datetime.now(timezone.utc).strftime("%Y%m%d")
        filename = f"SignForge_{safe_udid}_{ts}.mobiledevicepairing"
        out_path = target_dir / filename
        out_path.write_bytes(plistlib.dumps(exported, fmt=plistlib.FMT_XML))

        return {
            "udid": canonical_udid,
            "device_name": device_name,
            "file_name": filename,
            "file_path": str(out_path.resolve()),
            "size_bytes": out_path.stat().st_size,
            "has_rppairing": has_rppairing,
            "keys": sorted(exported.keys()),
        }


async def push_file_to_app_documents(
    udid: str,
    bundle_id: str,
    local_file_path: str | Path,
    remote_filename: str | None = None,
) -> str:
    """Push a local file directly into an installed iOS app's Documents/ folder (supports nested subpaths)."""
    src = Path(local_file_path)
    data = await asyncio.to_thread(src.read_bytes)
    rel = (remote_filename or src.name).lstrip("/")
    remote_path = f"/Documents/{rel}"
    parent_dir = str(Path(remote_path).parent).replace("\\", "/")
    async with await _connect_lockdown(udid) as client:
        async with await HouseArrestService.create(client, bundle_id, documents_only=True) as ha:
            if parent_dir and parent_dir != "/Documents":
                await asyncio.wait_for(ha.makedirs(parent_dir), timeout=20.0)
            await asyncio.wait_for(ha.set_file_contents(remote_path, data), timeout=30.0)
            return remote_path
