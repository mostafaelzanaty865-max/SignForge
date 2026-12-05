from __future__ import annotations

import asyncio
import base64
import json
import os
import plistlib
import ssl
import time
import uuid
from datetime import datetime, timezone
from typing import Any
from urllib.parse import urljoin

import certifi
import httpx
import websockets

from .config import (
    ANISETTE_REGISTRY_URL,
    APP_DATA_DIR,
    APP_VERSION,
    APPLE_ROOTS_PEM,
    DEFAULT_ANISETTE_SERVERS,
    ensure_app_dirs,
)
from .repo_directory import validate_public_https_url

# Verified Apple-ADI Anisette v3 servers supporting mutually-compatible private /v3/provisioning_session + /v3/get_headers
V3_PROVISION_SERVERS = list(DEFAULT_ANISETTE_SERVERS)

ANISETTE_V3_STATE_PATH = APP_DATA_DIR / "anisette_v3.json"
_PROVISION_LOCK = asyncio.Lock()


def _apple_ssl_context() -> ssl.SSLContext:
    ctx = ssl.create_default_context(cafile=certifi.where())
    if APPLE_ROOTS_PEM.is_file():
        ctx.load_verify_locations(cafile=str(APPLE_ROOTS_PEM))
    return ctx


def _utc_client_time() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _normalize_client_info(raw_ci: str | None) -> str:
    default_ci = "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    if not raw_ci:
        return default_ci
    if "Xcode" in raw_ci and "(" in raw_ci:
        return raw_ci.split("(", 1)[0] + "(com.apple.akd/1.0)>"
    return raw_ci


def load_private_v3_state() -> dict[str, Any] | None:
    if not ANISETTE_V3_STATE_PATH.is_file():
        return None
    try:
        data = json.loads(ANISETTE_V3_STATE_PATH.read_text(encoding="utf-8"))
        if (
            data.get("adi_pb")
            and data.get("identifier")
            and data.get("device_id")
            and data.get("server_url")
            and data.get("local_user_lu")
        ):
            return data
    except Exception:
        pass
    return None


def _save_private_v3_state(state: dict[str, Any]) -> None:
    ensure_app_dirs()
    tmp_path = ANISETTE_V3_STATE_PATH.with_name(f".anisette_v3.{uuid.uuid4().hex}.tmp")
    tmp_path.write_text(json.dumps(state, indent=2), encoding="utf-8")
    if os.name != "nt":
        try:
            os.chmod(tmp_path, 0o600)
        except OSError:
            pass
    os.replace(tmp_path, ANISETTE_V3_STATE_PATH)


async def _check_public_redirect(response: httpx.Response) -> None:
    if response.is_redirect and "location" in response.headers:
        next_url = urljoin(str(response.url), response.headers["location"])
        await asyncio.to_thread(validate_public_https_url, next_url)


def _clean_https_urls(urls: list[str] | None) -> list[str]:
    out: list[str] = []
    for raw in urls or []:
        if not isinstance(raw, str):
            continue
        cleaned = raw.strip().rstrip("/")
        if cleaned.startswith("https://") and cleaned not in out:
            out.append(cleaned)
    return out


def get_private_identity_status() -> dict[str, Any]:
    state = load_private_v3_state()
    if not state:
        return {
            "provisioned": False,
            "mode": "private_v3",
            "device_id": None,
            "server_url": V3_PROVISION_SERVERS[0],
            "provisioned_at": None,
        }
    return {
        "provisioned": True,
        "mode": "private_v3",
        "device_id": state.get("device_id"),
        "server_url": state.get("server_url"),
        "client_info": state.get("client_info"),
        "provisioned_at": state.get("provisioned_at"),
    }


async def provision_private_v3_identity(
    server_urls: list[str] | None = None,
    force_reprovision: bool = False,
) -> dict[str, Any]:
    """
    Provision a 100% private, exclusive per-PC Apple ADI identity via Anisette v3.
    Never shares an adi.pb machine ID with other users on the internet.
    """
    async with _PROVISION_LOCK:
        if not force_reprovision:
            existing = load_private_v3_state()
            if existing:
                return existing

        candidates = _clean_https_urls((server_urls or []) + V3_PROVISION_SERVERS)
        last_error: Exception | None = None

        for base_url in candidates:
            ws_url = base_url.replace("https://", "wss://").replace("http://", "ws://") + "/v3/provisioning_session"
            try:
                ssl_ctx = _apple_ssl_context()
                async with httpx.AsyncClient(
                    timeout=15.0,
                    verify=ssl_ctx,
                    follow_redirects=True,
                    max_redirects=5,
                    event_hooks={"response": [_check_public_redirect]},
                ) as client:
                    ci_resp = await client.get(
                        f"{base_url}/v3/client_info",
                        headers={"User-Agent": f"SignForge/{APP_VERSION}"},
                    )
                    ci_resp.raise_for_status()
                    ci_data = ci_resp.json()
                    if not isinstance(ci_data, dict):
                        raise ValueError(f"Unexpected /v3/client_info payload from {base_url}")
                    client_info = _normalize_client_info(ci_data.get("client_info"))
                    user_agent = str(ci_data.get("user_agent") or "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0")

                    identifier_b64 = base64.b64encode(os.urandom(16)).decode("ascii")
                    device_id = str(uuid.uuid4()).upper()
                    local_user_id = str(uuid.uuid4()).upper()
                    local_user_lu = base64.b64encode(local_user_id.encode("utf-8")).decode("ascii")

                    def _apple_prov_headers() -> dict[str, str]:
                        return {
                            "User-Agent": user_agent,
                            "Content-Type": "application/x-www-form-urlencoded",
                            "Connection": "keep-alive",
                            "X-Mme-Device-Id": device_id,
                            "X-MMe-Client-Info": client_info,
                            "X-Apple-I-MD-LU": local_user_lu,
                            "X-Apple-Client-App-Name": "Setup",
                            "X-Apple-I-Client-Time": _utc_client_time(),
                        }

                    bag_resp = await client.get(
                        "https://gsa.apple.com/grandslam/GsService2/lookup",
                        headers=_apple_prov_headers(),
                    )
                    bag_resp.raise_for_status()
                    urls = plistlib.loads(bag_resp.content)["urls"]

                    start_xml = plistlib.dumps({"Header": {}, "Request": {}}).decode("utf-8")
                    start_resp = await client.post(
                        urls["midStartProvisioning"],
                        content=start_xml,
                        headers=_apple_prov_headers(),
                    )
                    start_resp.raise_for_status()
                    spim = plistlib.loads(start_resp.content)["Response"]["spim"]

                    ws_ssl = ssl_ctx if ws_url.startswith("wss://") else None
                    async with websockets.connect(ws_url, open_timeout=10, close_timeout=5, ssl=ws_ssl) as ws:
                        msg1 = json.loads(await asyncio.wait_for(ws.recv(), timeout=15.0))
                        if msg1.get("result") != "GiveIdentifier":
                            raise RuntimeError(f"Unexpected v3 handshake step 1: {msg1}")
                        await ws.send(json.dumps({"identifier": identifier_b64}))

                        msg2 = json.loads(await asyncio.wait_for(ws.recv(), timeout=15.0))
                        if msg2.get("result") != "GiveStartProvisioningData":
                            raise RuntimeError(f"Unexpected v3 handshake step 2: {msg2}")
                        await ws.send(json.dumps({"spim": spim}))

                        msg3 = json.loads(await asyncio.wait_for(ws.recv(), timeout=15.0))
                        if msg3.get("result") != "GiveEndProvisioningData":
                            raise RuntimeError(f"Unexpected v3 handshake step 3: {msg3}")
                        cpim = msg3["cpim"]

                        end_xml = plistlib.dumps({"Header": {}, "Request": {"cpim": cpim}}).decode("utf-8")
                        end_resp = await client.post(
                            urls["midFinishProvisioning"],
                            content=end_xml,
                            headers=_apple_prov_headers(),
                        )
                        end_resp.raise_for_status()
                        end_body = plistlib.loads(end_resp.content)["Response"]
                        if "ptm" not in end_body or "tk" not in end_body:
                            raise RuntimeError(f"Apple midFinishProvisioning rejected: {end_body.get('Status')}")

                        await ws.send(json.dumps({"ptm": end_body["ptm"], "tk": end_body["tk"]}))
                        msg4 = json.loads(await asyncio.wait_for(ws.recv(), timeout=15.0))
                        if msg4.get("result") != "ProvisioningSuccess" or not msg4.get("adi_pb"):
                            raise RuntimeError(f"v3 provisioning failed: {msg4}")

                        state = {
                            "mode": "private_v3",
                            "server_url": base_url,
                            "identifier": identifier_b64,
                            "device_id": device_id,
                            "local_user_id": local_user_id,
                            "local_user_lu": local_user_lu,
                            "adi_pb": msg4["adi_pb"],
                            "rinfo": str(
                                end_resp.headers.get("X-Apple-I-MD-RINFO")
                                or end_body.get("X-Apple-I-MD-RINFO")
                                or "17106176"
                            ),
                            "client_info": client_info,
                            "user_agent": user_agent,
                            "provisioned_at": _utc_client_time(),
                        }
                        _save_private_v3_state(state)
                        return state
            except Exception as exc:
                last_error = exc
                continue

        raise RuntimeError(f"Private Anisette v3 provisioning failed across all endpoints: {last_error}")


async def fetch_anisette_headers(
    server_urls: list[str] | None = None,
    timeout: float = 12.0,
) -> tuple[dict[str, str], str]:
    """
    Generate fresh Anisette headers for THIS PC's private, persistent Anisette v3 identity.
    Never falls back to shared public v1 identities (which risk Apple account lockouts).
    """
    state = await provision_private_v3_identity(server_urls)
    base_url = str(state.get("server_url") or "").strip().rstrip("/")
    # Prioritize THIS identity's persisted working mirror FIRST so an offline default never stalls every call
    fallback_urls = _clean_https_urls(([base_url] if base_url else []) + (server_urls or []) + V3_PROVISION_SERVERS)

    last_error: Exception | None = None
    async with httpx.AsyncClient(
        timeout=timeout,
        verify=_apple_ssl_context(),
        follow_redirects=True,
        max_redirects=5,
        event_hooks={"response": [_check_public_redirect]},
    ) as client:
        for url in fallback_urls:
            try:
                resp = await client.post(
                    f"{url}/v3/get_headers",
                    json={"identifier": state["identifier"], "adi_pb": state["adi_pb"]},
                    headers={"User-Agent": f"SignForge/{APP_VERSION}"},
                )
                resp.raise_for_status()
                data = resp.json()
                if not isinstance(data, dict) or data.get("result") != "Headers" or not data.get("X-Apple-I-MD") or not data.get("X-Apple-I-MD-M"):
                    raise ValueError(f"v3 get_headers rejected at {url}: {data}")

                # Persist working mirror under _PROVISION_LOCK so concurrent reprovisions never race
                if url != base_url:
                    try:
                        async with _PROVISION_LOCK:
                            latest_state = load_private_v3_state()
                            if latest_state and latest_state.get("identifier") == state["identifier"]:
                                latest_state["server_url"] = url
                                _save_private_v3_state(latest_state)
                    except Exception:
                        pass

                headers = {
                    "X-Apple-I-Client-Time": _utc_client_time(),
                    "X-Apple-I-TimeZone": "UTC",
                    "loc": "en_US",
                    "X-Apple-Locale": "en_US",
                    "X-Apple-I-MD": data["X-Apple-I-MD"],
                    "X-Apple-I-MD-M": data["X-Apple-I-MD-M"],
                    "X-Apple-I-MD-RINFO": str(data.get("X-Apple-I-MD-RINFO") or state.get("rinfo") or "17106176"),
                    "X-Apple-I-MD-LU": state["local_user_lu"],
                    "X-Mme-Device-Id": state["device_id"],
                    "X-Apple-I-SRL-NO": "0",
                    "X-MMe-Client-Info": _normalize_client_info(state.get("client_info")),
                }
                return headers, f"{url} (Private v3)"
            except Exception as exc:
                last_error = exc
                continue

    raise RuntimeError(f"Private Anisette v3 /v3/get_headers failed: {last_error}")


async def discover_anisette_servers(
    extra_urls: list[str] | None = None,
    limit: int = 8,
) -> list[str]:
    """List Anisette v3 servers from official SideStore registry, prioritizing verified v3 endpoints."""
    urls: list[str] = _clean_https_urls(V3_PROVISION_SERVERS + (extra_urls or []))

    try:
        async with httpx.AsyncClient(
            timeout=5.0,
            follow_redirects=True,
            max_redirects=5,
            event_hooks={"response": [_check_public_redirect]},
        ) as client:
            resp = await client.get(
                ANISETTE_REGISTRY_URL,
                headers={"User-Agent": f"SignForge/{APP_VERSION}"},
            )
            if resp.status_code == 200:
                payload = resp.json()
                raw_servers = (
                    [s for s in (payload.get("servers") or []) if isinstance(s, dict)]
                    if isinstance(payload, dict)
                    else []
                )

                def _kind_score(item: dict[str, Any]) -> int:
                    try:
                        return int(item.get("kind", 0))
                    except (TypeError, ValueError):
                        return 0

                raw_servers.sort(key=_kind_score, reverse=True)
                for srv in raw_servers:
                    if srv.get("kind") is not None and _kind_score(srv) < 1:
                        continue
                    addr = str(srv.get("address") or "").strip().rstrip("/")
                    if addr.startswith("https://") and addr not in urls:
                        urls.append(addr)
    except Exception:
        pass

    return urls[:limit]


async def probe_anisette_servers(
    server_urls: list[str] | None = None,
    timeout: float = 10.0,
) -> list[dict[str, Any]]:
    """Measure true Apple-ADI Anisette v3 (/v3/client_info) availability and latency."""
    urls = _clean_https_urls(V3_PROVISION_SERVERS + (server_urls or []))

    async def _probe_one(url: str) -> dict[str, Any]:
        started = time.perf_counter()
        try:
            async with httpx.AsyncClient(
                timeout=timeout,
                follow_redirects=True,
                max_redirects=5,
                event_hooks={"response": [_check_public_redirect]},
            ) as client:
                resp = await client.get(
                    f"{url}/v3/client_info",
                    headers={"User-Agent": f"SignForge/{APP_VERSION}"},
                )
                elapsed_ms = int((time.perf_counter() - started) * 1000)
                if resp.status_code == 200:
                    payload = resp.json()
                    if isinstance(payload, dict) and payload.get("client_info"):
                        return {
                            "url": url,
                            "status": "online",
                            "latency_ms": elapsed_ms,
                            "detail": "Anisette v3 private provisioning ready",
                        }
                return {
                    "url": url,
                    "status": "offline",
                    "latency_ms": elapsed_ms,
                    "detail": f"v3 unavailable (HTTP {resp.status_code})",
                }
        except Exception as exc:
            elapsed_ms = int((time.perf_counter() - started) * 1000)
            return {
                "url": url,
                "status": "offline",
                "latency_ms": elapsed_ms,
                "detail": str(exc)[:100],
            }

    results = await asyncio.gather(*(_probe_one(u) for u in urls))
    results.sort(key=lambda r: (0 if r["status"] == "online" else 1, r["latency_ms"]))
    return results
