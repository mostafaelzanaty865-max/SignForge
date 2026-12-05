from __future__ import annotations

from contextlib import contextmanager
import json
import sqlite3
import threading
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterator

from .config import DB_PATH, DEFAULT_ANISETTE_SERVERS, ensure_app_dirs

_LOCK = threading.RLock()


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _safe_json_loads(raw: Any, default: Any) -> Any:
    if not raw or not isinstance(raw, str):
        return default
    try:
        val = json.loads(raw)
        if type(val) is type(default):
            return val
    except Exception:
        pass
    return default


class Database:
    def __init__(self, db_path: Path | None = None) -> None:
        ensure_app_dirs()
        self.db_path = db_path or DB_PATH
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._init_schema()

    @contextmanager
    def _connect(self) -> Iterator[sqlite3.Connection]:
        conn = sqlite3.connect(str(self.db_path), timeout=15.0, check_same_thread=False)
        try:
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA busy_timeout=15000;")
            conn.execute("PRAGMA foreign_keys=ON;")
            yield conn
            conn.commit()
        except Exception:
            conn.rollback()
            raise
        finally:
            conn.close()

    def _init_schema(self) -> None:
        with _LOCK, self._connect() as conn:
            conn.execute("PRAGMA journal_mode=WAL;")
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS accounts (
                    id TEXT PRIMARY KEY,
                    email TEXT NOT NULL UNIQUE,
                    team_id TEXT,
                    team_name TEXT,
                    account_type TEXT DEFAULT 'free',
                    encrypted_secret_blob TEXT,
                    session_json TEXT,
                    app_ids_used INTEGER DEFAULT 0,
                    app_ids_max INTEGER DEFAULT 10,
                    last_auth_at TEXT,
                    created_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS certificates (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    team_id TEXT,
                    common_name TEXT,
                    p12_path TEXT NOT NULL,
                    encrypted_p12_password TEXT,
                    profile_path TEXT NOT NULL,
                    bundle_id_pattern TEXT,
                    expires_at TEXT,
                    is_free_7day INTEGER DEFAULT 0,
                    udids_json TEXT DEFAULT '[]',
                    entitlements_json TEXT DEFAULT '{}',
                    created_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS tracked_apps (
                    id TEXT PRIMARY KEY,
                    device_udid TEXT NOT NULL,
                    device_name TEXT,
                    bundle_id TEXT NOT NULL,
                    original_bundle_id TEXT,
                    display_name TEXT NOT NULL,
                    version TEXT,
                    ipa_vault_path TEXT,
                    icon_b64 TEXT,
                    signing_mode TEXT NOT NULL,
                    account_id TEXT,
                    cert_id TEXT,
                    patch_options_json TEXT DEFAULT '{}',
                    auto_refresh INTEGER DEFAULT 1,
                    refresh_threshold_hours INTEGER DEFAULT 48,
                    signed_at TEXT,
                    expires_at TEXT,
                    last_refresh_status TEXT DEFAULT 'active',
                    last_error TEXT,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    UNIQUE(device_udid, bundle_id)
                );

                CREATE TABLE IF NOT EXISTS jobs (
                    id TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    status TEXT NOT NULL,
                    stage TEXT NOT NULL,
                    progress INTEGER DEFAULT 0,
                    payload_json TEXT DEFAULT '{}',
                    logs_json TEXT DEFAULT '[]',
                    result_json TEXT DEFAULT '{}',
                    error TEXT,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                """
            )
            defaults = {
                "auto_refresh_enabled": "true",
                "refresh_threshold_hours": "48",
                "check_interval_seconds": "60",
                "notify_on_refresh": "true",
                "notify_low_expiry_hours": "24",
                "wifi_silent_refresh": "true",
                "anisette_url": DEFAULT_ANISETTE_SERVERS[0],
                "anisette_servers": json.dumps(DEFAULT_ANISETTE_SERVERS),
                "language": "ar",
                "companion_enabled": "false",
                "companion_port": "18421",
            }
            for k, v in defaults.items():
                conn.execute(
                    "INSERT OR IGNORE INTO settings (key, value) VALUES (?, ?)", (k, v)
                )
            # Upgrade legacy dead default anisette_url / anisette_servers without clobbering custom mirrors
            self._ensure_columns(conn)
            cur_url_row = conn.execute("SELECT value FROM settings WHERE key = 'anisette_url'").fetchone()
            if cur_url_row and str(cur_url_row["value"]).strip().rstrip("/") in ("https://ani.sidestore.io", ""):
                conn.execute(
                    "UPDATE settings SET value = ? WHERE key = 'anisette_url'",
                    (DEFAULT_ANISETTE_SERVERS[0],),
                )
            cur_srv_row = conn.execute("SELECT value FROM settings WHERE key = 'anisette_servers'").fetchone()
            if cur_srv_row:
                raw_srvs = _safe_json_loads(cur_srv_row["value"], [])
                if raw_srvs:
                    changed = False
                    migrated: list[str] = []
                    for item in raw_srvs:
                        if not isinstance(item, str):
                            changed = True
                            continue
                        cleaned = item.strip().rstrip("/")
                        if cleaned == "https://ani.sidestore.io":
                            cleaned = DEFAULT_ANISETTE_SERVERS[0]
                            changed = True
                        if cleaned and cleaned not in migrated:
                            migrated.append(cleaned)
                    if changed:
                        conn.execute(
                            "UPDATE settings SET value = ? WHERE key = 'anisette_servers'",
                            (json.dumps(migrated or list(DEFAULT_ANISETTE_SERVERS)),),
                        )

    @staticmethod
    def _ensure_columns(conn: sqlite3.Connection) -> None:
        """Idempotently add any missing columns on legacy SignForge SQLite databases."""
        expected: dict[str, list[tuple[str, str]]] = {
            "accounts": [
                ("session_json", "TEXT"),
                ("app_ids_used", "INTEGER DEFAULT 0"),
                ("app_ids_max", "INTEGER DEFAULT 10"),
                ("last_auth_at", "TEXT"),
            ],
            "certificates": [
                ("is_free_7day", "INTEGER DEFAULT 0"),
                ("udids_json", "TEXT DEFAULT '[]'"),
                ("entitlements_json", "TEXT DEFAULT '{}'"),
            ],
            "tracked_apps": [
                ("original_bundle_id", "TEXT"),
                ("icon_b64", "TEXT"),
                ("patch_options_json", "TEXT DEFAULT '{}'"),
                ("refresh_threshold_hours", "INTEGER DEFAULT 48"),
                ("last_refresh_status", "TEXT DEFAULT 'active'"),
                ("last_error", "TEXT"),
            ],
        }
        for table, cols in expected.items():
            existing_cols = {
                str(r["name"])
                for r in conn.execute(f"PRAGMA table_info({table})").fetchall()
            }
            for col_name, col_def in cols:
                if col_name not in existing_cols:
                    conn.execute(f"ALTER TABLE {table} ADD COLUMN {col_name} {col_def}")

    _INTERNAL_SETTING_KEYS = {"companion_token_enc"}
    _INTERNAL_SETTING_PREFIXES = ("team_p12_pw_",)

    # --- Settings ---
    def get_raw_setting(self, key: str) -> str | None:
        """Read a single raw setting value (including internal encrypted secrets like companion_token_enc)."""
        with _LOCK, self._connect() as conn:
            row = conn.execute("SELECT value FROM settings WHERE key = ?", (key,)).fetchone()
        return str(row["value"]) if row else None

    def get_settings(self) -> dict[str, Any]:
        with _LOCK, self._connect() as conn:
            rows = conn.execute("SELECT key, value FROM settings").fetchall()
        out: dict[str, Any] = {}
        for row in rows:
            k, v = row["key"], row["value"]
            if k in self._INTERNAL_SETTING_KEYS or k.startswith(self._INTERNAL_SETTING_PREFIXES):
                continue
            if v in ("true", "false"):
                out[k] = v == "true"
            elif k in ("refresh_threshold_hours", "check_interval_seconds", "notify_low_expiry_hours", "companion_port"):
                try:
                    out[k] = int(v)
                except ValueError:
                    out[k] = v
            elif k == "anisette_servers":
                parsed = _safe_json_loads(v, list(DEFAULT_ANISETTE_SERVERS))
                out[k] = [s for s in parsed if isinstance(s, str) and s.strip()] or list(DEFAULT_ANISETTE_SERVERS)
            else:
                out[k] = v
        return out

    def update_settings(self, patch: dict[str, Any]) -> dict[str, Any]:
        with _LOCK, self._connect() as conn:
            for k, v in patch.items():
                if isinstance(v, bool):
                    val = "true" if v else "false"
                elif isinstance(v, (list, dict)):
                    val = json.dumps(v)
                else:
                    val = str(v)
                conn.execute(
                    "INSERT INTO settings (key, value) VALUES (?, ?) "
                    "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                    (k, val),
                )
        return self.get_settings()

    # --- Accounts ---
    def list_accounts(self) -> list[dict[str, Any]]:
        with _LOCK, self._connect() as conn:
            rows = conn.execute(
                "SELECT id, email, team_id, team_name, account_type, app_ids_used, app_ids_max, last_auth_at, created_at, "
                "CASE WHEN encrypted_secret_blob IS NOT NULL AND encrypted_secret_blob != '' THEN 1 ELSE 0 END AS has_saved_password "
                "FROM accounts ORDER BY created_at DESC"
            ).fetchall()
        out = []
        for r in rows:
            d = dict(r)
            d["has_saved_password"] = bool(d.get("has_saved_password"))
            out.append(d)
        return out

    def get_account(self, account_id: str) -> dict[str, Any] | None:
        with _LOCK, self._connect() as conn:
            row = conn.execute("SELECT * FROM accounts WHERE id = ?", (account_id,)).fetchone()
        return dict(row) if row else None

    def get_account_by_email(self, email: str) -> dict[str, Any] | None:
        with _LOCK, self._connect() as conn:
            row = conn.execute(
                "SELECT * FROM accounts WHERE LOWER(email) = LOWER(?)", (email,)
            ).fetchone()
        return dict(row) if row else None

    def upsert_account(
        self,
        email: str,
        team_id: str | None = None,
        team_name: str | None = None,
        account_type: str | None = None,
        encrypted_secret_blob: str | None = None,
        session_json: str | None = None,
        app_ids_used: int | None = None,
        app_ids_max: int | None = None,
        *,
        clear_secret: bool = False,
    ) -> dict[str, Any]:
        now = utc_now_iso()
        norm_team_id = team_id or None
        norm_team_name = team_name or None
        norm_account_type = account_type or None
        norm_secret = encrypted_secret_blob or None
        norm_session = session_json or None
        with _LOCK, self._connect() as conn:
            existing = conn.execute(
                "SELECT id FROM accounts WHERE lower(email) = lower(?)",
                (email,),
            ).fetchone()
            acc_id = str(existing["id"]) if existing else str(uuid.uuid4())
            if existing:
                if clear_secret and norm_secret is None:
                    conn.execute(
                        """
                        UPDATE accounts
                        SET team_id = COALESCE(?, team_id),
                            team_name = COALESCE(?, team_name),
                            account_type = COALESCE(?, account_type),
                            encrypted_secret_blob = NULL,
                            session_json = COALESCE(?, session_json),
                            app_ids_used = COALESCE(?, app_ids_used),
                            app_ids_max = COALESCE(?, app_ids_max),
                            last_auth_at = ?
                        WHERE id = ?
                        """,
                        (
                            norm_team_id,
                            norm_team_name,
                            norm_account_type,
                            norm_session,
                            app_ids_used,
                            app_ids_max,
                            now,
                            acc_id,
                        ),
                    )
                else:
                    conn.execute(
                        """
                        UPDATE accounts
                        SET team_id = COALESCE(?, team_id),
                            team_name = COALESCE(?, team_name),
                            account_type = COALESCE(?, account_type),
                            encrypted_secret_blob = COALESCE(?, encrypted_secret_blob),
                            session_json = COALESCE(?, session_json),
                            app_ids_used = COALESCE(?, app_ids_used),
                            app_ids_max = COALESCE(?, app_ids_max),
                            last_auth_at = ?
                        WHERE id = ?
                        """,
                        (
                            norm_team_id,
                            norm_team_name,
                            norm_account_type,
                            norm_secret,
                            norm_session,
                            app_ids_used,
                            app_ids_max,
                            now,
                            acc_id,
                        ),
                    )
            else:
                conn.execute(
                    """
                    INSERT INTO accounts
                    (id, email, team_id, team_name, account_type, encrypted_secret_blob, session_json, app_ids_used, app_ids_max, last_auth_at, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        acc_id,
                        email,
                        norm_team_id,
                        norm_team_name,
                        norm_account_type or "free",
                        norm_secret,
                        norm_session,
                        0 if app_ids_used is None else app_ids_used,
                        10 if app_ids_max is None else app_ids_max,
                        now,
                        now,
                    ),
                )
        row = self.get_account(acc_id)
        assert row is not None
        row.pop("encrypted_secret_blob", None)
        row.pop("session_json", None)
        return row

    def delete_account(self, account_id: str) -> bool:
        with _LOCK, self._connect() as conn:
            cur = conn.execute("DELETE FROM accounts WHERE id = ?", (account_id,))
            if cur.rowcount > 0:
                conn.execute(
                    """
                    UPDATE tracked_apps
                    SET auto_refresh = 0,
                        last_error = 'Associated Apple ID account was removed from vault',
                        updated_at = ?
                    WHERE account_id = ?
                    """,
                    (utc_now_iso(), account_id),
                )
                return True
            return False

    # --- Certificates ---
    def list_certificates(self) -> list[dict[str, Any]]:
        with _LOCK, self._connect() as conn:
            rows = conn.execute(
                "SELECT id, name, team_id, common_name, p12_path, profile_path, bundle_id_pattern, expires_at, is_free_7day, udids_json, entitlements_json, created_at "
                "FROM certificates ORDER BY created_at DESC"
            ).fetchall()
        out = []
        for r in rows:
            d = dict(r)
            d["is_free_7day"] = bool(d["is_free_7day"])
            d["udids"] = _safe_json_loads(d.pop("udids_json", None), [])
            d["entitlements"] = _safe_json_loads(d.pop("entitlements_json", None), {})
            out.append(d)
        return out

    def get_certificate(self, cert_id: str) -> dict[str, Any] | None:
        with _LOCK, self._connect() as conn:
            row = conn.execute("SELECT * FROM certificates WHERE id = ?", (cert_id,)).fetchone()
        if not row:
            return None
        d = dict(row)
        d["is_free_7day"] = bool(d["is_free_7day"])
        d["udids"] = _safe_json_loads(d.pop("udids_json", None), [])
        d["entitlements"] = _safe_json_loads(d.pop("entitlements_json", None), {})
        return d

    def insert_certificate(self, data: dict[str, Any]) -> dict[str, Any]:
        cert_id = str(uuid.uuid4())
        now = utc_now_iso()
        with _LOCK, self._connect() as conn:
            conn.execute(
                """
                INSERT INTO certificates
                (id, name, team_id, common_name, p12_path, encrypted_p12_password, profile_path, bundle_id_pattern, expires_at, is_free_7day, udids_json, entitlements_json, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    cert_id,
                    data["name"],
                    data.get("team_id"),
                    data.get("common_name"),
                    data["p12_path"],
                    data.get("encrypted_p12_password", ""),
                    data["profile_path"],
                    data.get("bundle_id_pattern"),
                    data.get("expires_at"),
                    1 if data.get("is_free_7day") else 0,
                    json.dumps(data.get("udids", [])),
                    json.dumps(data.get("entitlements", {})),
                    now,
                ),
            )
        cert = self.get_certificate(cert_id)
        assert cert is not None
        cert.pop("encrypted_p12_password", None)
        return cert

    def delete_certificate(self, cert_id: str) -> bool:
        with _LOCK, self._connect() as conn:
            cur = conn.execute("DELETE FROM certificates WHERE id = ?", (cert_id,))
            if cur.rowcount > 0:
                conn.execute(
                    """
                    UPDATE tracked_apps
                    SET auto_refresh = 0,
                        last_error = 'Associated signing certificate was deleted from vault',
                        updated_at = ?
                    WHERE cert_id = ?
                    """,
                    (utc_now_iso(), cert_id),
                )
                return True
            return False

    # --- Tracked Apps (7-Day Shield) ---
    def list_tracked_apps(self) -> list[dict[str, Any]]:
        with _LOCK, self._connect() as conn:
            rows = conn.execute(
                "SELECT * FROM tracked_apps ORDER BY (expires_at IS NULL) ASC, expires_at ASC, updated_at DESC"
            ).fetchall()
        out = []
        for r in rows:
            d = dict(r)
            d["auto_refresh"] = bool(d["auto_refresh"])
            d["patch_options"] = _safe_json_loads(d.pop("patch_options_json", None), {})
            out.append(d)
        return out

    def get_tracked_app(self, app_id: str) -> dict[str, Any] | None:
        with _LOCK, self._connect() as conn:
            row = conn.execute("SELECT * FROM tracked_apps WHERE id = ?", (app_id,)).fetchone()
        if not row:
            return None
        d = dict(row)
        d["auto_refresh"] = bool(d["auto_refresh"])
        d["patch_options"] = _safe_json_loads(d.pop("patch_options_json", None), {})
        return d

    def upsert_tracked_app(self, data: dict[str, Any]) -> dict[str, Any]:
        now = utc_now_iso()
        with _LOCK, self._connect() as conn:
            existing = conn.execute(
                "SELECT id FROM tracked_apps WHERE device_udid = ? AND bundle_id = ?",
                (data["device_udid"], data["bundle_id"]),
            ).fetchone()
            app_id = existing["id"] if existing else str(uuid.uuid4())
            if existing:
                conn.execute(
                    """
                    UPDATE tracked_apps
                    SET device_name = COALESCE(?, device_name),
                        original_bundle_id = COALESCE(?, original_bundle_id),
                        display_name = ?,
                        version = COALESCE(?, version),
                        ipa_vault_path = COALESCE(?, ipa_vault_path),
                        icon_b64 = COALESCE(?, icon_b64),
                        signing_mode = ?,
                        account_id = ?,
                        cert_id = ?,
                        patch_options_json = ?,
                        auto_refresh = ?,
                        refresh_threshold_hours = ?,
                        signed_at = ?,
                        expires_at = ?,
                        last_refresh_status = ?,
                        last_error = ?,
                        updated_at = ?
                    WHERE id = ?
                    """,
                    (
                        data.get("device_name"),
                        data.get("original_bundle_id"),
                        data["display_name"],
                        data.get("version"),
                        data.get("ipa_vault_path"),
                        data.get("icon_b64"),
                        data.get("signing_mode", "apple_id"),
                        data.get("account_id"),
                        data.get("cert_id"),
                        json.dumps(data.get("patch_options", {})),
                        1 if data.get("auto_refresh", True) else 0,
                        int(data.get("refresh_threshold_hours", 48)),
                        data.get("signed_at", now),
                        data.get("expires_at"),
                        data.get("last_refresh_status", "active"),
                        data.get("last_error"),
                        now,
                        app_id,
                    ),
                )
            else:
                conn.execute(
                    """
                    INSERT INTO tracked_apps
                    (id, device_udid, device_name, bundle_id, original_bundle_id, display_name, version, ipa_vault_path, icon_b64, signing_mode, account_id, cert_id, patch_options_json, auto_refresh, refresh_threshold_hours, signed_at, expires_at, last_refresh_status, last_error, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        app_id,
                        data["device_udid"],
                        data.get("device_name"),
                        data["bundle_id"],
                        data.get("original_bundle_id", data["bundle_id"]),
                        data["display_name"],
                        data.get("version"),
                        data.get("ipa_vault_path"),
                        data.get("icon_b64"),
                        data.get("signing_mode", "apple_id"),
                        data.get("account_id"),
                        data.get("cert_id"),
                        json.dumps(data.get("patch_options", {})),
                        1 if data.get("auto_refresh", True) else 0,
                        int(data.get("refresh_threshold_hours", 48)),
                        data.get("signed_at", now),
                        data.get("expires_at"),
                        data.get("last_refresh_status", "active"),
                        data.get("last_error"),
                        now,
                        now,
                    ),
                )
        app = self.get_tracked_app(app_id)
        assert app is not None
        return app

    def update_tracked_app_fields(self, app_id: str, fields: dict[str, Any]) -> dict[str, Any] | None:
        allowed = {
            "auto_refresh",
            "refresh_threshold_hours",
            "last_refresh_status",
            "last_error",
            "signed_at",
            "expires_at",
        }
        updates = []
        params: list[Any] = []
        for k, v in fields.items():
            if k in allowed:
                updates.append(f"{k} = ?")
                params.append(int(v) if isinstance(v, bool) else v)
        if not updates:
            return self.get_tracked_app(app_id)
        updates.append("updated_at = ?")
        params.append(utc_now_iso())
        params.append(app_id)
        with _LOCK, self._connect() as conn:
            conn.execute(f"UPDATE tracked_apps SET {', '.join(updates)} WHERE id = ?", params)
        return self.get_tracked_app(app_id)

    def claim_app_for_refresh(self, app_id: str) -> dict[str, Any] | None:
        """Atomically transition a tracked app into 'refreshing' state if not already refreshing."""
        with _LOCK, self._connect() as conn:
            cur = conn.execute(
                """
                UPDATE tracked_apps
                SET last_refresh_status = 'refreshing',
                    last_error = NULL,
                    updated_at = ?
                WHERE id = ? AND COALESCE(last_refresh_status, '') != 'refreshing'
                """,
                (utc_now_iso(), app_id),
            )
            if cur.rowcount <= 0:
                return None
            row = conn.execute("SELECT * FROM tracked_apps WHERE id = ?", (app_id,)).fetchone()
        if not row:
            return None
        d = dict(row)
        d["auto_refresh"] = bool(d["auto_refresh"])
        d["patch_options"] = _safe_json_loads(d.pop("patch_options_json", None), {})
        return d

    def delete_tracked_app(self, app_id: str) -> bool:
        with _LOCK, self._connect() as conn:
            cur = conn.execute("DELETE FROM tracked_apps WHERE id = ?", (app_id,))
            return cur.rowcount > 0

    # --- Jobs ---
    def create_job(self, kind: str, payload: dict[str, Any]) -> dict[str, Any]:
        job_id = str(uuid.uuid4())
        now = utc_now_iso()
        with _LOCK, self._connect() as conn:
            conn.execute(
                """
                INSERT INTO jobs (id, kind, status, stage, progress, payload_json, logs_json, result_json, error, created_at, updated_at)
                VALUES (?, ?, 'queued', 'queued', 0, ?, '[]', '{}', NULL, ?, ?)
                """,
                (job_id, kind, json.dumps(payload), now, now),
            )
            # Keep DB compact by pruning terminal jobs beyond the newest 200 records
            conn.execute(
                """
                DELETE FROM jobs
                WHERE status IN ('completed', 'failed')
                  AND id NOT IN (SELECT id FROM jobs ORDER BY created_at DESC LIMIT 200)
                """
            )
        job = self.get_job(job_id)
        assert job is not None
        return job

    def get_job(self, job_id: str) -> dict[str, Any] | None:
        with _LOCK, self._connect() as conn:
            row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
        if not row:
            return None
        d = dict(row)
        d["payload"] = _safe_json_loads(d.pop("payload_json", None), {})
        d["logs"] = _safe_json_loads(d.pop("logs_json", None), [])
        d["result"] = _safe_json_loads(d.pop("result_json", None), {})
        return d

    def list_jobs(self, limit: int = 30) -> list[dict[str, Any]]:
        with _LOCK, self._connect() as conn:
            rows = conn.execute(
                "SELECT * FROM jobs ORDER BY created_at DESC LIMIT ?", (limit,)
            ).fetchall()
        out = []
        for r in rows:
            d = dict(r)
            d["payload"] = _safe_json_loads(d.pop("payload_json", None), {})
            d["logs"] = _safe_json_loads(d.pop("logs_json", None), [])
            d["result"] = _safe_json_loads(d.pop("result_json", None), {})
            out.append(d)
        return out

    def recover_interrupted_state(self) -> None:
        """Reset any jobs/apps left stuck in running/refreshing after an abrupt process exit."""
        now = utc_now_iso()
        with _LOCK, self._connect() as conn:
            conn.execute(
                """
                UPDATE tracked_apps
                SET last_refresh_status = 'active',
                    last_error = COALESCE(last_error, 'Previous refresh was interrupted by app restart'),
                    updated_at = ?
                WHERE last_refresh_status = 'refreshing'
                """,
                (now,),
            )
            conn.execute(
                """
                UPDATE jobs
                SET status = 'failed',
                    stage = 'error',
                    error = COALESCE(error, 'Interrupted by engine restart'),
                    updated_at = ?
                WHERE status IN ('queued', 'running')
                """,
                (now,),
            )

    def pause_auto_refresh_for_cert(self, cert_id: str) -> None:
        with _LOCK, self._connect() as conn:
            conn.execute(
                """
                UPDATE tracked_apps
                SET auto_refresh = 0,
                    last_error = 'Associated signing certificate was deleted from vault',
                    updated_at = ?
                WHERE cert_id = ?
                """,
                (utc_now_iso(), cert_id),
            )

    def update_job(
        self,
        job_id: str,
        *,
        status: str | None = None,
        stage: str | None = None,
        progress: int | None = None,
        log_line: str | None = None,
        result: dict[str, Any] | None = None,
        error: str | None = None,
    ) -> dict[str, Any] | None:
        with _LOCK, self._connect() as conn:
            row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
            if not row:
                return None
            # Guard against late async log/progress updates reverting terminal job status/stage/result/error
            current_status = row["status"]
            if current_status in ("completed", "failed"):
                status = None
                stage = None
                progress = None
                result = None
                error = None
            logs = _safe_json_loads(row["logs_json"], [])
            if log_line is not None:
                logs.append({"ts": utc_now_iso(), "msg": log_line})
            conn.execute(
                """
                UPDATE jobs
                SET status = COALESCE(?, status),
                    stage = COALESCE(?, stage),
                    progress = COALESCE(?, progress),
                    logs_json = ?,
                    result_json = COALESCE(?, result_json),
                    error = COALESCE(?, error),
                    updated_at = ?
                WHERE id = ?
                """,
                (
                    status,
                    stage,
                    progress,
                    json.dumps(logs),
                    json.dumps(result) if result is not None else None,
                    error,
                    utc_now_iso(),
                    job_id,
                ),
            )
        return self.get_job(job_id)


db = Database()
