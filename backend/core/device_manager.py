from __future__ import annotations

import asyncio
import base64
from contextlib import asynccontextmanager
import ipaddress
import os
import plistlib
import posixpath
import re
import select
import socket
import struct
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, AsyncIterator, Callable

from pymobiledevice3 import lockdown, usbmux
from pymobiledevice3.exceptions import AppInstallError, DeviceNotFoundError
from pymobiledevice3.remote.tunnel_service import (
    RemotePairingCompletedError,
    RemotePairingLockdownService,
)
from pymobiledevice3.services.afc import AfcService
from pymobiledevice3.services.diagnostics import DiagnosticsService
from pymobiledevice3.services.house_arrest import HouseArrestService
from pymobiledevice3.services.installation_proxy import InstallationProxyService
from pymobiledevice3.services.misagent import MisagentService
from pymobiledevice3.services.springboard import SpringBoardServicesService

from .cert_manager import parse_mobileprovision
from .config import APP_DATA_DIR, PAIRINGS_DIR, ensure_app_dirs
from .vault import protect_secret, unprotect_secret

_LOCKDOWN_CACHE_DIR = APP_DATA_DIR / "lockdown_cache"
# norm_udid -> (ip_address, canonical_udid, pair_record_dict)
_WIFI_DEVICE_MAP: dict[str, tuple[str, str, dict[str, Any]]] = {}
# Active Wi-Fi transfer refcount guards: iOS drops ALL services for a HostID if any second
# TcpLockdownClient opens & closes a heartbeat while an install/upload is running!
_ACTIVE_WIFI_OPS: dict[str, int] = {}
_DEVICE_IO_LOCKS: dict[str, asyncio.Lock] = {}
_ACTIVE_USB_NORMS: set[str] = set()
_LAST_DEVICE_INFO: dict[str, dict[str, Any]] = {}
_LAST_APPS_CACHE: dict[str, tuple[float, dict[str, Any]]] = {}
# (norm_udid, bundle_id) -> data_uri (bounded LRU up to 256 entries)
_SPRINGBOARD_ICON_CACHE: dict[tuple[str, str], str] = {}
_SPRINGBOARD_ICON_MISS: dict[tuple[str, str], float] = {}
_SPRINGBOARD_ICON_CACHE_MAX = 256
_SPRINGBOARD_ICON_MISS_TTL = 600.0
_LAST_WIFI_SCAN: tuple[float, list[dict[str, Any]]] = (0.0, [])
_WIFI_SCAN_TTL_SECONDS = 10.0
_WIFI_APPS_TTL_SECONDS = 45.0
_MAC_HINT_RE = re.compile(rb"([0-9a-fA-F]{2}(?::[0-9a-fA-F]{2}){5})@")

# Friendly marketing names for iPhones (iPhone 6s -> 17 series), iPod touch, and iPads (5th gen -> M5)
_MODEL_MAP: dict[str, str] = {
    # iPhones & iPod touch (iOS 14 -> iOS 27)
    "iPhone8,1": "iPhone 6s",
    "iPhone8,2": "iPhone 6s Plus",
    "iPhone8,4": "iPhone SE (1st gen)",
    "iPhone9,1": "iPhone 7",
    "iPhone9,3": "iPhone 7",
    "iPhone9,2": "iPhone 7 Plus",
    "iPhone9,4": "iPhone 7 Plus",
    "iPod9,1": "iPod touch (7th gen)",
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
    "iPhone18,4": "iPhone Air",
    "iPhone18,5": "iPhone 17e",
    # iPads (iPadOS 14 -> iPadOS 27)
    "iPad5,1": "iPad mini 4",
    "iPad5,2": "iPad mini 4",
    "iPad5,3": "iPad Air 2",
    "iPad5,4": "iPad Air 2",
    "iPad6,3": "iPad Pro 9.7-inch",
    "iPad6,4": "iPad Pro 9.7-inch",
    "iPad6,7": "iPad Pro 12.9-inch (1st gen)",
    "iPad6,8": "iPad Pro 12.9-inch (1st gen)",
    "iPad6,11": "iPad (5th gen)",
    "iPad6,12": "iPad (5th gen)",
    "iPad7,1": "iPad Pro 12.9-inch (2nd gen)",
    "iPad7,2": "iPad Pro 12.9-inch (2nd gen)",
    "iPad7,3": "iPad Pro 10.5-inch",
    "iPad7,4": "iPad Pro 10.5-inch",
    "iPad7,5": "iPad (6th gen)",
    "iPad7,6": "iPad (6th gen)",
    "iPad7,11": "iPad (7th gen)",
    "iPad7,12": "iPad (7th gen)",
    "iPad8,1": "iPad Pro 11-inch (1st gen)",
    "iPad8,2": "iPad Pro 11-inch (1st gen)",
    "iPad8,3": "iPad Pro 11-inch (1st gen)",
    "iPad8,4": "iPad Pro 11-inch (1st gen)",
    "iPad8,5": "iPad Pro 12.9-inch (3rd gen)",
    "iPad8,6": "iPad Pro 12.9-inch (3rd gen)",
    "iPad8,7": "iPad Pro 12.9-inch (3rd gen)",
    "iPad8,8": "iPad Pro 12.9-inch (3rd gen)",
    "iPad8,9": "iPad Pro 11-inch (2nd gen)",
    "iPad8,10": "iPad Pro 11-inch (2nd gen)",
    "iPad8,11": "iPad Pro 12.9-inch (4th gen)",
    "iPad8,12": "iPad Pro 12.9-inch (4th gen)",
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
    "iPad16,8": "iPad Air 11-inch (M4)",
    "iPad16,9": "iPad Air 11-inch (M4)",
    "iPad16,10": "iPad Air 13-inch (M4)",
    "iPad16,11": "iPad Air 13-inch (M4)",
    "iPad17,1": "iPad Pro 11-inch (M5)",
    "iPad17,2": "iPad Pro 11-inch (M5)",
    "iPad17,3": "iPad Pro 13-inch (M5)",
    "iPad17,4": "iPad Pro 13-inch (M5)",
}


def friendly_model_name(product_type: str | None) -> str:
    if not product_type:
        return "iPhone"
    hit = _MODEL_MAP.get(product_type)
    if hit:
        return hit
    try:
        from pymobiledevice3.irecv_devices import IRECV_DEVICES

        for dev in IRECV_DEVICES:
            if getattr(dev, "product_type", None) == product_type and getattr(dev, "display_name", None):
                cleaned = re.sub(r"\s*\((?:Wi-?Fi|Cellular|Global|GSM|CDMA)[^)]*\)", "", str(dev.display_name)).strip()
                if cleaned:
                    return cleaned
    except Exception:
        pass
    return product_type


def _norm_udid(udid: str | None) -> str:
    return (udid or "").replace("-", "").strip().upper()


norm_udid = _norm_udid


def canonical_udid(udid: str | None) -> str:
    """Format A12+ 24-hex UDIDs as Apple Portal 'XXXXXXXX-XXXXXXXXXXXXXXXX' and legacy 40-hex UDIDs lowercase."""
    raw = (udid or "").strip()
    if not raw:
        return ""
    stripped = raw.replace("-", "")
    if re.fullmatch(r"[0-9A-Fa-f]{24}", stripped):
        upper = stripped.upper()
        return f"{upper[:8]}-{upper[8:]}"
    if re.fullmatch(r"[0-9A-Fa-f]{40}", stripped):
        return stripped.lower()
    return raw


def _parse_ios_version_tuple(version_str: str | None) -> tuple[int, ...]:
    parts: list[int] = []
    for tok in str(version_str or "").strip().split("."):
        m = re.match(r"(\d+)", tok)
        if m:
            parts.append(int(m.group(1)))
        else:
            break
    return tuple(parts)


def _get_device_io_lock(udid: str) -> asyncio.Lock:
    norm = _norm_udid(udid)
    lock = _DEVICE_IO_LOCKS.get(norm)
    if lock is None:
        lock = asyncio.Lock()
        _DEVICE_IO_LOCKS[norm] = lock
    return lock


def _is_wifi_op_active(norm: str) -> bool:
    return _ACTIVE_WIFI_OPS.get(norm, 0) > 0


@asynccontextmanager
async def _wifi_op_guard(udid: str) -> AsyncIterator[str]:
    """Serialize Lockdown service operations per device and refcount _ACTIVE_WIFI_OPS so heartbeats never collide."""
    norm = _norm_udid(udid)
    async with _get_device_io_lock(norm):
        _ACTIVE_WIFI_OPS[norm] = _ACTIVE_WIFI_OPS.get(norm, 0) + 1
        try:
            yield norm
        finally:
            remaining = _ACTIVE_WIFI_OPS.get(norm, 1) - 1
            if remaining <= 0:
                _ACTIVE_WIFI_OPS.pop(norm, None)
            else:
                _ACTIVE_WIFI_OPS[norm] = remaining


def _cache_pair_record(udid: str, pair_record: dict[str, Any] | None) -> None:
    """Persist a DPAPI-protected copy of a device's Lockdown pair record for direct Wi-Fi renewal."""
    if not udid or not isinstance(pair_record, dict) or not pair_record.get("HostID"):
        return
    try:
        _LOCKDOWN_CACHE_DIR.mkdir(parents=True, exist_ok=True)
        safe_name = re.sub(r"[^A-Za-z0-9_-]+", "", udid)
        if not safe_name:
            return
        payload = base64.b64encode(plistlib.dumps(pair_record, fmt=plistlib.FMT_XML)).decode("ascii")
        protected = protect_secret(payload)
        dest = _LOCKDOWN_CACHE_DIR / f"{safe_name}.dpapi"
        tmp = dest.with_suffix(".dpapi.tmp")
        tmp.write_text(protected, encoding="utf-8")
        os.replace(tmp, dest)
    except Exception:
        pass


def _load_known_pair_records_all() -> list[tuple[str, str, dict[str, Any], float]]:
    """
    Collect ALL distinct (norm_udid, HostID) iOS Lockdown pairing records from Windows Apple Lockdown,
    Store iTunes / Apple Devices, pymobiledevice3, and SignForge's DPAPI cache, sorted newest-first
    so re-pairing via iTunes / Apple Devices is never shadowed by a stale cache entry.
    Returns list of (norm_udid, canonical_udid, pair_record_dict, mtime).
    """
    by_key: dict[tuple[str, str], tuple[str, str, dict[str, Any], float]] = {}

    def _add_record(stem: str, pr: Any, mtime: float) -> None:
        if not isinstance(pr, dict):
            return
        host_id = str(pr.get("HostID") or "").strip()
        if not host_id or not pr.get("RootCertificate"):
            return
        canon = canonical_udid(str(pr.get("UDID") or stem).strip())
        norm = _norm_udid(canon)
        if not norm or norm == "SYSTEMCONFIGURATION":
            return
        key = (norm, host_id)
        prev = by_key.get(key)
        if prev is None or mtime >= prev[3]:
            by_key[key] = (norm, canon, pr, mtime)

    # 1. Official Windows Apple Lockdown directory (direct 64-bit iTunes / Apple Mobile Device Support)
    candidate_dirs: list[Path] = []
    program_data = Path(os.environ.get("ProgramData") or r"C:\ProgramData")
    candidate_dirs.append(program_data / "Apple" / "Lockdown")

    # 2. Microsoft Store iTunes / Apple Devices sandbox Lockdown folders
    local_app = Path(os.environ.get("LOCALAPPDATA") or "")
    packages_dir = local_app / "Packages"
    if packages_dir.is_dir():
        for pat in ("AppleInc.iTunes*", "AppleInc.AppleDevices*"):
            for pkg_dir in packages_dir.glob(pat):
                for rel in (
                    Path("LocalCache") / "Local" / "Apple Computer" / "Lockdown",
                    Path("LocalState") / "Lockdown",
                ):
                    candidate_dirs.append(pkg_dir / rel)

    # 3. pymobiledevice3 user cache
    candidate_dirs.append(Path.home() / ".pymobiledevice3")

    for folder in candidate_dirs:
        if not folder.is_dir():
            continue
        try:
            for pfile in folder.glob("*.plist"):
                if pfile.stem.lower() == "systemconfiguration" or pfile.stem.lower().startswith("remote_"):
                    continue
                try:
                    mtime = pfile.stat().st_mtime
                    pr = plistlib.loads(pfile.read_bytes())
                    _add_record(pfile.stem, pr, mtime)
                except Exception:
                    continue
        except OSError:
            continue

    # 4. SignForge DPAPI-protected Lockdown cache
    if _LOCKDOWN_CACHE_DIR.is_dir():
        try:
            for dfile in _LOCKDOWN_CACHE_DIR.glob("*.dpapi"):
                try:
                    mtime = dfile.stat().st_mtime
                    b64_txt = unprotect_secret(dfile.read_text(encoding="utf-8"))
                    pr = plistlib.loads(base64.b64decode(b64_txt))
                    _add_record(dfile.stem, pr, mtime)
                except Exception:
                    continue
        except OSError:
            pass

    items = list(by_key.values())
    items.sort(key=lambda item: item[3], reverse=True)
    return items


def _load_known_pair_records() -> dict[str, tuple[str, dict[str, Any]]]:
    """Return the most recent Lockdown pairing record per normalized UDID."""
    out: dict[str, tuple[str, dict[str, Any]]] = {}
    for norm, canon, pr, _mtime in _load_known_pair_records_all():
        if norm not in out:
            out[norm] = (canon, pr)
    return out


def _get_local_lan_ipv4s() -> list[str]:
    """Return local LAN IPv4 addresses (prioritizing private RFC1918 Wi-Fi/Ethernet NICs over VPN/Tailscale)."""
    lan_ips: list[str] = []
    other_ips: list[str] = []
    seen: set[str] = set()
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip_str = info[4][0]
            if ip_str in seen:
                continue
            seen.add(ip_str)
            try:
                ip_obj = ipaddress.IPv4Address(ip_str)
            except ValueError:
                continue
            if ip_obj.is_loopback or ip_obj.is_link_local or ip_obj.is_unspecified:
                continue
            # Exclude CGNAT 100.64.0.0/10 (Tailscale/CGNAT) from primary LAN mDNS list
            if ip_obj in ipaddress.IPv4Network("100.64.0.0/10"):
                continue
            if ip_obj.is_private:
                lan_ips.append(ip_str)
            else:
                other_ips.append(ip_str)
    except Exception:
        pass
    return lan_ips + other_ips


def _build_mdns_ptr_query(service_name: str) -> bytes:
    labels = b"".join(bytes([len(p)]) + p.encode("ascii") for p in service_name.rstrip(".").split(".")) + b"\x00"
    # Unicast-response bit (0x8001) asks iOS devices to reply directly to our ephemeral UDP port
    return struct.pack("!HHHHHH", 0, 0, 1, 0, 0, 0) + labels + struct.pack("!HH", 12, 0x8001)


def _discover_mdns_ios_hosts_sync(timeout_s: float = 1.8, expected_count: int = 1) -> dict[str, str | None]:
    """
    Send a direct mDNS PTR query for _apple-mobdev2._tcp.local on every local LAN IPv4 interface
    (with a second retry pulse at 0.55s so multiple iPhones/iPads or sleeping radios are never missed).
    Returns {ipv4_address: optional_mac_hint_lower} with zero external dependencies.
    """
    found: dict[str, str | None] = {}
    query = _build_mdns_ptr_query("_apple-mobdev2._tcp.local")
    local_ips = _get_local_lan_ipv4s()
    sockets_open: list[socket.socket] = []

    try:
        bind_targets = local_ips if local_ips else [""]
        for bind_ip in bind_targets:
            s: socket.socket | None = None
            try:
                s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
                s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                s.setblocking(False)
                if bind_ip:
                    s.bind((bind_ip, 0))
                    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(bind_ip))
                s.sendto(query, ("224.0.0.251", 5353))
                sockets_open.append(s)
            except OSError:
                if s is not None:
                    try:
                        s.close()
                    except Exception:
                        pass

        if not sockets_open:
            return found

        started = time.monotonic()
        deadline = started + timeout_s
        resent = False
        target_min = max(1, expected_count)
        while time.monotonic() < deadline:
            now = time.monotonic()
            if len(found) < target_min and not resent and (now - started) >= 0.55:
                resent = True
                for sock in sockets_open:
                    try:
                        sock.sendto(query, ("224.0.0.251", 5353))
                    except OSError:
                        pass
            remaining = max(0.05, deadline - now)
            readable, _, _ = select.select(sockets_open, [], [], min(0.2, remaining))
            for sock in readable:
                try:
                    data, addr = sock.recvfrom(4096)
                except OSError:
                    continue
                if b"_apple-mobdev2" not in data:
                    continue
                sender_ip = addr[0]
                m = _MAC_HINT_RE.search(data)
                mac_hint = m.group(1).decode("ascii").lower() if m else None
                if sender_ip not in found or (mac_hint and not found[sender_ip]):
                    found[sender_ip] = mac_hint
            if len(found) >= target_min and (time.monotonic() - started) >= 0.65:
                break
    finally:
        for s in sockets_open:
            try:
                s.close()
            except Exception:
                pass

    return found


async def _populate_device_info_from_client(
    client: Any,
    info: dict[str, Any],
    fallback_serial: str,
) -> dict[str, Any]:
    is_paired = bool(getattr(client, "paired", False))
    info["paired"] = is_paired
    all_vals = await asyncio.wait_for(client.get_value(), timeout=5.0)
    if isinstance(all_vals, dict):
        info["udid"] = str(all_vals.get("UniqueDeviceID") or getattr(client, "udid", None) or fallback_serial)
        info["name"] = str(all_vals.get("DeviceName", "iPhone"))
        ptype = str(all_vals.get("ProductType", ""))
        info["product_type"] = ptype
        info["model_name"] = friendly_model_name(ptype)
        info["ios_version"] = str(all_vals.get("ProductVersion", ""))
        info["build_version"] = str(all_vals.get("BuildVersion", ""))

    if not is_paired:
        info["error"] = "Device not trusted yet. Unlock your iPhone and tap 'Trust This Computer'."
        return info

    # Cache DPAPI-protected pair record whenever a paired device connects over USB
    if info["connection_type"] == "USB":
        pr = getattr(client, "pair_record", None)
        if isinstance(pr, dict) and pr.get("HostID"):
            _cache_pair_record(info["udid"], pr)

    try:
        info["wifi_sync_enabled"] = bool(
            await asyncio.wait_for(client.get_enable_wifi_connections(), timeout=3.0)
        )
    except Exception:
        if info["connection_type"] == "Network":
            info["wifi_sync_enabled"] = True

    # Developer Mode was introduced in iOS 16.0 — leave None on iOS 14-15 to avoid false warnings
    ios_ver = _parse_ios_version_tuple(info.get("ios_version"))
    if (not ios_ver or ios_ver[0] >= 16) and getattr(client, "has_developer_mode", True):
        try:
            info["developer_mode_enabled"] = bool(
                await asyncio.wait_for(client.get_developer_mode_status(), timeout=3.0)
            )
        except Exception:
            pass

    # Read battery via lockdownd domain FIRST (zero extra service/heartbeat started over Wi-Fi!)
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

    # Only fall back to DiagnosticsService over USB (avoid spawning a Wi-Fi heartbeat just for battery!)
    if info["battery_level"] is None and info["connection_type"] == "USB":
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

    if info.get("udid"):
        _LAST_DEVICE_INFO[_norm_udid(info["udid"])] = dict(info)

    return info


async def _probe_wifi_host(
    ip: str,
    mac_hint: str | None,
    known_records: list[tuple[str, str, dict[str, Any], float]],
    exclude_norms: set[str],
) -> dict[str, Any] | None:
    """Connect directly to an iOS device's Wi-Fi lockdownd (TCP 62078) using saved Lockdown pair records."""
    # Quick TCP 62078 reachability pre-check so sleeping/firewalled hosts fail fast
    try:
        reader, writer = await asyncio.wait_for(asyncio.open_connection(ip, 62078), timeout=1.2)
        writer.close()
        try:
            await writer.wait_closed()
        except Exception:
            pass
    except Exception:
        return None

    # Prioritize exact WiFiMACAddress match, then newest mtime (handles re-pairing & iOS Private Wi-Fi Address!)
    candidates: list[tuple[int, float, str, str, dict[str, Any]]] = []
    for norm, canon, pr, mtime in known_records:
        if norm in exclude_norms:
            continue
        rec_mac = str(pr.get("WiFiMACAddress") or "").strip().lower()
        prio = 0 if (mac_hint and rec_mac and rec_mac == mac_hint) else 1
        candidates.append((prio, -mtime, norm, canon, pr))
    candidates.sort(key=lambda item: (item[0], item[1]))

    for _, _neg_mtime, norm, canon, pr in candidates[:24]:
        try:
            client = await asyncio.wait_for(
                lockdown.create_using_tcp(
                    hostname=ip,
                    identifier=canon,
                    pair_record=pr,
                    autopair=False,
                ),
                timeout=3.5,
            )
        except Exception:
            continue

        try:
            async with client:
                info: dict[str, Any] = {
                    "udid": canon,
                    "connection_type": "Network",
                    "name": "iPhone",
                    "product_type": "",
                    "model_name": "iPhone",
                    "ios_version": "",
                    "build_version": "",
                    "battery_level": None,
                    "battery_charging": None,
                    "wifi_sync_enabled": True,
                    "developer_mode_enabled": None,
                    "paired": False,
                    "error": None,
                }
                populated = await _populate_device_info_from_client(client, info, canon)
                if populated.get("paired"):
                    final_udid = canonical_udid(str(populated["udid"]))
                    populated["udid"] = final_udid
                    _WIFI_DEVICE_MAP[_norm_udid(final_udid)] = (ip, final_udid, pr)
                    return populated
        except Exception:
            continue

    return None


async def _discover_direct_wifi_devices(exclude_norms: set[str], *, force: bool = False) -> list[dict[str, Any]]:
    """
    Native Windows Wi-Fi iOS discovery via LAN mDNS (_apple-mobdev2._tcp.local) + direct TCP 62078 Lockdown.
    Works reliably even on iTunes 12.13+ / Microsoft Store iTunes / closed iTunes / iOS Private Wi-Fi Address.
    """
    global _LAST_WIFI_SCAN
    now = time.monotonic()
    if not force and _LAST_WIFI_SCAN[1] and (now - _LAST_WIFI_SCAN[0]) < _WIFI_SCAN_TTL_SECONDS:
        return [
            dict(d)
            for d in _LAST_WIFI_SCAN[1]
            if _norm_udid(d.get("udid")) not in exclude_norms
        ]

    known_records = _load_known_pair_records_all()
    if not known_records:
        return []

    distinct_expected = len({norm for norm, _, _, _ in known_records if norm not in exclude_norms})
    mdns_hosts = await asyncio.to_thread(_discover_mdns_ios_hosts_sync, 1.8, max(1, distinct_expected))
    # Track cached Wi-Fi IPs so we can both probe them on noisy Wi-Fi AND prune stale/offline IPs
    cached_ip_to_norms: dict[str, list[str]] = {}
    for norm, (cached_ip, _canon, _pr) in list(_WIFI_DEVICE_MAP.items()):
        if norm not in exclude_norms:
            cached_ip_to_norms.setdefault(cached_ip, []).append(norm)
            if cached_ip not in mdns_hosts:
                mdns_hosts[cached_ip] = None

    if not mdns_hosts:
        _LAST_WIFI_SCAN = (now, [])
        return []

    # Skip probing IPs belonging to devices currently mid-transfer (keeps zero extra sockets on that iPhone)
    active_ips = {
        _WIFI_DEVICE_MAP[n][0]
        for n in exclude_norms
        if n in _WIFI_DEVICE_MAP
    }
    probe_entries = [(ip, mac_hint) for ip, mac_hint in mdns_hosts.items() if ip not in active_ips]
    probed = await asyncio.gather(
        *(
            _probe_wifi_host(ip, mac_hint, known_records, exclude_norms)
            for ip, mac_hint in probe_entries
        ),
        return_exceptions=True,
    )
    devices: list[dict[str, Any]] = []
    seen_norms: set[str] = set(exclude_norms)
    for (ip, _mac), item in zip(probe_entries, probed):
        if isinstance(item, dict) and item.get("udid"):
            norm = _norm_udid(item["udid"])
            if norm not in seen_norms:
                seen_norms.add(norm)
                devices.append(item)
        else:
            # Prune dead/offline cached IPs so subsequent polls don't waste 1.2s timing out on them
            for stale_norm in cached_ip_to_norms.get(ip, []):
                if _WIFI_DEVICE_MAP.get(stale_norm, ("",))[0] == ip:
                    _WIFI_DEVICE_MAP.pop(stale_norm, None)
    # Preserve active-transfer Wi-Fi devices in _LAST_WIFI_SCAN so cached polls never drop them
    active_norms = {n for n, cnt in _ACTIVE_WIFI_OPS.items() if cnt > 0}
    preserved_active = [
        dict(d)
        for d in _LAST_WIFI_SCAN[1]
        if _norm_udid(d.get("udid")) in active_norms and _norm_udid(d.get("udid")) not in seen_norms
    ]
    _LAST_WIFI_SCAN = (time.monotonic(), [dict(d) for d in devices] + preserved_active)
    return devices


async def _resolve_exact_usbmux_serial(udid: str) -> str | None:
    """Resolve case/hyphen-insensitive UDID against usbmuxd (fixes legacy 40-char hex case mismatch)."""
    target = _norm_udid(udid)
    if not target:
        return None
    try:
        mux_devs = await asyncio.wait_for(usbmux.list_devices(), timeout=2.5)
        for dev in mux_devs:
            ser = getattr(dev, "serial", "")
            if _norm_udid(ser) == target:
                return ser
    except Exception:
        pass
    return None


async def _connect_lockdown(
    udid: str | None = None,
    connection_type: str | None = None,
    *,
    autopair: bool = False,
    timeout: float = 8.0,
):
    norm = _norm_udid(udid)

    async def _try_usbmux(serial_arg: str | None, conn_arg: str | None, to: float):
        try:
            return await asyncio.wait_for(
                lockdown.create_using_usbmux(
                    serial=serial_arg,
                    autopair=autopair,
                    connection_type=conn_arg,
                ),
                timeout=to,
            )
        except DeviceNotFoundError:
            if serial_arg:
                exact = await _resolve_exact_usbmux_serial(serial_arg)
                if exact and exact != serial_arg:
                    return await asyncio.wait_for(
                        lockdown.create_using_usbmux(
                            serial=exact,
                            autopair=autopair,
                            connection_type=conn_arg,
                        ),
                        timeout=to,
                    )
            raise

    # 1. Try usbmuxd first (covers USB AND usbmuxd Network Wi-Fi devices when direct iTunes/Bonjour lists them!)
    # Only bypass usbmuxd when caller explicitly asks for Network AND we already have a verified direct TCP route
    skip_mux = (connection_type == "Network") and (norm in _WIFI_DEVICE_MAP) and not autopair
    if not skip_mux:
        usbmux_timeout = 3.0 if (norm and norm in _WIFI_DEVICE_MAP and not autopair and connection_type != "USB") else timeout
        try:
            return await _try_usbmux(udid, connection_type, usbmux_timeout)
        except Exception as mux_exc:
            if autopair or connection_type == "USB" or not norm:
                raise mux_exc

    # 2. Direct Wi-Fi TCP 62078 Lockdown fallback
    cached = _WIFI_DEVICE_MAP.get(norm)
    if cached:
        ip, canon, pr = cached
        try:
            return await asyncio.wait_for(
                lockdown.create_using_tcp(
                    hostname=ip,
                    identifier=canon,
                    pair_record=pr,
                    autopair=False,
                ),
                timeout=min(timeout, 6.0),
            )
        except Exception:
            _WIFI_DEVICE_MAP.pop(norm, None)

    # 3. Cold Wi-Fi lookup (never probe other devices currently mid-transfer!)
    other_active = {n for n, cnt in _ACTIVE_WIFI_OPS.items() if cnt > 0 and n != norm}
    await _discover_direct_wifi_devices(exclude_norms=other_active, force=True)
    cached = _WIFI_DEVICE_MAP.get(norm)
    if cached:
        ip, canon, pr = cached
        return await asyncio.wait_for(
            lockdown.create_using_tcp(
                hostname=ip,
                identifier=canon,
                pair_record=pr,
                autopair=False,
            ),
            timeout=min(timeout, 8.0),
        )

    raise RuntimeError(f"iOS device {udid or ''} is not reachable via USB or Wi-Fi.")


async def pair_device(udid: str) -> dict[str, Any]:
    """Explicitly trigger iOS 'Trust This Computer' pairing over USB/Wi-Fi."""
    async with _wifi_op_guard(udid):
        async with await _connect_lockdown(udid, autopair=True, timeout=25.0) as client:
            paired = bool(getattr(client, "paired", False))
            if not paired:
                await asyncio.wait_for(client.pair(), timeout=20.0)
                paired = bool(getattr(client, "paired", True))
            name = str(await asyncio.wait_for(client.get_value(key="DeviceName"), timeout=5.0) or "iPhone")
            canon_udid = str(getattr(client, "udid", None) or udid)
            if paired:
                _cache_pair_record(canon_udid, getattr(client, "pair_record", None))
            return {"ok": paired, "paired": paired, "udid": canon_udid, "name": name}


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
            return await _populate_device_info_from_client(client, info, serial)
    except Exception as exc:
        info["error"] = str(exc)

    return info


async def list_devices() -> list[dict[str, Any]]:
    """Discover all USB (usbmuxd) and Wi-Fi (usbmuxd + direct LAN mDNS/TCP Lockdown) iOS devices in parallel."""
    try:
        mux_devices = await asyncio.wait_for(usbmux.list_devices(), timeout=3.0)
    except Exception:
        mux_devices = []

    # Deduplicate by normalized dashless serial (A12+ USB vs Wi-Fi can differ by hyphen), preferring USB
    by_norm_serial: dict[str, Any] = {}
    usb_norms: set[str] = set()
    for dev in mux_devices:
        serial = getattr(dev, "serial", "")
        norm = _norm_udid(serial)
        if not norm:
            continue
        conn = getattr(dev, "connection_type", "USB")
        if conn == "USB":
            usb_norms.add(norm)
        if norm not in by_norm_serial or conn == "USB":
            by_norm_serial[norm] = dev

    _ACTIVE_USB_NORMS.clear()
    _ACTIVE_USB_NORMS.update(usb_norms)

    # Skip probing any Network mux device currently mid-transfer so we never disturb its heartbeat
    active_ops_norms = {n for n, cnt in _ACTIVE_WIFI_OPS.items() if cnt > 0}
    mux_to_probe = [
        dev
        for norm, dev in by_norm_serial.items()
        if getattr(dev, "connection_type", "USB") == "USB" or norm not in active_ops_norms
    ]

    async def _bounded_probe(dev: Any) -> dict[str, Any]:
        serial = getattr(dev, "serial", "")
        conn = getattr(dev, "connection_type", "USB")
        try:
            return await asyncio.wait_for(_probe_single_device(serial, conn), timeout=12.0)
        except Exception as exc:
            return {
                "udid": canonical_udid(serial),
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

    usb_task = (
        asyncio.gather(*(_bounded_probe(dev) for dev in mux_to_probe))
        if mux_to_probe
        else asyncio.sleep(0, result=[])
    )
    # Never open a second TcpLockdownClient to a device actively installing/uploading over Wi-Fi
    exclude_wifi = set(by_norm_serial.keys()) | active_ops_norms
    wifi_task = _discover_direct_wifi_devices(exclude_norms=exclude_wifi)
    mux_results, direct_wifi_results = await asyncio.gather(usb_task, wifi_task)

    # Include cached telemetry for any Wi-Fi device currently mid-transfer so the UI stays rock-steady
    active_cached = [
        dict(_LAST_DEVICE_INFO[norm])
        for norm in active_ops_norms
        if norm not in usb_norms and norm in _LAST_DEVICE_INFO
    ]

    # Merge preferring USB/usbmuxd entries over direct Wi-Fi for the same normalized UDID
    merged: dict[str, dict[str, Any]] = {}
    for dev in list(mux_results) + list(direct_wifi_results) + active_cached:
        norm = _norm_udid(dev.get("udid"))
        if not norm:
            continue
        dev["udid"] = canonical_udid(dev.get("udid"))
        if norm not in merged or (dev.get("connection_type") == "USB" and merged[norm].get("connection_type") != "USB"):
            merged[norm] = dev

    results = list(merged.values())
    results.sort(key=lambda d: (0 if d["connection_type"] == "USB" else 1, d["name"].lower()))
    return results


async def enable_wifi_sync(udid: str, enabled: bool = True) -> bool:
    async with _wifi_op_guard(udid):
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


def _invalidate_device_caches(norm: str) -> None:
    _LAST_APPS_CACHE.pop(norm, None)
    for k in [key for key in _SPRINGBOARD_ICON_CACHE if key[0] == norm]:
        _SPRINGBOARD_ICON_CACHE.pop(k, None)
    for k in [key for key in _SPRINGBOARD_ICON_MISS if key[0] == norm]:
        _SPRINGBOARD_ICON_MISS.pop(k, None)


async def get_installed_apps_and_profiles(udid: str, *, force: bool = False) -> dict[str, Any]:
    """Return user apps on the device merged with real provisioning profile expirations from misagent."""
    norm = _norm_udid(udid)
    cached_entry = _LAST_APPS_CACHE.get(norm)
    # NEVER open a competing TcpLockdownClient heartbeat while an upload/install/export is active on this device!
    if _is_wifi_op_active(norm):
        if cached_entry is not None:
            return dict(cached_entry[1])
        return {
            "udid": canonical_udid(udid),
            "total_user_apps": 0,
            "sideloaded_count": 0,
            "profiles_count": 0,
            "apps": [],
            "profiles": [],
            "busy": True,
        }
    # Reuse recent Wi-Fi apps snapshot (45s TTL) only when NOT currently connected over USB
    is_wifi_only = (norm in _WIFI_DEVICE_MAP) and (norm not in _ACTIVE_USB_NORMS)
    if not force and is_wifi_only and cached_entry is not None:
        if (time.monotonic() - cached_entry[0]) < _WIFI_APPS_TTL_SECONDS:
            return dict(cached_entry[1])

    dev_name: str | None = None
    ios_ver: str | None = None
    async with _wifi_op_guard(udid):
        async with await _connect_lockdown(udid) as client:
            try:
                dev_name = str(getattr(client, "display_name", None) or "") or None
                ios_ver = str(getattr(client, "product_version", None) or "") or None
            except Exception:
                pass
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

            # Index profiles BEFORE SpringBoard icon fetch so enterprise/custom-profile sideloaded apps get icons too!
            exact_profiles: dict[str, dict[str, Any]] = {}
            wildcard_profiles: list[dict[str, Any]] = []
            for p in profiles_parsed:
                pat = p.get("bundle_id_pattern") or ""
                if "*" in pat:
                    wildcard_profiles.append(p)
                elif pat:
                    prev = exact_profiles.get(pat)
                    if not prev or ((p.get("remaining_seconds") or 0) > (prev.get("remaining_seconds") or 0)):
                        exact_profiles[pat] = p

            wildcard_profiles.sort(
                key=lambda wp: (
                    len((wp.get("bundle_id_pattern") or "").replace("*", "")),
                    wp.get("remaining_seconds") or 0,
                ),
                reverse=True,
            )

            now_mono = time.monotonic()
            sideload_candidates: list[str] = []
            for bid, meta in apps_raw.items():
                signer = meta.get("SignerIdentity") or ""
                is_app_store = "Apple iPhone OS Application Signing" in signer
                is_dev_signer = (not is_app_store) and (
                    "Apple Development" in signer
                    or "iPhone Developer" in signer
                    or "Apple Distribution" in signer
                    or "iPhone Distribution" in signer
                )
                is_sideload = (not is_app_store) and (bid in exact_profiles or is_dev_signer)
                if not is_sideload:
                    continue
                cache_key = (norm, bid)
                if cache_key in _SPRINGBOARD_ICON_CACHE:
                    continue
                miss_at = _SPRINGBOARD_ICON_MISS.get(cache_key)
                if miss_at is not None and (now_mono - miss_at) < _SPRINGBOARD_ICON_MISS_TTL:
                    continue
                sideload_candidates.append(bid)

            if sideload_candidates:
                try:
                    async with SpringBoardServicesService(client) as sb:
                        for bid in sideload_candidates[:16]:
                            cache_key = (norm, bid)
                            try:
                                png_bytes = await asyncio.wait_for(sb.get_icon_pngdata(bid), timeout=5.0)
                                if png_bytes and len(png_bytes) > 64:
                                    if len(_SPRINGBOARD_ICON_CACHE) >= _SPRINGBOARD_ICON_CACHE_MAX:
                                        _SPRINGBOARD_ICON_CACHE.pop(next(iter(_SPRINGBOARD_ICON_CACHE)), None)
                                    _SPRINGBOARD_ICON_CACHE[cache_key] = (
                                        "data:image/png;base64," + base64.b64encode(png_bytes).decode("ascii")
                                    )
                                    _SPRINGBOARD_ICON_MISS.pop(cache_key, None)
                                else:
                                    _SPRINGBOARD_ICON_MISS[cache_key] = now_mono
                            except Exception:
                                _SPRINGBOARD_ICON_MISS[cache_key] = now_mono
                                continue
                except Exception:
                    pass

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

        entitlements_dict = meta.get("Entitlements") if isinstance(meta.get("Entitlements"), dict) else {}
        raw_groups = entitlements_dict.get("com.apple.security.application-groups")
        app_groups_list = [str(g) for g in raw_groups if isinstance(g, str)] if isinstance(raw_groups, list) else []

        apps_list.append(
            {
                "bundle_id": bundle_id,
                "display_name": str(
                    meta.get("CFBundleDisplayName")
                    or meta.get("CFBundleName")
                    or bundle_id.split(".")[-1]
                ),
                "version": str(meta.get("CFBundleShortVersionString") or meta.get("CFBundleVersion") or ""),
                "icon_b64": _SPRINGBOARD_ICON_CACHE.get((norm, bundle_id)) if is_sideloaded else None,
                "signer_identity": signer,
                "is_sideloaded": is_sideloaded,
                "application_groups": app_groups_list,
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

    cached_dev = _LAST_DEVICE_INFO.get(norm, {})
    result = {
        "udid": udid,
        "device_name": dev_name or cached_dev.get("name"),
        "ios_version": ios_ver or cached_dev.get("ios_version"),
        "total_user_apps": len(apps_list),
        "sideloaded_count": sum(1 for a in apps_list if a["is_sideloaded"]),
        "profiles_count": len(profiles_parsed),
        "apps": apps_list,
        "profiles": profiles_parsed,
    }
    _LAST_APPS_CACHE[norm] = (time.monotonic(), result)
    return result


_AFC_WIFI_CHUNK_SIZE = 256 * 1024  # 256 KB optimal AFC packet size over Wi-Fi TLS


async def _upload_ipa_on_client(
    client: Any,
    ipa_file: Path,
    remote_dir: str,
    remote_path: str,
    deadline: float,
    *,
    prune_old: bool = False,
    resume_if_exists: bool = False,
) -> None:
    """Stream-upload an IPA in 256 KB AFC chunks over an already-open Lockdown client."""
    total_size = ipa_file.stat().st_size
    async with AfcService(client) as afc:
        await asyncio.wait_for(afc.makedirs(remote_dir), timeout=15.0)

        if prune_old:
            try:
                for existing in await asyncio.wait_for(afc.listdir(remote_dir), timeout=8.0):
                    if existing not in (".", "..") and existing.endswith(".ipa"):
                        try:
                            await asyncio.wait_for(
                                afc.rm_single(f"{remote_dir}/{existing}", force=True),
                                timeout=5.0,
                            )
                        except Exception:
                            pass
            except Exception:
                pass

        offset = 0
        if resume_if_exists:
            try:
                st = await asyncio.wait_for(afc.stat(remote_path), timeout=8.0)
                remote_bytes = int(st.get("st_size") or 0)
                if 0 < remote_bytes <= total_size:
                    offset = remote_bytes
            except Exception:
                offset = 0

        if offset < total_size:
            mode = "a" if offset > 0 else "w"
            handle = await asyncio.wait_for(afc.fopen(remote_path, mode), timeout=15.0)
            try:
                with ipa_file.open("rb") as f:
                    if offset > 0:
                        f.seek(offset)
                    while offset < total_size:
                        chunk = f.read(_AFC_WIFI_CHUNK_SIZE)
                        if not chunk:
                            break
                        if time.monotonic() > deadline:
                            raise TimeoutError("IPA upload timed out")
                        await asyncio.wait_for(
                            afc.fwrite(handle, chunk, chunk_size=_AFC_WIFI_CHUNK_SIZE),
                            timeout=25.0,
                        )
                        offset += len(chunk)
            finally:
                try:
                    await asyncio.wait_for(afc.fclose(handle), timeout=8.0)
                except Exception:
                    pass

        final_stat = await asyncio.wait_for(afc.stat(remote_path), timeout=10.0)
        final_size = int(final_stat.get("st_size") or 0)
        if final_size != total_size:
            raise OSError(f"Uploaded size mismatch on device ({final_size} vs {total_size} bytes)")


async def install_signed_ipa(
    udid: str,
    signed_ipa_path: str | Path,
    progress_cb: Callable[[int], Any] | None = None,
    *,
    package_type: str | None = "Developer",
) -> None:
    """
    Install a signed .ipa onto the connected iOS device over USB or Wi-Fi.
    Uses ONE single Lockdown client (so TcpLockdownClient's internal Marco/Polo heartbeat is
    never disturbed by a competing client), guards against concurrent Wi-Fi polling, streams in
    256 KB AFC chunks with byte-offset resume, falls back cleanly between Developer and Customer
    PackageType across iOS 14-27 and Enterprise/Ad-Hoc certs, and cleans up staging files safely.
    """
    ipa_file = Path(signed_ipa_path)
    if not ipa_file.is_file():
        raise FileNotFoundError(f"Signed IPA not found: {ipa_file}")

    size_mb = ipa_file.stat().st_size / (1024 * 1024)
    upload_timeout_s = max(300.0, min(1500.0, 120.0 + size_mb * 3.0))
    install_timeout_s = max(300.0, min(900.0, 180.0 + size_mb * 1.0))

    remote_dir = "/PublicStaging/signforge"
    remote_path = f"{remote_dir}/{uuid.uuid4().hex}.ipa"
    deadline = time.monotonic() + upload_timeout_s

    primary_opts: dict[str, Any] = {"PackageType": package_type} if package_type else {}
    fallback_opts: dict[str, Any] = {} if package_type else {"PackageType": "Developer"}

    def _handler(pct: int) -> None:
        if progress_cb:
            try:
                progress_cb(int(pct))
            except Exception:
                pass

    async with _wifi_op_guard(udid) as norm:
        try:
            max_attempts = 3
            last_exc: Exception | None = None
            for attempt in range(1, max_attempts + 1):
                cleanup_remote = False
                try:
                    # Keep ONE single LockdownClient open across Upload -> Install -> Cleanup
                    # so iOS's per-HostID Wi-Fi heartbeat stays continuously unbroken!
                    async with await _connect_lockdown(udid, timeout=15.0) as client:
                        # Phase 1: 256 KB chunked AFC upload (resumes from byte offset on retry)
                        await _upload_ipa_on_client(
                            client,
                            ipa_file,
                            remote_dir,
                            remote_path,
                            deadline,
                            prune_old=(attempt == 1),
                            resume_if_exists=(attempt > 1),
                        )

                        # Phase 2: Install on the SAME unbroken LockdownClient (AFC is already closed)
                        # Try preferred PackageType first, falling back once on PackageType mismatch using a FRESH InstallationProxyService
                        try:
                            primary_app_exc: AppInstallError | None = None
                            retry_with_fallback = False
                            async with InstallationProxyService(client) as installer:
                                try:
                                    await asyncio.wait_for(
                                        installer.send_package(
                                            "Install",
                                            primary_opts,
                                            _handler,
                                            remote_path,
                                        ),
                                        timeout=install_timeout_s,
                                    )
                                except AppInstallError as app_exc:
                                    err_txt = str(app_exc).lower()
                                    retryable_pkg_type = any(
                                        k in err_txt
                                        for k in (
                                            "packagetype",
                                            "package type",
                                            "mismatched",
                                            "developer package",
                                            "malformed",
                                        )
                                    )
                                    if retryable_pkg_type and fallback_opts != primary_opts:
                                        primary_app_exc = app_exc
                                        retry_with_fallback = True
                                    else:
                                        cleanup_remote = True
                                        raise
                            if retry_with_fallback:
                                async with InstallationProxyService(client) as fallback_installer:
                                    try:
                                        await asyncio.wait_for(
                                            fallback_installer.send_package(
                                                "Install",
                                                fallback_opts,
                                                _handler,
                                                remote_path,
                                            ),
                                            timeout=install_timeout_s,
                                        )
                                    except AppInstallError as fb_exc:
                                        cleanup_remote = True
                                        if "missingpackagepath" in str(fb_exc).lower() and primary_app_exc is not None:
                                            raise primary_app_exc from None
                                        raise
                            cleanup_remote = True
                        except AppInstallError:
                            cleanup_remote = True
                            raise
                        finally:
                            if cleanup_remote or attempt == max_attempts:
                                try:
                                    async with AfcService(client) as afc_clean:
                                        await asyncio.wait_for(
                                            afc_clean.rm_single(remote_path, force=True),
                                            timeout=8.0,
                                        )
                                except Exception:
                                    pass
                        return
                except asyncio.CancelledError:
                    raise
                except Exception as exc:
                    last_exc = exc
                    # Retry ONLY transient transport/network disconnects (NEVER iOS AppInstallError)
                    if isinstance(exc, AppInstallError):
                        raise
                    err_low = str(exc).lower()
                    is_transient = isinstance(
                        exc, (OSError, ConnectionError, TimeoutError, asyncio.IncompleteReadError)
                    ) or any(
                        k in err_low
                        for k in ("terminated abruptly", "connection", "broken pipe", "reset", "timed out")
                    )
                    if is_transient and attempt < max_attempts and time.monotonic() < deadline - 10.0:
                        await asyncio.sleep(min(2.0, 0.8 * attempt))
                        continue
                    raise

            if last_exc:
                raise last_exc
        finally:
            # Invalidate cached apps/profiles/icons so UI immediately reflects newly installed/renewed app
            _invalidate_device_caches(norm)


async def uninstall_app(udid: str, bundle_id: str) -> None:
    async with _wifi_op_guard(udid) as norm:
        try:
            async with await _connect_lockdown(udid) as client:
                async with InstallationProxyService(client) as installer:
                    await asyncio.wait_for(installer.uninstall(bundle_id), timeout=60.0)
        finally:
            _invalidate_device_caches(norm)


async def export_pairing_file(udid: str, out_dir: Path | None = None) -> dict[str, Any]:
    """
    Export a combined Lockdown + iOS 17.4-27 RemotePairing (.mobiledevicepairing) file for
    SideStore/LiveContainer and enable EnableWifiDebugging (matching iloader/idevice_pair).
    """
    ensure_app_dirs()
    target_dir = out_dir or PAIRINGS_DIR
    target_dir.mkdir(parents=True, exist_ok=True)

    async with _wifi_op_guard(udid):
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
            ios_version = str(await client.get_value(key="ProductVersion") or "")
            ios_tuple = _parse_ios_version_tuple(ios_version)
            supports_rppairing = bool(ios_tuple and (ios_tuple[0] > 17 or (ios_tuple[0] == 17 and len(ios_tuple) > 1 and ios_tuple[1] >= 4)))
            is_usb = not isinstance(client, lockdown.TcpLockdownClient) and (
                getattr(getattr(client, "usbmux_device", None), "connection_type", "USB") != "Network"
            )

            canon_udid = canonical_udid(str(getattr(client, "udid", None) or udid))
            exported = dict(pair_record)
            exported["UDID"] = canon_udid
            if wifi_mac and "WiFiMACAddress" not in exported:
                exported["WiFiMACAddress"] = wifi_mac

            # Generate/reuse iOS 17.4-27 RemotePairing (RPPairing) credentials without spawning doomed Wi-Fi heartbeats
            has_rppairing = False
            requires_usb_for_rppairing = False
            if supports_rppairing:
                if is_usb:
                    try:
                        rp = await RemotePairingLockdownService.create(client)
                        try:
                            try:
                                await asyncio.wait_for(rp.connect(autopair=True), timeout=15.0)
                            except RemotePairingCompletedError:
                                pass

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
                        pass
                else:
                    # Over Wi-Fi, reuse persisted RPPairing keys from an earlier USB RemotePairing if present
                    rp_candidates = [
                        Path.home() / ".pymobiledevice3" / f"remote_{canon_udid}.plist",
                        Path.home() / ".pymobiledevice3" / f"remote_{_norm_udid(canon_udid)}.plist",
                    ]
                    for rp_path in rp_candidates:
                        if rp_path.is_file():
                            try:
                                cached_rp = plistlib.loads(rp_path.read_bytes())
                                if cached_rp.get("public_key") and cached_rp.get("private_key"):
                                    exported["public_key"] = cached_rp["public_key"]
                                    exported["private_key"] = cached_rp["private_key"]
                                    if cached_rp.get("host_identifier") or cached_rp.get("identifier"):
                                        exported["identifier"] = cached_rp.get("host_identifier") or cached_rp.get("identifier")
                                    if cached_rp.get("peer_alt_irk") or cached_rp.get("alt_irk"):
                                        exported["alt_irk"] = cached_rp.get("peer_alt_irk") or cached_rp.get("alt_irk")
                                    has_rppairing = True
                                    break
                            except Exception:
                                continue
                    if not has_rppairing:
                        requires_usb_for_rppairing = True

            safe_udid = canon_udid.replace("-", "")[:12]
            ts = datetime.now(timezone.utc).strftime("%Y%m%d")
            filename = f"SignForge_{safe_udid}_{ts}.mobiledevicepairing"
            out_path = target_dir / filename
            out_path.write_bytes(plistlib.dumps(exported, fmt=plistlib.FMT_XML))

            return {
                "udid": canon_udid,
                "device_name": device_name,
                "file_name": filename,
                "file_path": str(out_path.resolve()),
                "size_bytes": out_path.stat().st_size,
                "has_rppairing": has_rppairing,
                "requires_usb_for_rppairing": requires_usb_for_rppairing,
                "keys": sorted(exported.keys()),
            }


def _sanitize_remote_documents_path(remote_filename: str) -> str:
    cleaned = remote_filename.replace("\\", "/").lstrip("/")
    parts = [p for p in cleaned.split("/") if p and p not in (".", "..")]
    if not parts:
        raise ValueError("Invalid remote filename for app Documents/")
    return "/Documents/" + "/".join(parts)


async def push_files_to_app_documents(
    udid: str,
    bundle_id: str,
    local_file_path: str | Path,
    remote_filenames: list[str],
    *,
    skip_if_same_size: bool = False,
) -> list[str]:
    """Push a local file to one or more paths inside an iOS app's Documents/ folder in ONE session.

    Streams files > 512 KB in 256 KB AFC chunks into an atomic `.sfpart` file before renaming so
    large 100+ MB IPAs transfer reliably into iPhone IPA_Vault over Wi-Fi without corrupting partial files.
    """
    src = Path(local_file_path)
    total_size = src.stat().st_size
    targets = [_sanitize_remote_documents_path(r or src.name) for r in remote_filenames]
    delivered: list[str] = []
    size_mb = total_size / (1024 * 1024)
    deadline = time.monotonic() + max(120.0, 60.0 + size_mb * 4.0)

    async with _wifi_op_guard(udid):
        async with await _connect_lockdown(udid) as client:
            async with await HouseArrestService.create(client, bundle_id, documents_only=True) as ha:
                for remote_path in targets:
                    parent_dir = posixpath.dirname(remote_path)
                    if parent_dir and parent_dir != "/Documents":
                        await asyncio.wait_for(ha.makedirs(parent_dir), timeout=20.0)
                    if skip_if_same_size:
                        try:
                            existing_st = await asyncio.wait_for(ha.stat(remote_path), timeout=8.0)
                            if int(existing_st.get("st_size") or -1) == total_size:
                                delivered.append(remote_path)
                                continue
                        except Exception:
                            pass
                    if total_size <= 512 * 1024:
                        data = await asyncio.to_thread(src.read_bytes)
                        await asyncio.wait_for(ha.set_file_contents(remote_path, data), timeout=30.0)
                    else:
                        tmp_remote = f"{remote_path}.{uuid.uuid4().hex[:6]}.sfpart"
                        try:
                            handle = await asyncio.wait_for(ha.fopen(tmp_remote, "w"), timeout=20.0)
                            try:
                                with src.open("rb") as f:
                                    while True:
                                        chunk = f.read(_AFC_WIFI_CHUNK_SIZE)
                                        if not chunk:
                                            break
                                        if time.monotonic() > deadline:
                                            raise TimeoutError(f"HouseArrest upload timed out for {src.name}")
                                        await asyncio.wait_for(
                                            ha.fwrite(handle, chunk, chunk_size=_AFC_WIFI_CHUNK_SIZE),
                                            timeout=30.0,
                                        )
                            finally:
                                try:
                                    await asyncio.wait_for(ha.fclose(handle), timeout=10.0)
                                except Exception:
                                    pass
                            st = await asyncio.wait_for(ha.stat(tmp_remote), timeout=10.0)
                            written = int(st.get("st_size") or 0)
                            if written != total_size:
                                raise OSError(
                                    f"HouseArrest upload size mismatch ({written} vs {total_size} bytes)"
                                )
                            await asyncio.wait_for(ha.rename(tmp_remote, remote_path), timeout=15.0)
                        except Exception:
                            try:
                                await asyncio.wait_for(ha.rm_single(tmp_remote, force=True), timeout=8.0)
                            except Exception:
                                pass
                            raise
                    delivered.append(remote_path)
    return delivered


async def push_file_to_app_documents(
    udid: str,
    bundle_id: str,
    local_file_path: str | Path,
    remote_filename: str | None = None,
) -> str:
    """Push a local file directly into an installed iOS app's Documents/ folder (supports nested subpaths)."""
    src = Path(local_file_path)
    res = await push_files_to_app_documents(udid, bundle_id, src, [remote_filename or src.name])
    return res[0]


async def push_bytes_map_to_app_documents(
    udid: str,
    bundle_id: str,
    files: dict[str, bytes],
) -> list[str]:
    """Push multiple in-memory files into an installed iOS app's Documents/ folder in ONE session."""
    prepared = [(_sanitize_remote_documents_path(name), payload) for name, payload in files.items()]
    delivered: list[str] = []
    async with _wifi_op_guard(udid):
        async with await _connect_lockdown(udid) as client:
            async with await HouseArrestService.create(client, bundle_id, documents_only=True) as ha:
                for remote_path, data in prepared:
                    parent_dir = posixpath.dirname(remote_path)
                    if parent_dir and parent_dir != "/Documents":
                        await asyncio.wait_for(ha.makedirs(parent_dir), timeout=20.0)
                    await asyncio.wait_for(ha.set_file_contents(remote_path, data), timeout=30.0)
                    delivered.append(remote_path)
    return delivered
