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

from core.device_manager import _LAST_DEVICE_INFO, _connect_lockdown, _wifi_op_guard, get_installed_apps_and_profiles, norm_udid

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
    clean_udid = (udid or "").strip()
    if not clean_udid:
        raise ValueError("udid is required to mount Developer Disk Image")
    async with _wifi_op_guard(clean_udid):
        async with await _connect_lockdown(clean_udid) as lockdown:
            return await ensure_ddi_mounted(lockdown)


def _gdb_checksum(payload: str) -> str:
    return f"{sum(payload.encode('ascii')) & 0xFF:02x}"


def _gdb_packet(payload: str) -> bytes:
    return f"${payload}#{_gdb_checksum(payload)}".encode("ascii")


def _extract_gdb_payload(reply: str) -> str:
    start = reply.find("$")
    if start == -1:
        return ""
    end = reply.find("#", start + 1)
    if end == -1:
        return reply[start + 1 :]
    return reply[start + 1 : end]


def _validate_attach_reply(pid: int, attach_reply: str) -> None:
    payload = _extract_gdb_payload(attach_reply).strip()
    if not payload or payload.startswith("E") or payload[0] not in ("T", "S"):
        raise RuntimeError(
            f"debugserver rejected vAttach for PID {pid}: {attach_reply.strip() or 'empty reply'}"
        )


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


async def _read_gdb_reply_async(service: Any, timeout: float = 4.0) -> str:
    chunks = bytearray()
    loop = asyncio.get_running_loop()
    deadline = loop.time() + timeout
    while len(chunks) < 4096:
        remaining = deadline - loop.time()
        if remaining <= 0:
            break
        try:
            data = await asyncio.wait_for(service.recv_any(), timeout=remaining)
        except asyncio.TimeoutError:
            break
        if not data:
            break
        chunks.extend(data)
        if b"#" in chunks and len(chunks) >= chunks.index(b"#") + 3:
            break
    return chunks.decode("ascii", errors="replace")


async def _gdb_attach_and_detach_async(service: Any, pid: int) -> None:
    await service.sendall(_gdb_packet("QStartNoAckMode"))
    ack_reply = await _read_gdb_reply_async(service, timeout=2.0)
    if _extract_gdb_payload(ack_reply) == "OK":
        await service.sendall(b"+")
    await service.sendall(_gdb_packet(f"vAttach;{pid:x}"))
    attach_reply = await _read_gdb_reply_async(service, timeout=4.0)
    _validate_attach_reply(pid, attach_reply)
    await service.sendall(_gdb_packet("D"))
    await _read_gdb_reply_async(service, timeout=2.0)


async def list_jit_apps(udid: str) -> dict[str, Any]:
    """Return user-installed / sideloaded apps on `udid` eligible for JIT enablement."""
    apps_resp = await get_installed_apps_and_profiles(udid)
    apps = apps_resp.get("apps") or []
    cached_dev = _LAST_DEVICE_INFO.get(norm_udid(udid), {})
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
        "device_name": apps_resp.get("device_name") or cached_dev.get("name"),
        "ios_version": apps_resp.get("ios_version") or cached_dev.get("ios_version"),
        "apps": candidates,
    }


def _gdb_attach_and_detach_sync(host: str, port: int, pid: int) -> None:
    sock = socket.create_connection((host, port), timeout=5.0)
    try:
        sock.sendall(_gdb_packet("QStartNoAckMode"))
        ack_reply = _read_gdb_reply_sync(sock, timeout=2.0)
        if _extract_gdb_payload(ack_reply) == "OK":
            sock.sendall(b"+")
        sock.sendall(_gdb_packet(f"vAttach;{pid:x}"))
        attach_reply = _read_gdb_reply_sync(sock, timeout=4.0)
        _validate_attach_reply(pid, attach_reply)
        sock.sendall(_gdb_packet("D"))
        _read_gdb_reply_sync(sock, timeout=2.0)
    finally:
        sock.close()


async def _enable_jit_legacy_lockdown(lockdown: Any, bundle_id: str) -> dict[str, Any]:
    """Enable JIT on iOS 14–16 via Lockdown DVT ProcessControl + debugserver."""
    from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
    from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl

    async with DvtProvider(lockdown) as dvt:
        async with ProcessControl(dvt) as pc:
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

    async with service:
        await _gdb_attach_and_detach_async(service, pid)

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
    target_norm = norm_udid(udid)
    try:
        target_rsd = next(
            (d for d in devices if norm_udid(str(getattr(d, "udid", "") or "")) == target_norm),
            None,
        )
        if target_rsd is None:
            raise RuntimeError(
                "No active iOS 17–27 CoreDevice RSD tunnel detected on PC. "
                "Run `pymobiledevice3 remote tunneld` (Administrator/sudo) for PC JIT, "
                "OR tap 'Enable JIT' directly inside SignForge Mobile on your iPhone over LocalDevVPN (Zero-PC)!"
            )

        async with DvtProvider(target_rsd) as dvt:
            async with ProcessControl(dvt) as pc:
                pid = int(
                    await pc.launch(
                        bundle_id=bundle_id,
                        kill_existing=False,
                        start_suspended=True,
                    )
                )

        debug_port = int(target_rsd.get_service_port("com.apple.internal.dt.remote.debugproxy"))
        if hasattr(target_rsd, "create_service_connection"):
            debug_svc = await target_rsd.create_service_connection(debug_port)
            async with debug_svc:
                await _gdb_attach_and_detach_async(debug_svc, pid)
        else:
            host = target_rsd.service.address[0]
            await asyncio.to_thread(_gdb_attach_and_detach_sync, host, debug_port, pid)

        return {
            "ok": True,
            "bundle_id": bundle_id,
            "pid": pid,
            "method": "ios17_rsd_debugproxy",
            "detail": f"JIT (CS_DEBUGGED) armed on PID {pid} via CoreDevice RSD tunnel and cleanly detached.",
        }
    finally:
        for dev in devices:
            try:
                close_res = dev.close()
                if inspect.isawaitable(close_res):
                    await close_res
            except Exception:
                pass


async def enable_jit_for_app(udid: str, bundle_id: str) -> dict[str, Any]:
    """Arm hardware JIT (`CS_DEBUGGED`) for `bundle_id` on the connected iPhone."""
    clean_udid = (udid or "").strip()
    clean_bid = (bundle_id or "").strip()
    if not clean_udid or not clean_bid:
        raise ValueError("Both udid and bundle_id are required to enable JIT")

    async with _wifi_op_guard(clean_udid):
        async with await _connect_lockdown(clean_udid) as lockdown:
            # Auto-mount Apple Developer Disk Image (DDI) automatically so 1-tap JIT works out of the box
            await ensure_ddi_mounted(lockdown)
            ios_ver = str(getattr(lockdown, "product_version", "") or "")
            try:
                major = int(ios_ver.split(".")[0]) if ios_ver and ios_ver[0].isdigit() else 17
            except ValueError:
                major = 17

            if major >= 17:
                return await _enable_jit_ios17_coredevice(clean_udid, clean_bid)
            return await _enable_jit_legacy_lockdown(lockdown, clean_bid)
