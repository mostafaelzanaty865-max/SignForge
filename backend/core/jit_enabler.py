# Copyright (c) 2026 Mostafa Elzanaty
# SPDX-License-Identifier: GPL-3.0-or-later

"""SignForge 1-Tap JIT Enabler for iOS 14–27 (Desktop USB & Wi-Fi).

Enables hardware JIT (`CS_DEBUGGED`) on sideloaded apps (emulators, VMs,
scripting runtimes) by launching/attaching to the app via Apple's DVT
ProcessControl + DebugServer GDB Remote Serial Protocol (`vAttach` -> `D` detach).
"""

from __future__ import annotations

import asyncio
import inspect
import logging
import socket
from typing import Any

from core.device_manager import _connect_lockdown, get_installed_apps_and_profiles

logger = logging.getLogger("signforge.jit")


async def ensure_ddi_mounted(lockdown: Any) -> dict[str, Any]:
    """Best-effort auto-mount Apple Developer Disk Image (DDI) required for JIT / DVT."""
    try:
        from pymobiledevice3.services.mobile_image_mounter import auto_mount

        if inspect.iscoroutinefunction(auto_mount):
            await auto_mount(lockdown)
        else:
            await asyncio.to_thread(auto_mount, lockdown)
        return {"ok": True, "detail": "Developer Disk Image (DDI) verified / auto-mounted."}
    except Exception as exc:
        msg = str(exc)
        if "already mounted" in msg.lower() or "already_mounted" in msg.lower():
            return {"ok": True, "detail": "Developer Disk Image (DDI) already mounted."}
        logger.info("DDI auto-mount notice: %s", msg)
        return {"ok": False, "detail": msg}


async def mount_ddi_for_device(udid: str) -> dict[str, Any]:
    lockdown = await _connect_lockdown(udid.strip())
    return await ensure_ddi_mounted(lockdown)


def _gdb_checksum(payload: str) -> str:
    return f"{sum(payload.encode('ascii')) & 0xFF:02x}"


def _gdb_packet(payload: str) -> bytes:
    return f"${payload}#{_gdb_checksum(payload)}".encode("ascii")


def _read_gdb_reply_sync(sock: socket.socket, timeout: float = 4.0) -> str:
    sock.settimeout(timeout)
    chunks = bytearray()
    try:
        while len(chunks) < 4096:
            data = sock.recv(512)
            if not data:
                break
            chunks.extend(data)
            if b"#" in chunks and len(chunks) >= chunks.index(b"#") + 3:
                break
    except socket.timeout:
        pass
    return chunks.decode("ascii", errors="replace")


async def list_jit_apps(udid: str) -> dict[str, Any]:
    """Return user-installed / sideloaded apps on `udid` eligible for JIT enablement."""
    apps_resp = await get_installed_apps_and_profiles(udid)
    apps = apps_resp.get("apps") or []
    candidates: list[dict[str, Any]] = []
    for app in apps:
        bid = str(app.get("bundle_id") or "")
        if not bid or bid.startswith("com.apple."):
            continue
        candidates.append(
            {
                "bundle_id": bid,
                "display_name": str(app.get("display_name") or bid),
                "version": str(app.get("version") or "1.0"),
                "is_sideloaded": bool(app.get("is_sideloaded")),
                "signer_identity": app.get("signer_identity"),
            }
        )
    candidates.sort(key=lambda a: (not a["is_sideloaded"], a["display_name"].lower()))
    return {
        "ok": True,
        "udid": udid,
        "device_name": apps_resp.get("device_name"),
        "ios_version": apps_resp.get("ios_version"),
        "apps": candidates,
    }


def _gdb_attach_and_detach_sync(host: str, port: int, pid: int) -> None:
    sock = socket.create_connection((host, port), timeout=5.0)
    try:
        sock.sendall(_gdb_packet("QStartNoAckMode"))
        _read_gdb_reply_sync(sock, timeout=2.0)
        sock.sendall(_gdb_packet(f"vAttach;{pid:x}"))
        attach_reply = _read_gdb_reply_sync(sock, timeout=4.0)
        if "E" in attach_reply and "T" not in attach_reply:
            raise RuntimeError(f"Remote debugproxy rejected vAttach for PID {pid}: {attach_reply.strip()}")
        sock.sendall(_gdb_packet("D"))
        _read_gdb_reply_sync(sock, timeout=2.0)
    finally:
        sock.close()


async def _enable_jit_legacy_lockdown(lockdown: Any, bundle_id: str) -> dict[str, Any]:
    """Enable JIT on iOS 14–16 via Lockdown DVT ProcessControl + debugserver."""
    from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
    from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl

    async with DvtProvider(lockdown) as dvt:
        pc = ProcessControl(dvt)
        pid = int(
            await pc.launch(
                bundle_id=bundle_id,
                kill_existing=False,
                start_suspended=True,
            )
        )

    service = None
    for svc_name in (
        "com.apple.debugserver.DVTSecureSocketProxy",
        "com.apple.debugserver",
    ):
        try:
            service = await lockdown.start_lockdown_developer_service(svc_name)
            break
        except Exception:
            continue

    if service is None:
        raise RuntimeError(
            "Developer Disk Image (DDI) is not mounted or debugserver is unavailable on this device."
        )

    def _run_gdb() -> None:
        try:
            raw_sock = getattr(service, "socket", None)
            if raw_sock is None:
                raise RuntimeError("Debugserver service did not expose a raw socket")
            raw_sock.sendall(_gdb_packet("QStartNoAckMode"))
            _read_gdb_reply_sync(raw_sock, timeout=2.0)
            raw_sock.sendall(_gdb_packet(f"vAttach;{pid:x}"))
            attach_reply = _read_gdb_reply_sync(raw_sock, timeout=4.0)
            if "E" in attach_reply and "T" not in attach_reply:
                raise RuntimeError(f"debugserver rejected vAttach for PID {pid}: {attach_reply.strip()}")
            raw_sock.sendall(_gdb_packet("D"))
            _read_gdb_reply_sync(raw_sock, timeout=2.0)
        finally:
            try:
                service.close()
            except Exception:
                pass

    await asyncio.to_thread(_run_gdb)
    return {
        "ok": True,
        "bundle_id": bundle_id,
        "pid": pid,
        "method": "lockdown_debugserver",
        "detail": f"JIT (CS_DEBUGGED) armed on PID {pid} via Lockdown debugserver and cleanly detached.",
    }


async def _enable_jit_ios17_coredevice(udid: str, bundle_id: str) -> dict[str, Any]:
    """Enable JIT on iOS 17–27 via pymobiledevice3 CoreDevice / RemoteXPC tunnel if active."""
    try:
        from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
        from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl
        from pymobiledevice3.tunneld.api import get_tunneld_devices
    except Exception as exc:
        raise RuntimeError(f"pymobiledevice3 iOS 17+ RSD modules unavailable: {exc}") from exc

    devices = await get_tunneld_devices()
    target_rsd = next((d for d in devices if getattr(d, "udid", None) == udid), None)
    if target_rsd is None:
        raise RuntimeError(
            "No active iOS 17–27 CoreDevice RSD tunnel detected on PC. "
            "Run `pymobiledevice3 remote tunneld` (Administrator/sudo) for PC JIT, "
            "OR tap 'Enable JIT' directly inside SignForge Mobile on your iPhone over LocalDevVPN (Zero-PC)!"
        )

    async with DvtProvider(target_rsd) as dvt:
        pc = ProcessControl(dvt)
        pid = int(
            await pc.launch(
                bundle_id=bundle_id,
                kill_existing=False,
                start_suspended=True,
            )
        )

    debug_port = target_rsd.get_service_port("com.apple.internal.dt.remote.debugproxy")
    host = target_rsd.service.address[0]
    await asyncio.to_thread(_gdb_attach_and_detach_sync, host, int(debug_port), pid)

    return {
        "ok": True,
        "bundle_id": bundle_id,
        "pid": pid,
        "method": "ios17_rsd_debugproxy",
        "detail": f"JIT (CS_DEBUGGED) armed on PID {pid} via CoreDevice RSD tunnel and cleanly detached.",
    }


async def enable_jit_for_app(udid: str, bundle_id: str) -> dict[str, Any]:
    """Arm hardware JIT (`CS_DEBUGGED`) for `bundle_id` on the connected iPhone."""
    clean_udid = (udid or "").strip()
    clean_bid = (bundle_id or "").strip()
    if not clean_udid or not clean_bid:
        raise ValueError("Both udid and bundle_id are required to enable JIT")

    lockdown = await _connect_lockdown(clean_udid)
    # v2.0.0: Auto-mount Apple Developer Disk Image (DDI) automatically so 1-tap JIT works out of the box
    await ensure_ddi_mounted(lockdown)
    ios_ver = str(getattr(lockdown, "product_version", "") or "")
    try:
        major = int(ios_ver.split(".")[0]) if ios_ver and ios_ver[0].isdigit() else 17
    except ValueError:
        major = 17

    if major >= 17:
        return await _enable_jit_ios17_coredevice(clean_udid, clean_bid)
    return await _enable_jit_legacy_lockdown(lockdown, clean_bid)
