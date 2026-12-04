# Copyright (c) 2026 Mostafa Elzanaty
# SPDX-License-Identifier: GPL-3.0-or-later

"""Curated Official Open-Source iOS Repo Directory, JSON Source Fetcher & Smart Update Tracker.

Provides 100% legitimate open-source AltStore/SideStore repository discovery,
SSRF-hardened HTTPS fetching, and version-aware update detection for installed
sideloaded & Container apps while preserving all app data on in-place upgrades.
"""

from __future__ import annotations

import ipaddress
import json
import re
import socket
import urllib.parse
from typing import Any

import httpx

# Curated 100% open-source & official developer iOS repositories (zero piracy)
CURATED_OPEN_SOURCE_REPOS: list[dict[str, str]] = [
    {
        "id": "altstore-official",
        "name": "AltStore Official",
        "url": "https://apps.altstore.io",
        "category": "Official & Emulators",
        "summary_en": "Official AltStore catalog including Delta Emulator, Clip, and verified open-source apps.",
        "summary_ar": "دليل AltStore الرسمي ويضم محاكي Delta وتطبيقات مفتوحة المصدر موثّقة.",
    },
    {
        "id": "sidestore-community",
        "name": "SideStore Community",
        "url": "https://community-apps.sidestore.io/sidecommunity.json",
        "category": "Open-Source Apps",
        "summary_en": "Curated open-source utilities, emulators, and community iOS projects maintained by SideStore.",
        "summary_ar": "مجموعة منتقاة من التطبيقات والأدوات والمحاكيات مفتوحة المصدر بإشراف SideStore.",
    },
    {
        "id": "utm-official",
        "name": "UTM Virtual Machines",
        "url": "https://alt.getutm.app",
        "category": "Virtualization & JIT",
        "summary_en": "Official UTM & UTM SE open-source QEMU virtual machine releases for iOS (JIT-ready).",
        "summary_ar": "إصدارات UTM الرسمية مفتوحة المصدر لتشغيل أنظمة التشغيل الافتراضية على الآيفون (تدعم JIT).",
    },
    {
        "id": "provenance-official",
        "name": "Provenance Emulator",
        "url": "https://provenance-emu.com/apps.json",
        "category": "Emulators & JIT",
        "summary_en": "Multi-system open-source retro gaming emulator directly from the Provenance team.",
        "summary_ar": "محاكي ألعاب كلاسيكية متعدد الأنظمة مفتوح المصدر مباشرة من فريق Provenance.",
    },
]

_TEAM_SUFFIX_RE = re.compile(r"\.[A-Za-z0-9]{10}$")
_NUM_SEG_RE = re.compile(r"\d+")


def normalize_bundle_id(bundle_id: str) -> str:
    """Strip a Free Personal Team 10-char suffix (e.g. `.ABC123DEF4`) for update matching."""
    cleaned = (bundle_id or "").strip().lower()
    return _TEAM_SUFFIX_RE.sub("", cleaned)


def parse_version_tuple(version: str) -> tuple[int, ...]:
    """Parse version strings like `v1.5.0-beta2` or `2.14.3` into comparable numeric tuples."""
    cleaned = (version or "").strip().lstrip("vV")
    nums = [int(m.group(0)) for m in _NUM_SEG_RE.finditer(cleaned)]
    return tuple(nums) if nums else (0,)


def is_newer_version(installed_version: str, candidate_version: str) -> bool:
    """Return True strictly when `candidate_version` is newer than `installed_version`."""
    cur = list(parse_version_tuple(installed_version))
    cand = list(parse_version_tuple(candidate_version))
    max_len = max(len(cur), len(cand))
    cur.extend([0] * (max_len - len(cur)))
    cand.extend([0] * (max_len - len(cand)))
    return tuple(cand) > tuple(cur)


def validate_public_https_url(url: str) -> str:
    """Enforce HTTPS and reject loopback/private/link-local hosts (SSRF guard)."""
    cleaned = (url or "").strip()
    parsed = urllib.parse.urlparse(cleaned)
    if parsed.scheme != "https" or not parsed.hostname:
        raise ValueError("Repository URL must use https:// with a valid hostname")
    host = parsed.hostname.lower()
    if host in ("localhost", "localhost.localdomain") or host.endswith(".local"):
        raise ValueError("Localhost / mDNS repository URLs are not permitted")
    try:
        infos = socket.getaddrinfo(host, parsed.port or 443, type=socket.SOCK_STREAM)
    except socket.gaierror as exc:
        raise ValueError(f"Could not resolve repository host '{host}': {exc}") from exc
    for _fam, _type, _proto, _canon, sockaddr in infos:
        ip = ipaddress.ip_address(sockaddr[0])
        if not ip.is_global:
            raise ValueError(f"Repository host '{host}' resolves to a non-public IP ({ip})")
    return cleaned


def _extract_latest_app_entry(raw_app: dict[str, Any]) -> dict[str, Any] | None:
    name = str(raw_app.get("name") or "").strip()
    bid = str(raw_app.get("bundleIdentifier") or raw_app.get("bundleID") or "").strip()
    if not name or not bid:
        return None

    versions = raw_app.get("versions") if isinstance(raw_app.get("versions"), list) else []
    latest_ver_obj = versions[0] if versions and isinstance(versions[0], dict) else {}

    version = str(latest_ver_obj.get("version") or raw_app.get("version") or "1.0").strip()
    download_url = str(latest_ver_obj.get("downloadURL") or raw_app.get("downloadURL") or "").strip()
    size = int(latest_ver_obj.get("size") or raw_app.get("size") or 0)
    version_date = str(latest_ver_obj.get("date") or raw_app.get("versionDate") or "").strip()

    if not download_url.startswith("https://"):
        return None

    return {
        "name": name,
        "bundle_id": bid,
        "developer": str(raw_app.get("developerName") or "").strip(),
        "subtitle": str(raw_app.get("subtitle") or raw_app.get("localizedDescription") or "").strip()[:180],
        "icon_url": str(raw_app.get("iconURL") or "").strip() or None,
        "version": version,
        "version_date": version_date or None,
        "download_url": download_url,
        "size_bytes": size,
    }


def fetch_repo_catalog(url: str, timeout: float = 12.0) -> dict[str, Any]:
    """Fetch and normalize an AltStore / SideStore JSON repository."""
    safe_url = validate_public_https_url(url)
    with httpx.Client(timeout=timeout, follow_redirects=True, max_redirects=5) as client:
        resp = client.get(safe_url, headers={"User-Agent": "SignForge/2.0.0"})
        resp.raise_for_status()
        # Re-check final redirected URL host against SSRF
        validate_public_https_url(str(resp.url))
        data = resp.json()

    if not isinstance(data, dict):
        raise ValueError("Repository JSON root must be an object")

    raw_apps = data.get("apps") if isinstance(data.get("apps"), list) else []
    apps: list[dict[str, Any]] = []
    for entry in raw_apps:
        if isinstance(entry, dict):
            parsed = _extract_latest_app_entry(entry)
            if parsed:
                apps.append(parsed)

    return {
        "name": str(data.get("name") or urllib.parse.urlparse(safe_url).hostname or "Custom Repo"),
        "identifier": str(data.get("identifier") or ""),
        "subtitle": str(data.get("subtitle") or ""),
        "url": safe_url,
        "app_count": len(apps),
        "apps": apps,
    }


def compute_app_updates(
    installed_apps: list[dict[str, Any]],
    catalogs: list[dict[str, Any]],
) -> list[dict[str, Any]]:
    """Compare installed apps against fetched repo catalogs and return available updates."""
    latest_by_bid: dict[str, tuple[dict[str, Any], str]] = {}
    for cat in catalogs:
        src_name = str(cat.get("name") or "Repo")
        for app in cat.get("apps") or []:
            nbid = normalize_bundle_id(str(app.get("bundle_id") or ""))
            if not nbid:
                continue
            existing = latest_by_bid.get(nbid)
            if existing is None or is_newer_version(str(existing[0].get("version") or "0"), str(app.get("version") or "0")):
                latest_by_bid[nbid] = (app, src_name)

    updates: list[dict[str, Any]] = []
    for inst in installed_apps:
        inst_bid = str(inst.get("bundle_id") or "")
        inst_ver = str(inst.get("version") or "0")
        nbid = normalize_bundle_id(inst_bid)
        match = latest_by_bid.get(nbid)
        if not match:
            continue
        repo_app, src_name = match
        cand_ver = str(repo_app.get("version") or "0")
        if is_newer_version(inst_ver, cand_ver):
            updates.append(
                {
                    "bundle_id": inst_bid,
                    "repo_bundle_id": repo_app["bundle_id"],
                    "display_name": str(inst.get("display_name") or repo_app["name"]),
                    "installed_version": inst_ver,
                    "latest_version": cand_ver,
                    "download_url": repo_app["download_url"],
                    "source_name": src_name,
                    "icon_url": repo_app.get("icon_url"),
                    "size_bytes": repo_app.get("size_bytes", 0),
                }
            )
    return updates


def parse_saved_repo_urls(raw_json: str | None) -> list[dict[str, str]]:
    if not raw_json:
        return [dict(r) for r in CURATED_OPEN_SOURCE_REPOS[:2]]
    try:
        items = json.loads(raw_json)
        if isinstance(items, list):
            out = []
            for it in items:
                if isinstance(it, dict) and isinstance(it.get("url"), str) and it["url"].startswith("https://"):
                    out.append(
                        {
                            "id": str(it.get("id") or it["url"]),
                            "name": str(it.get("name") or urllib.parse.urlparse(it["url"]).hostname or "Repo"),
                            "url": it["url"].strip(),
                        }
                    )
            if out:
                return out
    except Exception:
        pass
    return [dict(r) for r in CURATED_OPEN_SOURCE_REPOS[:2]]
