from __future__ import annotations

import asyncio
import json
import socket
import subprocess
from pathlib import Path
from typing import Any

from .anisette import get_private_identity_status, probe_anisette_servers
from .config import APPLE_ROOTS_PEM, APPLE_WWDR_G3_PEM, find_signer_binary
from .db import db


def _check_usbmuxd_port() -> dict[str, Any]:
    try:
        with socket.create_connection(("127.0.0.1", 27015), timeout=1.5):
            return {
                "id": "usbmuxd",
                "title_en": "Apple Mobile Device Socket (usbmuxd)",
                "title_ar": "خدمة الاتصال بالأجهزة (usbmuxd)",
                "status": "ok",
                "detail_en": "Listening on 127.0.0.1:27015",
                "detail_ar": "نشط ويستجيب على المنفذ 127.0.0.1:27015",
            }
    except OSError:
        return {
            "id": "usbmuxd",
            "title_en": "Apple Mobile Device Socket (usbmuxd)",
            "title_ar": "خدمة الاتصال بالأجهزة (usbmuxd)",
            "status": "error",
            "detail_en": "Port 27015 is closed. Open iTunes or install the direct Apple iTunes driver.",
            "detail_ar": "المنفذ 27015 مغلق. افتح iTunes أو ثبّت تعريفات Apple الرسمية المباشرة.",
        }


def _check_itunes_install() -> dict[str, Any]:
    direct_paths = [
        Path(r"C:\Program Files\Common Files\Apple\Mobile Device Support\AppleMobileDeviceService.exe"),
        Path(r"C:\Program Files (x86)\Common Files\Apple\Mobile Device Support\AppleMobileDeviceService.exe"),
        Path(r"C:\Program Files\iTunes\iTunes.exe"),
    ]
    has_direct = any(p.is_file() for p in direct_paths)
    if has_direct:
        return {
            "id": "itunes",
            "title_en": "Apple Mobile Device Drivers",
            "title_ar": "تعريفات Apple / iTunes",
            "status": "ok",
            "detail_en": "Direct Apple Mobile Device Support installation detected.",
            "detail_ar": "تم العثور على النسخة الرسمية المباشرة من تعريفات Apple.",
        }

    # Check if Microsoft Store iTunes is installed
    has_store = False
    try:
        proc = subprocess.run(
            [
                "powershell",
                "-NoProfile",
                "-Command",
                "(Get-AppxPackage -Name '*AppleInc.iTunes*' -ErrorAction SilentlyContinue).Count",
            ],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        has_store = proc.stdout.strip().isdigit() and int(proc.stdout.strip()) > 0
    except Exception:
        pass

    if has_store:
        return {
            "id": "itunes",
            "title_en": "Apple Mobile Device Drivers",
            "title_ar": "تعريفات Apple / iTunes",
            "status": "warning",
            "detail_en": "Microsoft Store iTunes detected. Keep iTunes open in the background, or install the direct web iTunes for always-on USB/Wi-Fi detection.",
            "detail_ar": "مثبّت نسخة Microsoft Store من iTunes. اترك iTunes مفتوحاً في الخلفية، أو ثبّت النسخة المباشرة من Apple لتعريف دائم بدون فتح iTunes.",
            "action_url": "https://www.apple.com/itunes/download/win64",
            "action_label_en": "Direct Apple iTunes 64-bit",
            "action_label_ar": "تحميل iTunes الرسمي المباشر",
        }

    return {
        "id": "itunes",
        "title_en": "Apple Mobile Device Drivers",
        "title_ar": "تعريفات Apple / iTunes",
        "status": "error",
        "detail_en": "iTunes / Apple Mobile Device drivers not found. Install direct 64-bit iTunes from apple.com.",
        "detail_ar": "تعريفات iTunes غير مثبتة. ثبّت نسخة iTunes 64-bit المباشرة من موقع Apple.",
        "action_url": "https://www.apple.com/itunes/download/win64",
        "action_label_en": "Download Apple iTunes 64-bit",
        "action_label_ar": "تحميل iTunes الرسمي 64-bit",
    }


def _check_usb_pnp() -> dict[str, Any]:
    try:
        proc = subprocess.run(
            [
                "powershell",
                "-NoProfile",
                "-Command",
                "Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match 'VID_05AC' } | Select-Object Status, FriendlyName | ConvertTo-Json -Compress",
            ],
            capture_output=True,
            text=True,
            timeout=6,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        raw = proc.stdout.strip()
        if not raw:
            return {
                "id": "usb",
                "title_en": "Apple USB Hardware",
                "title_ar": "اتصال USB بالآيفون",
                "status": "warning",
                "detail_en": "No Apple USB device currently connected.",
                "detail_ar": "لا يوجد جهاز Apple متصل حالياً عبر كابل USB.",
            }
        parsed = json.loads(raw)
        items = parsed if isinstance(parsed, list) else [parsed]
        ok_count = sum(1 for i in items if i.get("Status") == "OK")
        return {
            "id": "usb",
            "title_en": "Apple USB Hardware",
            "title_ar": "اتصال USB بالآيفون",
            "status": "ok" if ok_count > 0 else "warning",
            "detail_en": f"{ok_count}/{len(items)} Apple USB interfaces healthy (VID_05AC).",
            "detail_ar": f"تم التعرف على {ok_count} من أصل {len(items)} واجهات Apple USB بنجاح.",
        }
    except Exception as exc:
        return {
            "id": "usb",
            "title_en": "Apple USB Hardware",
            "title_ar": "اتصال USB بالآيفون",
            "status": "warning",
            "detail_en": f"Could not query PnP devices: {exc}",
            "detail_ar": f"تعذر فحص أجهزة USB: {exc}",
        }


def _check_signer_binary() -> dict[str, Any]:
    kind, path = find_signer_binary()
    if not kind or not path:
        return {
            "id": "signer",
            "title_en": "Native Code-Signing Engine",
            "title_ar": "محرك التوقيع الأصلي (rcodesign / zsign)",
            "status": "error",
            "detail_en": "No native signer binary found in bin/ or PATH.",
            "detail_ar": "لم يتم العثور على محرك التوقيع في مجلد bin أو المسار.",
        }
    version_text = kind
    try:
        proc = subprocess.run(
            [path, "--version"],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        out = (proc.stdout or proc.stderr or "").strip().splitlines()
        if out:
            version_text = out[0]
    except Exception:
        pass

    return {
        "id": "signer",
        "title_en": "Native Code-Signing Engine",
        "title_ar": "محرك التوقيع الأصلي",
        "status": "ok",
        "detail_en": f"{version_text} ({path})",
        "detail_ar": f"جاهز للعمل: {version_text}",
        "binary_kind": kind,
        "binary_path": path,
    }


def _check_apple_certs() -> dict[str, Any]:
    has_roots = APPLE_ROOTS_PEM.is_file()
    has_wwdr = APPLE_WWDR_G3_PEM.is_file()
    if has_roots and has_wwdr:
        return {
            "id": "apple_certs",
            "title_en": "Apple Root CA & WWDR G3 Chain",
            "title_ar": "شهادات ثقة Apple Root و WWDR G3",
            "status": "ok",
            "detail_en": "Bundled Apple Root CAs (strict TLS) and WWDR G3 intermediate signing CA verified.",
            "detail_ar": "شهادات Apple Root CA (اتصال TLS مشفّر) وشهادة WWDR G3 الوسيطة لتوقيع iOS جاهزة.",
        }
    return {
        "id": "apple_certs",
        "title_en": "Apple Root CA & WWDR G3 Chain",
        "title_ar": "شهادات ثقة Apple Root و WWDR G3",
        "status": "error",
        "detail_en": f"Missing required Apple certificates (roots={has_roots}, wwdr_g3={has_wwdr}).",
        "detail_ar": "بعض شهادات ثقة Apple مفقودة من مجلد المحرك.",
    }


def _check_private_v3_identity() -> dict[str, Any]:
    ident = get_private_identity_status()
    if ident.get("provisioned"):
        dev_id = str(ident.get("device_id") or "")
        return {
            "id": "private_v3",
            "title_en": "Private Per-PC Anisette v3 Identity",
            "title_ar": "هوية Anisette v3 الحصرية لجهازك",
            "status": "ok",
            "detail_en": f"Exclusive ADI identity active ({dev_id[:18]}...) via {ident.get('server_url')}",
            "detail_ar": f"هوية ADI خاصة بجهازك مفعّلة ({dev_id[:18]}...) عبر {ident.get('server_url')}",
        }
    return {
        "id": "private_v3",
        "title_en": "Private Per-PC Anisette v3 Identity",
        "title_ar": "هوية Anisette v3 الحصرية لجهازك",
        "status": "warning",
        "detail_en": "Not provisioned yet — will auto-provision on first Apple ID sign-in or via Accounts tab.",
        "detail_ar": "لم يتم تجهيزها بعد — سيتم توليدها تلقائياً عند أول تسجيل دخول أو من تبويب الحسابات.",
    }


async def run_diagnostics() -> dict[str, Any]:
    settings = db.get_settings()
    servers = settings.get("anisette_servers") or []
    preferred = settings.get("anisette_url")
    if preferred and preferred not in servers:
        servers = [preferred] + list(servers)

    usbmux_res, itunes_res, usb_res, signer_res, certs_res, priv_v3_res, anisette_res = await asyncio.gather(
        asyncio.to_thread(_check_usbmuxd_port),
        asyncio.to_thread(_check_itunes_install),
        asyncio.to_thread(_check_usb_pnp),
        asyncio.to_thread(_check_signer_binary),
        asyncio.to_thread(_check_apple_certs),
        asyncio.to_thread(_check_private_v3_identity),
        probe_anisette_servers(servers),
    )

    online_anisette = [s for s in anisette_res if s["status"] == "online"]
    anisette_check = {
        "id": "anisette",
        "title_en": "Anisette v3 Attestation Servers",
        "title_ar": "سيرفرات Anisette v3",
        "status": "ok" if online_anisette else "error",
        "detail_en": (
            f"{len(online_anisette)}/{len(anisette_res)} servers online (fastest: {online_anisette[0]['latency_ms']} ms)"
            if online_anisette
            else "No Anisette v3 servers reachable. Check your internet connection or custom server URL."
        ),
        "detail_ar": (
            f"{len(online_anisette)} من {len(anisette_res)} سيرفرات تعمل (الأسرع: {online_anisette[0]['latency_ms']} ms)"
            if online_anisette
            else "تعذر الوصول لأي سيرفر Anisette v3. تأكد من الاتصال بالإنترنت."
        ),
    }

    checks = [signer_res, certs_res, priv_v3_res, usbmux_res, itunes_res, usb_res, anisette_check]
    overall = "ok"
    if any(c["status"] == "error" for c in checks):
        overall = "error"
    elif any(c["status"] == "warning" for c in checks):
        overall = "warning"

    return {
        "overall": overall,
        "checks": checks,
        "anisette_servers": anisette_res,
    }
