# Security Policy

## Supported Versions

Only the latest release on the `main` branch (`v1.4.x`) receives active security fixes.

## 4-Stack Security Architecture

SignForge enforces strict local-only security boundaries across Windows Desktop, iOS Mobile, Pure-Rust `mobile-core`, and CI/CD pipelines:

### 1. Windows PC Engine (`backend/` & `src-tauri/`)
- **Loopback-Only API & WebSocket:** The FastAPI engine binds exclusively to `127.0.0.1:18420`, enforces Host/Origin validation on mutating requests and `/ws/events` handshakes, and sets defensive HTTP security headers (`X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`).
- **Opt-In Companion Bridge Hardening:** The optional LAN/Tailscale Companion bridge (`:18421`) requires a high-entropy Bearer token compared via UTF-8 constant-time `hmac.compare_digest`, rejects arbitrary patch options via strict Pydantic `extra="forbid"` (`CompanionPatchOptions` blocks `inject_dylibs`), and validates remote IPA URLs against DNS resolution + `ip.is_global` (blocking loopback, RFC1918, link-local, and CGNAT/Tailscale `100.64.0.0/10` SSRF targets).
- **Encrypted Credential Storage:** Saved Apple ID passwords, `.p12` passphrases, and Companion tokens are encrypted with **Windows DPAPI** (`CryptProtectData` with `CRYPTPROTECT_UI_FORBIDDEN`), bound to the current Windows user profile, and never exposed in `GET /api/shield/apps` settings responses.
- **Exclusive Per-PC Private Anisette v3 + LockoutGuard:** Provisions a persistent per-PC Apple ADI identity under `%LOCALAPPDATA%\SignForge\anisette_v3.json` and enforces a 60-second anti-lockout cooldown on risky Apple GrandSlam errors.
- **Strict TLS & Ephemeral Signing Material:** Apple GrandSlam and Developer Portal connections verify against bundled official Apple Root CAs (`backend/core/certs/apple_roots.pem`). Ephemeral decrypted `.p12` PEM keys are deleted in `finally` blocks immediately after `rcodesign` finishes.
- **Command-Injection-Free Toasts & Safe Extraction:** Windows toast notifications pass dynamic strings via environment variables (`SF_TOAST_TITLE` / `SF_TOAST_BODY`) rather than script interpolation. IPA extraction enforces ZIP-Slip path containment, ADS/symlink guards, UNC path blocking, and uncompressed size limits.

### 2. iOS Mobile & Pure-Rust `mobile-core` (`ios/` & `mobile-core/`)
- **Atomic iOS Hardware Keychain:** Apple ID passwords, Companion tokens, and private `ntfy` Bearer tokens are stored via atomic `SecItemUpdate` / `SecItemAdd` with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (never backed up to iCloud or transferable across devices).
- **Protected Apple Session Cache & Redacted Logs:** On-device GrandSlam SPD caches are written atomically with `0o600` POSIX permissions, stale caches are purged automatically, `sf_clear_credentials_cache` wipes them on logout, and Apple IDs are redacted in execution logs.
- **Bounded Archive & CgBI PNG Parsing:** Pure-Rust IPA inspection and CgBI uncrushing cap compressed input (32 MiB) and streaming `DeflateDecoder` expansion (64 MiB) to prevent memory-exhaustion deflate bombs, and enforce canonical path guards before file copy/delete operations.
- **Isolated WebClip Loopback Server:** Home Screen `.mobileconfig` downloads bind ephemerally to loopback, reject unknown paths with `404`, and auto-terminate via cancellable timers + `UIApplication.beginBackgroundTask`.

### 3. Supply Chain & CI/CD (`.github/workflows/` & `codemagic.yaml`)
- GitHub Actions workflows default to least-privilege `permissions: contents: read` (granting `contents: write` only to release upload jobs).
- External `dylibify` source fetches are pinned to an immutable Git commit SHA and verified via SHA-256 (`shasum -a 256 -c`) before compilation.

## Reporting a Vulnerability

If you discover a security vulnerability, please **do not** open a public GitHub issue. Use GitHub's private **Security Advisories** feature on this repository so we can investigate, verify, and release a fix responsibly.
