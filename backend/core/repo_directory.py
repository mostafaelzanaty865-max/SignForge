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

from .config import APP_VERSION

_MAX_REPO_JSON_BYTES = 10 * 1024 * 1024  # 10 MB safety cap for AltStore/SideStore JSON catalogs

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


def _split_version(version: str) -> tuple[list[int], str]:
    """Split a version string into (main_numeric_segments, prerelease_tag_lower)."""
    cleaned = (version or "").strip().lstrip("vV")
    # Strip build metadata (+...)
    cleaned = cleaned.split("+", 1)[0]
    if "-" in cleaned:
        main_part, pre_part = cleaned.split("-", 1)
    else:
        main_part, pre_part = cleaned, ""
    nums = [int(m.group(0)) for m in _NUM_SEG_RE.finditer(main_part)]
    return (nums if nums else [0]), pre_part.strip().lower()


def _prerelease_key(pre: str) -> tuple[tuple[int, int, str], ...]:
    """SemVer prerelease comparator: numeric identifiers sort numerically and < alphanumeric."""
    parts: list[tuple[int, int, str]] = []
    for tok in re.split(r"[._-]+", pre):
        if not tok:
            continue
        if tok.isdigit():
            parts.append((0, int(tok), ""))
        else:
            # Split embedded digits e.g. 'beta2' -> ('beta', 2)
            for m in re.finditer(r"\d+|[a-z]+", tok):
                seg = m.group(0)
                if seg.isdigit():
                    parts.append((0, int(seg), ""))
                else:
                    parts.append((1, 0, seg))
    return tuple(parts)


def parse_version_tuple(version: str) -> tuple[int, ...]:
    """Parse version strings like `v1.5.0-beta2` or `2.14.3` into comparable numeric tuples."""
    nums, _ = _split_version(version)
    return tuple(nums)


def is_newer_version(installed_version: str, candidate_version: str) -> bool:
    """Return True strictly when `candidate_version` is newer than `installed_version` (SemVer prerelease-aware)."""
    cur, cur_pre = _split_version(installed_version)
    cand, cand_pre = _split_version(candidate_version)
    max_len = max(len(cur), len(cand))
    cur.extend([0] * (max_len - len(cur)))
    cand.extend([0] * (max_len - len(cand)))
    if tuple(cand) != tuple(cur):
        return tuple(cand) > tuple(cur)
    # Equal numeric core: stable (no prerelease) > prerelease; compare prerelease tags otherwise
    if not cur_pre and not cand_pre:
        return False
    if not cand_pre and cur_pre:
        return True
    if cand_pre and not cur_pre:
        return False
    return _prerelease_key(cand_pre) > _prerelease_key(cur_pre)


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
    """Fetch and normalize an AltStore / SideStore JSON repository with redirect SSRF & size caps."""
    safe_url = validate_public_https_url(url)

    def _check_redirect_sync(response: httpx.Response) -> None:
        if response.is_redirect and "location" in response.headers:
            next_url = urllib.parse.urljoin(str(response.url), response.headers["location"])
            validate_public_https_url(next_url)

    with httpx.Client(
        timeout=timeout,
        follow_redirects=True,
        max_redirects=5,
        event_hooks={"response": [_check_redirect_sync]},
    ) as client:
        with client.stream("GET", safe_url, headers={"User-Agent": f"SignForge/{APP_VERSION}"}) as resp:
            resp.raise_for_status()
            validate_public_https_url(str(resp.url))
            buf = bytearray()
            for chunk in resp.iter_bytes(65536):
                buf.extend(chunk)
                if len(buf) > _MAX_REPO_JSON_BYTES:
                    raise ValueError(f"Repository JSON exceeds {_MAX_REPO_JSON_BYTES // (1024 * 1024)} MB limit")
            data = json.loads(buf.decode("utf-8"))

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
    if raw_json is None or (isinstance(raw_json, str) and not raw_json.strip()):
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
            # Explicitly return empty list when the user deliberately saved `[]`
            return out
    except Exception:
        pass
    return [dict(r) for r in CURATED_OPEN_SOURCE_REPOS[:2]]
