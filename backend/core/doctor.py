from __future__ import annotations

import asyncio
import json
import os
import socket
import subprocess
import sys
from pathlib import Path
from typing import Any

from .anisette import get_private_identity_status, probe_anisette_servers
from .config import APPLE_ROOTS_PEM, APPLE_WWDR_G3_PEM, find_signer_binary
from .db import db


def _check_usbmuxd_port() -> dict[str, Any]:
    if sys.platform != "win32":
        sock_path = Path("/var/run/usbmuxd")
        if sock_path.exists():
            try:
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
                    s.settimeout(1.5)
                    s.connect(str(sock_path))
                return {
                    "id": "usbmuxd",
                    "title_en": "Apple Mobile Device Socket (usbmuxd)",
                    "title_ar": "خدمة الاتصال بالأجهزة (usbmuxd)",
                    "status": "ok",
                    "detail_en": "Connected to /var/run/usbmuxd",
                    "detail_ar": "نشط ويستجيب عبر /var/run/usbmuxd",
                }
            except OSError:
                pass
        return {
            "id": "usbmuxd",
            "title_en": "Apple Mobile Device Socket (usbmuxd)",
            "title_ar": "خدمة الاتصال بالأجهزة (usbmuxd)",
            "status": "error",
            "detail_en": (
                "/var/run/usbmuxd is unavailable. Install and start `usbmuxd` (e.g. `sudo systemctl start usbmuxd`)."
                if sys.platform.startswith("linux")
                else "/var/run/usbmuxd is unavailable. Restart macOS or verify Apple Mobile Device service."
            ),
            "detail_ar": "المقبس /var/run/usbmuxd غير متاح. تأكد من تشغيل خدمة usbmuxd.",
        }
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


def _query_service_status(service_name: str) -> str | None:
    """Return 'Running', 'Stopped', etc. for a Windows service via sc.exe, or None if not installed."""
    try:
        proc = subprocess.run(
            ["sc.exe", "query", service_name],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=3,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        if proc.returncode != 0:
            return None
        out = proc.stdout or ""
        if "RUNNING" in out:
            return "Running"
        if "STOPPED" in out:
            return "Stopped"
        return "Installed"
    except Exception:
        return None


def _check_itunes_install() -> dict[str, Any]:
    if sys.platform == "darwin":
        return {
            "id": "itunes",
            "title_en": "Apple Mobile Device Drivers",
            "title_ar": "تعريفات Apple / iTunes",
            "status": "ok",
            "detail_en": "macOS native Apple Mobile Device framework active.",
            "detail_ar": "تعريفات Apple المدمجة في macOS نشطة تلقائياً.",
        }
    if sys.platform != "win32":
        has_usbmuxd = Path("/var/run/usbmuxd").exists()
        return {
            "id": "itunes",
            "title_en": "Apple Mobile Device Drivers (usbmuxd)",
            "title_ar": "تعريفات Apple (usbmuxd)",
            "status": "ok" if has_usbmuxd else "warning",
            "detail_en": (
                "Linux usbmuxd daemon detected."
                if has_usbmuxd
                else "Install `usbmuxd` and `libimobiledevice` for USB iPhone connectivity on Linux."
            ),
            "detail_ar": (
                "خدمة usbmuxd تعمل على Linux."
                if has_usbmuxd
                else "ثبّت حزمة usbmuxd على Linux للاتصال بالآيفون عبر USB."
            ),
        }
    pf = os.environ.get("ProgramFiles", r"C:\Program Files")
    pf86 = os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")
    cpf = os.environ.get("CommonProgramFiles", str(Path(pf) / "Common Files"))
    cpf86 = os.environ.get("CommonProgramFiles(x86)", str(Path(pf86) / "Common Files"))
    direct_paths = [
        Path(cpf) / "Apple" / "Mobile Device Support" / "AppleMobileDeviceService.exe",
        Path(cpf86) / "Apple" / "Mobile Device Support" / "AppleMobileDeviceService.exe",
        Path(pf) / "iTunes" / "iTunes.exe",
    ]
    has_direct = any(p.is_file() for p in direct_paths)
    amds_state = _query_service_status("Apple Mobile Device Service")
    bonjour_state = _query_service_status("Bonjour Service")

    # Fast local filesystem detection for Windows 11 Microsoft Store Apple Devices / iTunes
    packages_dir = Path(os.environ.get("LOCALAPPDATA") or "") / "Packages"
    has_apple_devices = packages_dir.is_dir() and any(packages_dir.glob("AppleInc.AppleDevices*"))
    has_store_itunes = packages_dir.is_dir() and any(packages_dir.glob("AppleInc.iTunes*"))

    if has_direct or amds_state == "Running":
        if amds_state and amds_state != "Running":
            return {
                "id": "itunes",
                "title_en": "Apple Mobile Device Drivers",
                "title_ar": "تعريفات Apple / iTunes",
                "status": "warning",
                "detail_en": f"Apple Mobile Device Service is installed but currently {amds_state}. Start it in Windows Services.",
                "detail_ar": f"خدمة Apple Mobile Device Service مثبتة ولكن حالتها حالياً ({amds_state}). شغّلها من خدمات ويندوز.",
            }
        source_en = "Apple Devices app" if (has_apple_devices and not has_direct) else "Direct Apple Mobile Device Support"
        source_ar = "تطبيق Apple Devices" if (has_apple_devices and not has_direct) else "النسخة الرسمية المباشرة من تعريفات Apple"
        bonjour_en = f" · Bonjour: {bonjour_state}" if bonjour_state else " · SignForge native Wi-Fi mDNS active"
        bonjour_ar = f" · Bonjour: {bonjour_state}" if bonjour_state else " · اكتشاف Wi-Fi المباشر مفعّل"
        return {
            "id": "itunes",
            "title_en": "Apple Mobile Device Drivers",
            "title_ar": "تعريفات Apple / iTunes",
            "status": "ok",
            "detail_en": f"{source_en} running{bonjour_en}.",
            "detail_ar": f"{source_ar} شغالة{bonjour_ar}.",
        }

    if has_apple_devices:
        return {
            "id": "itunes",
            "title_en": "Apple Mobile Device Drivers",
            "title_ar": "تعريفات Apple / iTunes",
            "status": "ok",
            "detail_en": "Microsoft Store Apple Devices app detected. Plug in once via USB; SignForge handles Wi-Fi natively.",
            "detail_ar": "تطبيق Apple Devices مثبت. وصّل الآيفون مرة واحدة بالـ USB، و SignForge سيتولى الـ Wi-Fi مباشرة.",
        }

    if has_store_itunes:
        return {
            "id": "itunes",
            "title_en": "Apple Mobile Device Drivers",
            "title_ar": "تعريفات Apple / iTunes",
            "status": "warning",
            "detail_en": "Microsoft Store iTunes detected. Keep it open during USB pairing, or install Apple's direct 64-bit iTunes for an always-on background USB service.",
            "detail_ar": "مثبّت نسخة Microsoft Store من iTunes. اتركه مفتوحاً أثناء الاقتران بالـ USB، أو ثبّت النسخة المباشرة من Apple لخدمة خلفية دائمة.",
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
    if sys.platform != "win32":
        return {
            "id": "usb",
            "title_en": "Apple USB Hardware",
            "title_ar": "اتصال USB بالآيفون",
            "status": "ok" if Path("/var/run/usbmuxd").exists() else "warning",
            "detail_en": "Managed natively by system usbmuxd daemon.",
            "detail_ar": "يُدار تلقائياً عبر خدمة usbmuxd في النظام.",
        }
    try:
        proc = subprocess.run(
            [
                "powershell",
                "-NoProfile",
                "-Command",
                "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match 'VID_05AC' } | Select-Object Status, FriendlyName | ConvertTo-Json -Compress",
            ],
            capture_output=True,
            text=True,
            encoding="utf-8-sig",
            errors="replace",
            timeout=6,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        if proc.returncode != 0:
            raise RuntimeError((proc.stderr or f"PowerShell exited with code {proc.returncode}").strip()[:120])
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
        items = parsed if isinstance(parsed, list) else ([parsed] if isinstance(parsed, dict) else [])
        ok_count = sum(1 for i in items if isinstance(i, dict) and i.get("Status") == "OK")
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
            encoding="utf-8",
            errors="replace",
            timeout=5,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        if proc.returncode != 0:
            return {
                "id": "signer",
                "title_en": "Native Code-Signing Engine",
                "title_ar": "محرك التوقيع الأصلي",
                "status": "error",
                "detail_en": f"{kind} failed to execute (exit {proc.returncode}). Missing Visual C++ runtime DLLs?",
                "detail_ar": f"تعذر تشغيل محرك التوقيع {kind} (رمز الخروج {proc.returncode}).",
                "binary_kind": kind,
                "binary_path": path,
            }
        out = (proc.stdout or proc.stderr or "").strip().splitlines()
        if out:
            version_text = out[0]
    except Exception as exc:
        return {
            "id": "signer",
            "title_en": "Native Code-Signing Engine",
            "title_ar": "محرك التوقيع الأصلي",
            "status": "error",
            "detail_en": f"Could not execute {kind}: {exc}",
            "detail_ar": f"تعذر تشغيل {kind}: {exc}",
            "binary_kind": kind,
            "binary_path": path,
        }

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


def _is_valid_pem_cert_file(path: Path) -> bool:
    try:
        return path.is_file() and b"-----BEGIN CERTIFICATE-----" in path.read_bytes()
    except OSError:
        return False


def _check_apple_certs() -> dict[str, Any]:
    has_roots = _is_valid_pem_cert_file(APPLE_ROOTS_PEM)
    has_wwdr = _is_valid_pem_cert_file(APPLE_WWDR_G3_PEM)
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
    raw_servers = settings.get("anisette_servers")
    servers = list(raw_servers) if isinstance(raw_servers, list) else []
    preferred = settings.get("anisette_url")
    if isinstance(preferred, str) and preferred and preferred not in servers:
        servers = [preferred] + servers

    raw_results = await asyncio.gather(
        asyncio.to_thread(_check_usbmuxd_port),
        asyncio.to_thread(_check_itunes_install),
        asyncio.to_thread(_check_usb_pnp),
        asyncio.to_thread(_check_signer_binary),
        asyncio.to_thread(_check_apple_certs),
        asyncio.to_thread(_check_private_v3_identity),
        probe_anisette_servers(servers),
        return_exceptions=True,
    )

    def _safe_check(res: Any, cid: str, title_en: str, title_ar: str) -> dict[str, Any]:
        if isinstance(res, dict):
            return res
        return {
            "id": cid,
            "title_en": title_en,
            "title_ar": title_ar,
            "status": "error",
            "detail_en": f"Diagnostic error: {res}",
            "detail_ar": f"خطأ أثناء الفحص: {res}",
        }

    usbmux_res = _safe_check(raw_results[0], "usbmuxd", "Apple Mobile Device Socket (usbmuxd)", "خدمة الاتصال بالأجهزة (usbmuxd)")
    itunes_res = _safe_check(raw_results[1], "itunes", "Apple Mobile Device Drivers", "تعريفات Apple / iTunes")
    usb_res = _safe_check(raw_results[2], "usb", "Apple USB Hardware", "اتصال USB بالآيفون")
    signer_res = _safe_check(raw_results[3], "signer", "Native Code-Signing Engine", "محرك التوقيع الأصلي")
    certs_res = _safe_check(raw_results[4], "apple_certs", "Apple Root CA & WWDR G3 Chain", "شهادات ثقة Apple Root و WWDR G3")
    priv_v3_res = _safe_check(raw_results[5], "private_v3", "Private Per-PC Anisette v3 Identity", "هوية Anisette v3 الحصرية لجهازك")
    anisette_res = raw_results[6] if isinstance(raw_results[6], list) else []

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
