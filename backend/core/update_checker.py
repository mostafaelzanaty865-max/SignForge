# Copyright (c) 2026 Mostafa Elzanaty
# SPDX-License-Identifier: GPL-3.0-or-later

"""Lightweight GitHub Release update checker for SignForge Desktop & Mobile."""

from __future__ import annotations

import time
from typing import Any

import httpx

from core.repo_directory import is_newer_version

GITHUB_LATEST_RELEASE_URL = "https://api.github.com/repos/mostafaelzanaty865-max/SignForge/releases/latest"
_CACHE_TTL_SECONDS = 6 * 3600
_cached_result: tuple[float, dict[str, Any]] | None = None


def check_signforge_update(current_version: str, *, force: bool = False) -> dict[str, Any]:
    """Query GitHub latest release (cached 6h) and compare against `current_version`."""
    global _cached_result
    now = time.monotonic()
    if not force and _cached_result is not None and (now - _cached_result[0]) < _CACHE_TTL_SECONDS:
        cached = dict(_cached_result[1])
        cached["current_version"] = current_version
        cached["update_available"] = is_newer_version(current_version, str(cached.get("latest_version") or current_version))
        return cached

    try:
        with httpx.Client(timeout=5.0, follow_redirects=True) as client:
            resp = client.get(
                GITHUB_LATEST_RELEASE_URL,
                headers={"User-Agent": f"SignForge/{current_version}", "Accept": "application/vnd.github+json"},
            )
            resp.raise_for_status()
            data = resp.json()

        latest_tag = str(data.get("tag_name") or current_version).lstrip("vV")
        html_url = str(data.get("html_url") or "https://github.com/mostafaelzanaty865-max/SignForge/releases/latest")
        assets = [
            {
                "name": str(a.get("name") or ""),
                "size": int(a.get("size") or 0),
                "download_url": str(a.get("browser_download_url") or ""),
            }
            for a in (data.get("assets") or [])
            if isinstance(a, dict)
        ]
        result: dict[str, Any] = {
            "ok": True,
            "current_version": current_version,
            "latest_version": latest_tag,
            "update_available": is_newer_version(current_version, latest_tag),
            "release_url": html_url,
            "published_at": data.get("published_at"),
            "assets": assets,
            "error": None,
        }
        _cached_result = (now, result)
        return result
    except Exception as exc:
        return {
            "ok": False,
            "current_version": current_version,
            "latest_version": current_version,
            "update_available": False,
            "release_url": "https://github.com/mostafaelzanaty865-max/SignForge/releases/latest",
            "published_at": None,
            "assets": [],
            "error": str(exc),
        }
