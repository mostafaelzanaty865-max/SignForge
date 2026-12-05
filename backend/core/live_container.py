from __future__ import annotations

import asyncio
import os
import re
import uuid
import zipfile
from pathlib import Path
from typing import Any
from urllib.parse import urljoin, urlparse

import httpx

from .config import APP_VERSION, IPA_VAULT_DIR, PAIRINGS_DIR, ensure_app_dirs
from .device_manager import export_pairing_file

_ALLOWED_DOWNLOAD_HOSTS = {
    "github.com",
    "objects.githubusercontent.com",
    "release-assets.githubusercontent.com",
}
_MAX_ECOSYSTEM_IPA_BYTES = 512 * 1024 * 1024  # 512 MB safety cap

RECOMMENDED_ECOSYSTEM = [
    {
        "id": "signforge_allinone",
        "name": "SignForge All-in-One (Unlimited Container + Hybrid Signer)",
        "repo": "mostafaelzanaty865-max/SignForge",
        "summary_en": "Everything in ONE single IPA (1 slot): Unlimited native-speed iOS apps + 1-tap Home Screen icons (LiveContainer JIT-less engine) + built-in SignForge Mobile (PC Wi-Fi + Rust Zero-PC + Shortcuts Auto-Renew).",
        "summary_ar": "كل شيء في IPA واحد (خانة واحدة): تشغيل عدد غير محدود من التطبيقات بأداء الجهاز 100% + أيقونات مباشرة على الشاشة الرئيسية + SignForge Mobile مدمج للتجديد التلقائي بدون كمبيوتر وعبر Wi-Fi.",
        "release_url": "https://github.com/mostafaelzanaty865-max/SignForge/releases/latest",
        "default_ipa_name": "SignForge-AllInOne.ipa",
        "default_ipa_url": "https://github.com/mostafaelzanaty865-max/SignForge/releases/latest/download/SignForge-AllInOne.ipa",
    },
    {
        "id": "signforge_mobile",
        "name": "SignForge Mobile (Standalone Hybrid Companion)",
        "repo": "mostafaelzanaty865-max/SignForge",
        "summary_en": "Lightweight standalone SignForge iPhone app: 1-tap Wi-Fi renewal via SignForge PC (zero VPN) + embedded pure-Rust Zero-PC signer over LocalDevVPN, Repo Store, Shortcuts auto-renew & alerts.",
        "summary_ar": "نسخة SignForge Mobile المستقلة للآيفون: تجديد بضغطة زر عبر الكمبيوتر بدون VPN + محرك Rust مدمج للتجديد الذاتي بدون كمبيوتر، ومتجر السورسات والتنبيهات.",
        "release_url": "https://github.com/mostafaelzanaty865-max/SignForge/releases/latest",
        "default_ipa_name": "SignForge-iOS.ipa",
        "default_ipa_url": "https://github.com/mostafaelzanaty865-max/SignForge/releases/latest/download/SignForge-iOS.ipa",
    },
    {
        "id": "sidestore",
        "name": "SideStore",
        "repo": "SideStore/SideStore",
        "summary_en": "On-device IPA installer & automatic 7-day refresher over local WireGuard loopback — no PC required after initial setup.",
        "summary_ar": "مثبّت ومجدّد تطبيقات ذاتي على الآيفون عبر VPN محلي — ينهي الحاجة للكمبيوتر تماماً بعد أول مرة.",
        "release_url": "https://github.com/SideStore/SideStore/releases/latest",
        "default_ipa_name": "SideStore.ipa",
        "default_ipa_url": "https://github.com/SideStore/SideStore/releases/latest/download/SideStore.ipa",
    },
    {
        "id": "livecontainer",
        "name": "LiveContainer + SideStore",
        "repo": "LiveContainer/LiveContainer",
        "summary_en": "Runs unlimited iOS apps inside a single sideloaded container slot with built-in SideStore — eliminates Apple's 3-app free cap.",
        "summary_ar": "يشغّل عدداً غير محدود من التطبيقات داخل خانة تطبيق واحدة مع SideStore مدمج — يكسر قيد الـ 3 تطبيقات للحساب المجاني.",
        "release_url": "https://github.com/LiveContainer/LiveContainer/releases/latest",
        "default_ipa_name": "LiveContainer+SideStore.ipa",
        "default_ipa_url": "https://github.com/LiveContainer/LiveContainer/releases/latest/download/LiveContainer+SideStore.ipa",
    },
]


async def get_zeropc_status() -> dict[str, Any]:
    ensure_app_dirs()
    pairings = sorted(
        PAIRINGS_DIR.glob("*.mobiledevicepairing"),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    exported_files = [
        {
            "file_name": p.name,
            "file_path": str(p.resolve()),
            "size_bytes": p.stat().st_size,
        }
        for p in pairings[:10]
    ]

    latest_releases: list[dict[str, Any]] = []
    unique_repos = list(dict.fromkeys(item["repo"] for item in RECOMMENDED_ECOSYSTEM))
    repo_releases: dict[str, dict[str, Any] | None] = {}

    async with httpx.AsyncClient(timeout=10.0, follow_redirects=True, max_redirects=5) as client:
        async def _fetch_repo(repo_slug: str) -> tuple[str, dict[str, Any] | None]:
            try:
                r = await client.get(
                    f"https://api.github.com/repos/{repo_slug}/releases/latest",
                    headers={"Accept": "application/vnd.github+json", "User-Agent": f"SignForge/{APP_VERSION}"},
                )
                if r.status_code == 200:
                    data = r.json()
                    if isinstance(data, dict):
                        return repo_slug, data
            except Exception:
                pass
            return repo_slug, None

        fetched = await asyncio.gather(*(_fetch_repo(slug) for slug in unique_repos))
        repo_releases = dict(fetched)

    for item in RECOMMENDED_ECOSYSTEM:
        entry = dict(item)
        entry["ipa_name"] = item.get("default_ipa_name")
        entry["ipa_download_url"] = item.get("default_ipa_url")
        data = repo_releases.get(item["repo"])
        if data:
            entry["latest_tag"] = data.get("tag_name")
            assets = [
                a for a in (data.get("assets") or []) if str(a.get("name", "")).lower().endswith(".ipa")
            ]
            ipa_asset = None
            desired_name = str(item.get("default_ipa_name") or "").lower()
            if desired_name:
                ipa_asset = next((a for a in assets if str(a.get("name", "")).lower() == desired_name), None)
            if not ipa_asset and item["id"] == "livecontainer":
                # Prefer combined LiveContainer+SideStore IPA when published (1 slot for both!)
                ipa_asset = next((a for a in assets if "sidestore" in str(a.get("name", "")).lower()), None)
            if not ipa_asset and assets and item["id"] not in ("signforge_allinone", "signforge_mobile"):
                ipa_asset = assets[0]
            if ipa_asset:
                entry["ipa_name"] = ipa_asset.get("name")
                entry["ipa_download_url"] = ipa_asset.get("browser_download_url")
                entry["ipa_size_bytes"] = ipa_asset.get("size")
        latest_releases.append(entry)

    return {
        "exported_pairings": exported_files,
        "ecosystem": latest_releases,
    }


def _validate_download_url(target_url: str) -> None:
    parsed = urlparse(target_url)
    if parsed.scheme != "https" or (parsed.hostname or "").lower() not in _ALLOWED_DOWNLOAD_HOSTS:
        raise ValueError("Ecosystem IPA downloads are restricted to official GitHub release URLs")


async def download_ecosystem_ipa(url: str, filename: str) -> dict[str, Any]:
    ensure_app_dirs()
    _validate_download_url(url)

    raw_name = Path(filename or "ecosystem.ipa").name
    stem = re.sub(r"[^A-Za-z0-9._+-]+", "_", Path(raw_name).stem).strip("._") or "ecosystem"
    safe_name = f"{stem[:80]}.ipa"
    dest = (IPA_VAULT_DIR / safe_name).resolve()
    if not dest.is_relative_to(IPA_VAULT_DIR.resolve()):
        raise ValueError("Invalid target filename")

    tmp_dest = IPA_VAULT_DIR / f".{stem[:40]}_{uuid.uuid4().hex[:8]}.part"

    async def _check_redirect(response: httpx.Response) -> None:
        if response.is_redirect and "location" in response.headers:
            next_url = urljoin(str(response.url), response.headers["location"])
            _validate_download_url(next_url)

    total = 0
    try:
        async with httpx.AsyncClient(
            timeout=120.0,
            follow_redirects=True,
            event_hooks={"response": [_check_redirect]},
        ) as client:
            async with client.stream("GET", url, headers={"User-Agent": f"SignForge/{APP_VERSION}"}) as resp:
                resp.raise_for_status()
                _validate_download_url(str(resp.url))
                with tmp_dest.open("wb") as fp:
                    async for chunk in resp.aiter_bytes(chunk_size=131072):
                        total += len(chunk)
                        if total > _MAX_ECOSYSTEM_IPA_BYTES:
                            raise ValueError("Downloaded IPA exceeds 512 MB safety limit")
                        fp.write(chunk)

        if not zipfile.is_zipfile(tmp_dest):
            raise ValueError("Downloaded file is not a valid IPA archive")
        os.replace(tmp_dest, dest)
    except Exception:
        tmp_dest.unlink(missing_ok=True)
        raise

    return {
        "file_name": dest.name,
        "file_path": str(dest.resolve()),
        "size_bytes": dest.stat().st_size,
    }


async def generate_device_pairing(udid: str) -> dict[str, Any]:
    return await export_pairing_file(udid, PAIRINGS_DIR)
