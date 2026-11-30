# Security Policy

## Supported Versions

Only the latest release on the `main` branch receives security fixes.

## Security Architecture

SignForge is designed around strict local-only security boundaries:

- **Local-only API & WebSocket:** The FastAPI engine binds exclusively to `127.0.0.1:18420` and rejects cross-origin `POST`/`PUT`/`PATCH`/`DELETE` requests and non-local WebSocket handshakes.
- **Encrypted Credential Storage:** Saved Apple ID passwords and `.p12` passphrases are encrypted using **Windows DPAPI** (`CryptProtectData` with `CRYPTPROTECT_UI_FORBIDDEN`), bound to the current Windows user profile.
- **Exclusive Per-PC Anisette v3 Identity:** SignForge provisions an isolated, persistent per-PC Apple ADI identity stored under `%LOCALAPPDATA%\SignForge\anisette_v3.json` and never falls back to shared public Anisette v1 servers.
- **LockoutGuard:** Risky Apple GrandSlam authentication error codes automatically trigger a 60-second per-account cooldown to protect against account security locks.
- **Strict TLS Verification:** Connections to Apple GrandSlam and Apple Developer Portal verify against bundled official Apple Root CAs (`backend/core/certs/apple_roots.pem`) with no `verify=False` bypasses.
- **Ephemeral Signing Material:** Decrypted `.p12` PEM keys exist only inside a temporary per-job workspace and are deleted immediately in `finally` blocks after `rcodesign` finishes.
- **Redacted Diagnostics:** `auth_debug.log` records only high-level protocol states and never writes passwords, session tokens, or private keys.

## Reporting a Vulnerability

If you discover a security vulnerability, please **do not** open a public GitHub issue. Use GitHub's private **Security Advisories** feature on this repository so we can investigate and ship a fix responsibly.
