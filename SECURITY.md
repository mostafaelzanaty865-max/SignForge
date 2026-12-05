# Security Policy

## Supported Versions

Only the latest release on the `main` branch (`v2.1.x`) receives active security fixes.

## 5-Surface Security Architecture

SignForge enforces strict local-only security boundaries across Cross-Platform Desktop (`Windows`, `macOS`, `Linux`), Native iOS Mobile, Pure-Rust `mobile-core` & `signforge-cli`, and CI/CD pipelines:

### 1. Cross-Platform PC Engine (`backend/` & `src-tauri/`)
- **Loopback-Only API, CSP & WebSocket Guards:** The FastAPI engine binds exclusively to `127.0.0.1:18420`, enforces Host/Origin validation on mutating requests and `/ws/events` handshakes, and sets defensive HTTP security headers (`Content-Security-Policy`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`).
- **Opt-In Companion Bridge Hardening:** The optional LAN/Tailscale Companion bridge (`:18421`) requires a high-entropy Bearer token compared via UTF-8 constant-time `hmac.compare_digest`, rejects arbitrary patch options via strict Pydantic `extra="forbid"` (`CompanionPatchOptions` blocks `inject_dylibs`), sets `Cache-Control: no-store` on pairing files, and strips sensitive/filesystem keys from `/companion/shield` responses.
- **SSRF Redirect-Safe URL Validation:** Every outbound user-supplied URL (Repo catalogs, Repo IPA downloads, Companion URL sideloads, Anisette mirrors) validates initial AND redirected targets via `httpx` request event hooks against fail-closed DNS resolution + `ip.is_global` (blocking loopback, RFC1918, link-local, and CGNAT/Tailscale `100.64.0.0/10` targets).
- **Cross-Platform Encrypted Credential Storage:** Saved Apple ID passwords, per-team random `.p12` passphrases, and Companion tokens are encrypted with **Windows DPAPI** (`CryptProtectData` with `CRYPTPROTECT_UI_FORBIDDEN`) on Windows or a `0o600` exclusive-created (`O_CREAT | O_EXCL`) per-machine **AES-256-GCM** key on macOS/Linux. Secret settings are never exposed in API responses.
- **Encrypted Profile Backups (`.sfbak`):** PBKDF2-HMAC-SHA256 (600,000 iterations) + AES-256-GCM encryption recursively strips all secrets/credentials on export and validates every restored setting via strict Pydantic schemas and public HTTPS URL checks on import.
- **Exclusive Per-PC Private Anisette v3 + LockoutGuard:** Provisions a persistent per-PC Apple ADI identity (`0o600` on POSIX) and enforces a 60-second anti-lockout cooldown on risky Apple GrandSlam errors.
- **Strict TLS & Per-Job Isolated Signing Material:** Apple GrandSlam and Developer Portal connections verify against bundled official Apple Root CAs (`backend/core/certs/apple_roots.pem`). Ephemeral decrypted `.p12` PEM keys are isolated per signing job and wiped in `finally` blocks immediately after `rcodesign` finishes.
- **Safe Extraction & Tweak Injection:** IPA & `.deb` extraction (`.gz`, `.xz`, `.lzma`, `.zst`) enforces ZIP-Slip & `..`/symlink containment, NTFS ADS (`:`) blocking, UNC path blocking, decompressed byte caps (512 MB), and entry-count limits (4,096). Windows toast notifications pass dynamic strings via environment variables rather than shell interpolation.
- **Tauri v2 External Link Sandbox:** External `http(s)://` links open strictly in the OS default browser via argv-safe launchers (never shell interpolation) and reject non-HTTP schemes.

### 2. iOS Mobile & Pure-Rust `mobile-core` / `signforge-cli` (`ios/` & `mobile-core/`)
- **Atomic iOS Hardware Keychain:** Apple ID passwords, Companion tokens, and private `ntfy` Bearer tokens are stored via atomic `SecItemUpdate` / `SecItemAdd` with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (never backed up to iCloud or transferable across devices).
- **Protected Apple Session Cache & Redacted Logs:** On-device GrandSlam SPD caches are written atomically with `0o600` POSIX permissions, stale caches are purged automatically, `sf_clear_credentials_cache` wipes them on logout, and Apple IDs are redacted in execution logs.
- **Bounded Archive, `.deb` & CgBI PNG Parsing:** Pure-Rust IPA inspection, CgBI uncrushing, and `.deb` (`gz`/`xz`/`lzma`/`zst`) unpacking enforce strict streaming byte caps, LZMA memory limits (64 MiB), `FAT_MAGIC_64` bounds validation, relative symlink/ancestor traversal checks, and canonical path guards before copy/delete operations.
- **Loopback-Locked WebClip Server:** Home Screen `.mobileconfig` downloads bind strictly to `127.0.0.1` (`NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)`), reject unknown paths with `404`, and auto-terminate via cancellable timers + `UIApplication.beginBackgroundTask`.

### 3. Supply Chain & CI/CD (`.github/workflows/` & `codemagic.yaml`)
- GitHub Actions workflows default to least-privilege `permissions: contents: read`; `contents: write` is strictly isolated to tag-only release upload jobs (never PR/build jobs).
- External `dylibify` source fetches are pinned to an immutable Git commit SHA and verified via SHA-256 (`shasum -a 256 -c`) before compilation.

## Reporting a Vulnerability

If you discover a security vulnerability, please **do not** open a public GitHub issue. Use GitHub's private **Security Advisories** feature on this repository so we can investigate, verify, and release a fix responsibly.
