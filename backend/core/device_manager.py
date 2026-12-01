from __future__ import annotations

import asyncio
import base64
import ipaddress
import os
import plistlib
import re
import select
import socket
import struct
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

from pymobiledevice3 import lockdown, usbmux
from pymobiledevice3.remote.tunnel_service import (
    RemotePairingCompletedError,
    RemotePairingLockdownService,
)
from pymobiledevice3.services.afc import AfcService
from pymobiledevice3.services.diagnostics import DiagnosticsService
from pymobiledevice3.services.house_arrest import HouseArrestService
from pymobiledevice3.services.installation_proxy import InstallationProxyService
from pymobiledevice3.services.misagent import MisagentService

from .cert_manager import parse_mobileprovision
from .config import APP_DATA_DIR, PAIRINGS_DIR, ensure_app_dirs
from .vault import protect_secret, unprotect_secret

_LOCKDOWN_CACHE_DIR = APP_DATA_DIR / "lockdown_cache"
# norm_udid -> (ip_address, canonical_udid, pair_record_dict)
_WIFI_DEVICE_MAP: dict[str, tuple[str, str, dict[str, Any]]] = {}
# Active Wi-Fi transfer guards: iOS drops ALL services for a HostID if any second
# TcpLockdownClient opens & closes a heartbeat while an install/upload is running!
_ACTIVE_WIFI_OPS: set[str] = set()
_LAST_DEVICE_INFO: dict[str, dict[str, Any]] = {}
_LAST_APPS_CACHE: dict[str, tuple[float, dict[str, Any]]] = {}
_LAST_WIFI_SCAN: tuple[float, list[dict[str, Any]]] = (0.0, [])
_WIFI_SCAN_TTL_SECONDS = 10.0
_WIFI_APPS_TTL_SECONDS = 45.0
_MAC_HINT_RE = re.compile(rb"([0-9a-fA-F]{2}(?::[0-9a-fA-F]{2}){5})@")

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


def _norm_udid(udid: str | None) -> str:
    return (udid or "").replace("-", "").strip().upper()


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


def _load_known_pair_records() -> dict[str, tuple[str, dict[str, Any]]]:
    """
    Collect saved iOS Lockdown pairing records from Windows Apple Lockdown, Store iTunes/Apple Devices,
    pymobiledevice3, and SignForge's own DPAPI-protected cache.
    Returns norm_udid -> (canonical_udid, pair_record_dict).
    """
    records: dict[str, tuple[str, dict[str, Any]]] = {}

    def _add_record(stem: str, pr: Any) -> None:
        if not isinstance(pr, dict):
            return
        if not pr.get("HostID") or not pr.get("RootCertificate"):
            return
        canon = str(pr.get("UDID") or stem).strip()
        norm = _norm_udid(canon)
        if not norm or norm == "SYSTEMCONFIGURATION":
            return
        records[norm] = (canon, pr)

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
                if pfile.stem.lower() == "systemconfiguration":
                    continue
                try:
                    pr = plistlib.loads(pfile.read_bytes())
                    _add_record(pfile.stem, pr)
                except Exception:
                    continue
        except OSError:
            continue

    # 4. SignForge DPAPI-protected Lockdown cache (highest priority — most recent USB connection)
    if _LOCKDOWN_CACHE_DIR.is_dir():
        try:
            for dfile in _LOCKDOWN_CACHE_DIR.glob("*.dpapi"):
                try:
                    b64_txt = unprotect_secret(dfile.read_text(encoding="utf-8"))
                    pr = plistlib.loads(base64.b64decode(b64_txt))
                    _add_record(dfile.stem, pr)
                except Exception:
                    continue
        except OSError:
            pass

    return records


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


def _discover_mdns_ios_hosts_sync(timeout_s: float = 1.8) -> dict[str, str | None]:
    """
    Send a direct mDNS PTR query for _apple-mobdev2._tcp.local on every local LAN IPv4 interface
    (with a second retry pulse if the first multicast UDP packet was missed by a sleeping Wi-Fi radio).
    Returns {ipv4_address: optional_mac_hint_lower} with zero external dependencies.
    """
    found: dict[str, str | None] = {}
    query = _build_mdns_ptr_query("_apple-mobdev2._tcp.local")
    local_ips = _get_local_lan_ipv4s()
    sockets_open: list[socket.socket] = []

    try:
        bind_targets = local_ips if local_ips else [""]
        for bind_ip in bind_targets:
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
                try:
                    s.close()
                except Exception:
                    pass

        if not sockets_open:
            return found

        started = time.monotonic()
        deadline = started + timeout_s
        resent = False
        while time.monotonic() < deadline:
            now = time.monotonic()
            if not found and not resent and (now - started) >= 0.55:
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
            if found and (time.monotonic() - started) >= 0.65:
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
    known_records: dict[str, tuple[str, dict[str, Any]]],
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

    # Prioritize exact WiFiMACAddress match, then try remaining saved Lockdown records (handles iOS Private Wi-Fi Address!)
    candidates: list[tuple[int, str, str, dict[str, Any]]] = []
    for norm, (canon, pr) in known_records.items():
        if norm in exclude_norms:
            continue
        rec_mac = str(pr.get("WiFiMACAddress") or "").strip().lower()
        prio = 0 if (mac_hint and rec_mac and rec_mac == mac_hint) else 1
        candidates.append((prio, norm, canon, pr))
    candidates.sort(key=lambda item: item[0])

    for _, norm, canon, pr in candidates[:8]:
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
                    final_udid = str(populated["udid"])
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

    known_records = _load_known_pair_records()
    if not known_records:
        return []

    mdns_hosts = await asyncio.to_thread(_discover_mdns_ios_hosts_sync, 1.8)
    # Include cached Wi-Fi IPs in case a multicast packet was dropped on noisy Wi-Fi
    for norm, (cached_ip, _canon, _pr) in list(_WIFI_DEVICE_MAP.items()):
        if norm not in exclude_norms and cached_ip not in mdns_hosts:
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
    probed = await asyncio.gather(
        *(
            _probe_wifi_host(ip, mac_hint, known_records, exclude_norms)
            for ip, mac_hint in mdns_hosts.items()
            if ip not in active_ips
        ),
        return_exceptions=True,
    )
    devices: list[dict[str, Any]] = []
    seen_norms: set[str] = set(exclude_norms)
    for item in probed:
        if isinstance(item, dict) and item.get("udid"):
            norm = _norm_udid(item["udid"])
            if norm not in seen_norms:
                seen_norms.add(norm)
                devices.append(item)
    _LAST_WIFI_SCAN = (time.monotonic(), [dict(d) for d in devices])
    return devices


async def _connect_lockdown(
    udid: str | None = None,
    connection_type: str | None = None,
    *,
    autopair: bool = False,
    timeout: float = 8.0,
):
    norm = _norm_udid(udid)
    # 1. Prefer USB / usbmuxd when available (always fastest and required for initial pairing)
    if connection_type != "Network":
        usbmux_timeout = 3.0 if (norm and norm in _WIFI_DEVICE_MAP and not autopair) else timeout
        try:
            return await asyncio.wait_for(
                lockdown.create_using_usbmux(
                    serial=udid,
                    autopair=autopair,
                    connection_type=connection_type,
                ),
                timeout=usbmux_timeout,
            )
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

    # 3. Cold Wi-Fi lookup (e.g. background 7-Day Shield scan after DHCP IP change)
    await _discover_direct_wifi_devices(exclude_norms=set(), force=True)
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
    async with await _connect_lockdown(udid, autopair=True, timeout=25.0) as client:
        paired = bool(getattr(client, "paired", False))
        if not paired:
            await asyncio.wait_for(client.pair(), timeout=20.0)
            paired = bool(getattr(client, "paired", True))
        name = str(await asyncio.wait_for(client.get_value(key="DeviceName"), timeout=5.0) or "iPhone")
        canonical_udid = str(getattr(client, "udid", None) or udid)
        if paired:
            _cache_pair_record(canonical_udid, getattr(client, "pair_record", None))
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
    for dev in mux_devices:
        serial = getattr(dev, "serial", "")
        norm = _norm_udid(serial)
        if not norm:
            continue
        conn = getattr(dev, "connection_type", "USB")
        if norm not in by_norm_serial or conn == "USB":
            by_norm_serial[norm] = dev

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

    usb_task = (
        asyncio.gather(*(_bounded_probe(dev) for dev in by_norm_serial.values()))
        if by_norm_serial
        else asyncio.sleep(0, result=[])
    )
    # Never open a second TcpLockdownClient to a device actively installing/uploading over Wi-Fi
    exclude_wifi = set(by_norm_serial.keys()) | set(_ACTIVE_WIFI_OPS)
    wifi_task = _discover_direct_wifi_devices(exclude_norms=exclude_wifi)
    mux_results, direct_wifi_results = await asyncio.gather(usb_task, wifi_task)

    # Include cached telemetry for any Wi-Fi device currently mid-transfer so the UI stays rock-steady
    active_cached = [
        dict(_LAST_DEVICE_INFO[norm])
        for norm in _ACTIVE_WIFI_OPS
        if norm not in by_norm_serial and norm in _LAST_DEVICE_INFO
    ]

    # Merge preferring USB/usbmuxd entries over direct Wi-Fi for the same normalized UDID
    merged: dict[str, dict[str, Any]] = {}
    for dev in list(mux_results) + list(direct_wifi_results) + active_cached:
        norm = _norm_udid(dev.get("udid"))
        if not norm:
            continue
        if norm not in merged or (dev.get("connection_type") == "USB" and merged[norm].get("connection_type") != "USB"):
            merged[norm] = dev

    results = list(merged.values())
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


async def get_installed_apps_and_profiles(udid: str, *, force: bool = False) -> dict[str, Any]:
    """Return user apps on the device merged with real provisioning profile expirations from misagent."""
    norm = _norm_udid(udid)
    cached_entry = _LAST_APPS_CACHE.get(norm)
    # Never open a competing TcpLockdownClient heartbeat while an upload/install is active on this device
    if norm in _ACTIVE_WIFI_OPS and cached_entry is not None:
        return dict(cached_entry[1])
    # Reuse recent Wi-Fi apps snapshot (45s TTL) so 15s UI polling doesn't repeatedly wake the iPhone's Wi-Fi radio
    is_wifi_device = norm in _WIFI_DEVICE_MAP
    if not force and is_wifi_device and cached_entry is not None:
        if (time.monotonic() - cached_entry[0]) < _WIFI_APPS_TTL_SECONDS:
            return dict(cached_entry[1])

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
            if not prev or ((p.get("remaining_seconds") or 0) > (prev.get("remaining_seconds") or 0)):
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

    result = {
        "udid": udid,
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
) -> None:
    """
    Install a signed .ipa onto the connected iOS device over USB or Wi-Fi.
    Uses ONE single Lockdown client (so TcpLockdownClient's internal Marco/Polo heartbeat is
    never disturbed by a competing client), guards against concurrent Wi-Fi polling, streams in
    256 KB AFC chunks with byte-offset resume, and cleans up staging files safely.
    """
    ipa_file = Path(signed_ipa_path)
    if not ipa_file.is_file():
        raise FileNotFoundError(f"Signed IPA not found: {ipa_file}")

    size_mb = ipa_file.stat().st_size / (1024 * 1024)
    upload_timeout_s = max(300.0, min(1500.0, 120.0 + size_mb * 3.0))
    install_timeout_s = max(300.0, min(900.0, 180.0 + size_mb * 1.0))

    remote_dir = "/PublicStaging/signforge"
    remote_path = f"{remote_dir}/{uuid.uuid4().hex}.ipa"
    norm = _norm_udid(udid)
    deadline = time.monotonic() + upload_timeout_s

    def _handler(pct: int) -> None:
        if progress_cb:
            try:
                progress_cb(int(pct))
            except Exception:
                pass

    _ACTIVE_WIFI_OPS.add(norm)
    try:
        max_attempts = 3
        last_exc: Exception | None = None
        for attempt in range(1, max_attempts + 1):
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
                    # PackageType="Developer" matches Xcode/AltServer for sideloaded IPAs on iOS 17-27!
                    try:
                        async with InstallationProxyService(client) as installer:
                            await asyncio.wait_for(
                                installer.send_package(
                                    "Install",
                                    {"PackageType": "Developer"},
                                    _handler,
                                    remote_path,
                                ),
                                timeout=install_timeout_s,
                            )
                    finally:
                        # Phase 3: Best-effort staging cleanup (never masks a successful install)
                        try:
                            async with AfcService(client) as afc_clean:
                                await asyncio.wait_for(afc_clean.rm_single(remote_path, force=True), timeout=8.0)
                        except Exception:
                            pass
                    return
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                last_exc = exc
                # Retry ONLY transient transport/network disconnects (never iOS app/signing errors)
                err_low = str(exc).lower()
                is_transient = isinstance(exc, (OSError, ConnectionError, TimeoutError, asyncio.IncompleteReadError)) or any(
                    k in err_low for k in ("terminated abruptly", "connection", "broken pipe", "reset", "timed out")
                )
                if is_transient and attempt < max_attempts and time.monotonic() < deadline - 10.0:
                    await asyncio.sleep(min(2.0, 0.8 * attempt))
                    continue
                raise

        if last_exc:
            raise last_exc
    finally:
        _ACTIVE_WIFI_OPS.discard(norm)
        # Invalidate cached apps/profiles so UI immediately reflects newly installed/renewed expiry
        _LAST_APPS_CACHE.pop(norm, None)


async def uninstall_app(udid: str, bundle_id: str) -> None:
    norm = _norm_udid(udid)
    _ACTIVE_WIFI_OPS.add(norm)
    try:
        async with await _connect_lockdown(udid) as client:
            async with InstallationProxyService(client) as installer:
                await asyncio.wait_for(installer.uninstall(bundle_id), timeout=60.0)
    finally:
        _ACTIVE_WIFI_OPS.discard(norm)
        _LAST_APPS_CACHE.pop(norm, None)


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
