# Changelog

All notable changes to **SignForge** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [2.1.0] - 2026-12-05

Comprehensive line-by-line security, stability, UX, and cross-platform audit across all 5 SignForge surfaces (Pure-Rust `mobile-core` + `signforge-cli`, Python `backend`, Native `iOS` SwiftUI, React 19 + Tauri v2 Desktop, and CI/CD + Packaging).

### Fixed — Pure-Rust `mobile-core` & `signforge-cli`
- **Pairing File Validator (`profile_parser.rs`):** Fixed `sf_validate_pairing_file` failing valid `.mobiledevicepairing` files due to an invalid ASCII `"CERTIFICATE"` check on DER `CertificateDer` bytes; now verifies `host_private_key` via `PrivateKeyDer::from_pem_slice`.
- **Self-Healing `HeartbeatGuard` & Zero-PC JIT (`device_ops.rs`, `jit.rs`):** Wrapped `HeartbeatClient::connect` in an 8s timeout, eliminated zombie background tasks when `HeartbeatGuard` is created, reset reconnect counters only after `send_polo()` succeeds, placed `start_heartbeat_guard` inside the 20s JIT timeout, and validated GDB `"OK"`, `vAttach`, and `"D"` responses.
- **2-Phase Zero-PC Installer & Security (`jobs.rs`):** Replaced recursive AFC upload with an iterative single-buffer streamer preserving symlinks (`LinkType::Symlink`), enforcing cancel checks & bounded timeouts, guarding post-90% TLS EOF verification against pre-existing installs (`!was_installed`), enforcing strict relative `..` & symlink-ancestor checks in `extract_ipa_safely`, setting `0o600` POSIX permissions on SPD caches, and preventing terminal job states from being overwritten after cancellation.
- **Mach-O Injector, CgBI Uncrusher & CLI (`macho_injector.rs`, `ipa_inspector.rs`, `signforge_cli.rs`):** Added streaming byte caps + 64 MiB LZMA memlimit across `.gz`/`.xz`/`.lzma`/`.zst` `.deb` decompression, added `FAT_MAGIC_64` support, remapped `libsubstrate.dylib` -> `@rpath/libsubstrate.dylib` + `.framework` main binaries, tightened CgBI IHDR validation, fixed CWD output path handling & `0o755` Mach-O permissions, and fixed CLI `help` exit code & `anisette-bench` status reporting.

### Fixed — Python Backend Engine (`backend/`)
- **Auto-Vault Sync & Standalone Renewal (`pipeline.py`, `device_manager.py`):** Smart host priority + fallback target lookup (`com.signforge.allinone` / `com.signforge.mobile`), exact `target_bundle_id` filename keying, atomic `.sfpart` + `rename` HouseArrest uploads with `skip_if_same_size` deduplication, automatic pruning of superseded old PC cached IPAs, and per-team vaulted random `.p12` passwords with per-job isolated credential directories.
- **Hardware JIT Enabler & DDI (`jit_enabler.py`, `routes.py`):** Fixed `ProcessControl(dvt)` context management, `sendall`/`recv_any` socket calls, RSD `create_service_connection`, tunneld handle cleanup in `finally`, GDB ACK/reply validation, and HTTP 400 propagation when `mount_ddi` fails.
- **SSRF Redirect Protection, Backup Hardening & Concurrency (`anisette.py`, `repo_directory.py`, `companion.py`, `backup_vault.py`, `routes.py`, `db.py`, `auto_refresh.py`, `main.py`):** Added `httpx` redirect-hook SSRF validation across all remote fetches, recursive secret stripping & schema-validated `.sfbak` restore (with PBKDF2 offloaded to `to_thread`), atomic SQLite `claim_app_for_refresh` preventing duplicate renewal races, `Content-Security-Policy` headers, startup stale temp cleanup, and macOS/Linux parent-PID watchdog + cross-platform System Doctor checks.
- **Mach-O Injector & Signer (`macho_injector.py`, `signer.py`, `ipa_studio.py`):** Added bounded `backports.zstd` streaming & `FAT_MAGIC_64` / `libsubstrate.dylib` remapping, wildcard `.appex` signing & Windows long-path support, and bounded ZIP entry reads.

### Fixed — Native iOS App (`ios/`)
- **Reliable iOS 27 Container Handoffs (`ContainerBridge.swift`, `AppStore.swift`):** Prevented unconditional `SIGKILL` when FrontBoard rejects `__PayloadURL` on iOS 27 (falls back cleanly to `LCSharedUtils`), downloaded repo IPAs via cancellable `StreamingIpaDownloader` before staging into `Documents/Inbox/`, and fixed direct **Open**, notification taps, and Home Screen WebClips so they always launch the exact requested app instead of clearing `selected` into the empty launcher.
- **Networking, Background & Notifications (`CompanionClient.swift`, `WebClipServer.swift`, `SignForgeIntents.swift`, `NotificationManager.swift`):** Raised `CompanionClient` resource timeout from 15s to 180s and fixed `host:port` vs IPv6 parsing, locked `WebClipProfileServer` strictly to `127.0.0.1` with synchronous `beginBackgroundTask`, prevented double `setTaskCompleted` crashes in `BGAppRefreshTask`, serialized `NtfyRelayService` token/cursor updates, and validated `ntfy` URLs before saving.
- **Job Lifecycle, Performance & 375pt/RTL Polish (`AppStore.swift`, `Views/*.swift`):** Fixed stuck placeholder jobs & idle-timer leaks, polled ALL batch PC renewal jobs, passed `normalizedLocalVpnIp` to JIT, added concurrent CgBI icon uncrushing + memoized repo updates + banner auto-dismiss, fixed 375pt header/badge wrapping across Shield/Install/Sources/Pairing, surfaced actionable update alerts in Settings, and added a close button + localization on QR camera denial.

### Fixed — Desktop React UI & Tauri v2 (`frontend/` + `src-tauri/`)
- **Tauri v2 Native Shell (`main.rs`, `tauri.conf.json`):** Added `.on_new_window` opening external `http(s)` links in the OS default browser via argv-safe launchers, replaced hardcoded startup URL with an instant dark splash screen + async port navigation, made system tray non-fatal on minimal Linux desktops, added macOS Dock `RunEvent::Reopen`, canonicalized symlinked executables (Homebrew), passed `SIGNFORGE_PARENT_PID`, and cleaned up Win32 Job Object handles on failure & drop.
- **React Desktop Views (`frontend/src/`):** Fixed `DoctorView` 60-second checklist IDs, offline/error update checker states, and restored language sync; fixed `ReposJitView` `mountDdi` error status, paired-device picker, and search/"Show all" toggles; lifted `WorkbenchView` selections to `App.tsx`, added multi-file + local `.framework`/`.bundle` tweak injection & accurate Watch App ID math; added shared clipboard fallback, global drop-navigation guard, disabled cursor CSS cascade fix, and Wi-Fi `RemotePairing` USB warnings.

### Fixed — CI/CD, Packaging & Docs
- Switched macOS release runners to `macos-15-intel` (`macOS-x64`, Intel + Apple Silicon via Rosetta 2) with unified PyInstaller `signforge_engine.spec` + live `/api/health` frozen-engine smoke tests across Windows, macOS, and Linux, plus dynamic asset-verified `latest.json` (zero 404 URLs).
- Isolated `contents: write` into a dedicated `release-ios` job in `ios-build.yml`, fixed `codemagic.yaml` `--lib` flag & `CFBundleURLTypes[0]`, fixed `winget` `RelativeFilePath: signforge.exe`, updated Homebrew cask to `macOS-x64-Portable.tar.gz`, and fixed the swapped `signforge-cli inject` argument order in `README.md`.

---

## [2.0.3] - 2026-12-04

### Fixed
- **`Multi` Button Exit-to-Home-Screen Fix on iOS 27 (`ContainerBridge.swift`):**
  - Switched `launchContainerAppInMultitask` to use `LCSharedUtils.launchToGuestAppWithClassicMode(0)` (same reliable path as **Open Multi-App Stage**) instead of private FrontBoard `__PayloadURL`, which iOS 27 rejected without private entitlements. Tapping **Multi** on any Container app now reliably opens LiveContainer's Multi-App Stage with Multitask armed.
- **Standalone App Icons in 7-Day Shield (`ShieldTabView.swift`, `AppStore.swift`, `device_manager.py`, `auto_refresh.py`):**
  - Fixed `ShieldAppCard` failing to render `data:image/png;base64,...` Data URIs from SignForge PC (now strips any `data:image/...;base64,` prefix cleanly).
  - Added live `SpringBoardServicesService.get_icon_pngdata` icon fetching (cached in memory) on SignForge PC for all detected sideloaded apps (`AyuGram`, `EeveeSpotify`, `SignForge`, etc.).
  - Added persistent on-device icon disk cache (`sf_app_icons/`) + SignForge self-icon fallback + background Pure-Rust `IPA_Vault` CgBI icon hydration so standalone apps display crisp icons in **both** PC Companion and Zero-PC modes.

---

## [2.0.2] - 2026-12-04

### Fixed
- **LiveProcess Multi-App Relaunch Race & Primary URL Scheme (`CFBundleURLTypes[0]`):**
  - Fixed a race condition where `ContainerBridge.relaunchHostContainer(payloadURL:)` delivered `signforge://livecontainer-launch?...` back into the still-running `SignForge Mobile` process (`AppStore.handleIncomingURL`) before `SIGKILL`, which accidentally fell back to single-app mode. Added `ContainerBridge.isRelaunchingToHost` guard + matched `LCSharedUtils.m`'s 2-call FrontBoard relaunch pattern (`tries = 2`) so the fresh process cold-boots directly into LiveContainer's Multi-App Host UI (`LiveProcess.appex` Virtual Windows + Dock).
  - Placed `"signforge"` at `CFBundleURLTypes[0]` in `SignForge-AllInOne.ipa` (`ios-build.yml`) so LiveContainer's `NSUserDefaults.lcAppUrlScheme` and `TweakLoader` natively recognize `signforge://livecontainer-launch?...` Home Screen icons when switching between 2+ running Container apps (e.g. Music + Instagram) without closing SignForge.

---

## [2.0.1] - 2026-12-04

### Fixed
- **True Simultaneous Multi-App Multitask (`LiveProcess.appex` — e.g. Music/Spotify + Instagram together):**
  - Fixed a bug in `ContainerBridge.launchContainerAppInMultitask` where setting `selected = folderName` bypassed LiveContainer's Host UI (`VirtualWindowsHostView` + `MultitaskDock`) and launched the app in single-app process-replacement mode.
  - Now clears `selected` & `LCOpenSideStore` and delivers `signforge://livecontainer-launch?...` via FrontBoard `__PayloadURL`, booting LiveContainer's real Multi-App Stage with `LCLaunchMultitaskMaximized = true`, `LCMaxOneAppOnStage = false`, and `LCMultitaskBottomWindowBar = true` so 2+ Container apps run simultaneously in separate `LiveProcess.appex` processes without ever force-closing SignForge.
  - Added a 1-tap **"Open Multi-App Stage"** button directly inside the Shield tab's Multitask card, and updated notification taps to open in Multitask mode when enabled so tapping an alert never kills background music.
- **Guest App Icons on Container Notification Banners (`NotificationManager.swift`):**
  - Attached each Container app's real uncrushed PNG icon via `UNNotificationAttachment` + thread grouping (`sf_container_<folder>`) so Container notifications visually identify the exact guest app right inside the banner (works on Free Apple IDs with zero extra entitlements).

---

## [2.0.0] - 2026-12-04

### Added
- **Resilient 2-Phase Streaming Zero-PC Installer (`mobile-core` v2.0.0):**
  - Replaced single-shot `isideload::install_app` with a custom 2-phase streaming installer (`upload_and_install_resilient`) that streams AFC uploads in 512 KiB chunks (zero 100+ MB RAM spikes on 4 GB iPhones such as iPhone 11 Pro), explicitly closes `AfcClient` before opening `InstallationProxyClient`, refreshes a **self-healing auto-reconnecting `HeartbeatGuard`** before both AFC upload and install, automatically retries transient `UnexpectedEof` / `close_notify` resets against already-uploaded `PublicStaging/` without re-uploading, and verifies install success via `InstallationProxyClient::get_apps` if `installd` drops TLS at `>= 90%`.
  - Automatically keeps the iPhone screen awake (`UIApplication.shared.isIdleTimerDisabled = true`) while any signing/install job is active so iOS never suspends `LocalDevVPN` mid-transfer.
- **PC Auto-Vault Sync (`backend/core/pipeline.py`):**
  - Every `.ipa` signed and installed from SignForge Desktop (both `SignForge-AllInOne.ipa` and standalone apps) is now automatically copied into SignForge Mobile's on-device `IPA_Vault` over HouseArrest right after install, so Zero-PC `"Renew All"` works on Day 1 without manual IPA import.
- **First-Class On-Device Standalone Zero-PC Install (`InstallTabView.swift`):**
  - Promoted Standalone Home Screen Zero-PC installation (outside Container, zero PC required) side-by-side with Unlimited Container install, with automatic vault caching for 7-day renewals.
- **Standalone Pure-Rust CLI (`signforge-cli`):**
  - New zero-Python, zero-OpenSSL native CLI binary (`Windows x64`, `macOS arm64`, `Linux x64`) built directly from `mobile-core`: `version`, `inspect`, `inject`, `patch`, `anisette-bench`, and `jit`.
- **Full `.deb` Compression Coverage (`gz` + `xz` + `lzma` + `zst`):**
  - Added pure-Rust `lzma-rs` (`data.tar.xz` / `data.tar.lzma`) and `ruzstd` (`data.tar.zst`) decompression to `mobile-core`, plus Python `.zst` support in `backend/core/macho_injector.py`.
- **Auto-Mount Developer Disk Image (DDI) for 1-Tap JIT:**
  - Automatically mounts the matching iOS Developer Disk Image (`pymobiledevice3.services.mobile_image_mounter.auto_mount`) before enabling PC JIT, plus a dedicated `POST /api/jit/mount-ddi/{udid}` endpoint and 1-click **Auto-Mount DDI** button in Desktop **Repos & JIT**.
- **Independent 5-Platform Release CI & Update Manifest (`latest.json`):**
  - Decoupled per-OS verification & release jobs (`Windows x64 + CLI`, `macOS arm64 + CLI`, `Linux x64 + CLI`, `iOS`) so one runner never blocks another, added `workflow_dispatch`, and auto-published `latest.json` on every tagged release.

### Fixed
- **90% `UnexpectedEof: peer closed connection without sending TLS close_notify` on Zero-PC Renewals (iOS 27 / iPhone 11 Pro):** Resolved root cause across streaming AFC, `AfcClient` lifecycle, self-healing Heartbeat, keep-awake idle timer, and automatic `PublicStaging` retry/verification.
- **375pt iPhone Compact Layout Polish (`Theme.swift` + `ShieldTabView.swift`):** Prevented `SFKeycap` version pills (`v2.0.0`) from wrapping onto 2 lines and redesigned `ShieldAppCard` with a spacious 2-row footer so app names, `Vault Ready` badges, `JIT`, and `Renew Now` buttons never truncate on iPhone 11 Pro / SE screens.

---

## [1.5.0] - 2026-12-03

### Added
- **Built-In Mach-O Tweak Injector (`.dylib` / `.deb` / `.framework` / `.bundle`) — PC & On-Device iOS:**
  - Pure-Python (`backend/core/macho_injector.py`) and Pure-Rust (`mobile-core/src/macho_injector.rs`) ARM64/Fat `LC_LOAD_DYLIB` injector requiring zero macOS-only CLI dependencies (`optool`/`insert_dylib` not needed).
  - Native Debian `ar` `.deb` archive unpacker with path-traversal protection and automatic in-place legacy CydiaSubstrate `@rpath` remapping.
  - Integrated into Desktop **Workbench → Pre-sign bundle patching** and iOS **Install → On-Device IPA Studio**.
- **1-Tap Hardware JIT Enabler (`CS_DEBUGGED`) — PC & Pure-Rust Zero-PC iOS:**
  - Pure-Rust On-Device Zero-PC JIT (`mobile-core/src/jit.rs` + `sf_enable_jit` FFI) using `idevice` `CoreDeviceProxy` + `jktcp` software tunnel + `RsdHandshake` + DVT `ProcessControl` + `DebugProxy` (`vAttach` → clean `D` detach) over `LocalDevVPN` for iOS 17–27.
  - Desktop PC JIT (`backend/core/jit_enabler.py` + `/api/jit/*`) supporting iOS 14–16 Lockdown debugserver and iOS 17–27 CoreDevice RSD tunnels.
- **Official Open-Source Repo Directory & Smart Update Tracker (Desktop + iOS):**
  - Curated 100% open-source repository directory (`AltStore Official`, `SideStore Community`, `UTM`, `Provenance`) with SSRF-hardened HTTPS catalog fetching.
  - Semantic version comparator stripping Free Team 10-character suffixes to highlight 1-tap `Update Available (vX → vY)` badges across Desktop (**Repos & JIT**) and iOS (**Sources**).
- **Encrypted Profile Backup & Restore (`.sfbak`) + 60-Second Setup Checklist + In-App Update Checker:**
  - PBKDF2-HMAC-SHA256 (600,000 iterations) + AES-256-GCM encrypted `.sfbak` export/import for repos, Shield policy, and Anisette mirrors (Apple ID passwords and P12 private keys strictly excluded).
  - Interactive 60-second setup checklist and GitHub latest release update checker on Desktop & iOS.
- **Cross-Platform Desktop (`Windows + macOS Apple Silicon + Linux x64`) & Package Manager Manifests:**
  - Cross-platform AES-256-GCM local vault (`0o600` key) on macOS/Linux (keeping native DPAPI on Windows), Unix-safe Tauri engine discovery, 3-OS GitHub Actions CI & Release pipeline, plus `packaging/winget/` and `packaging/homebrew/` manifests.

## [1.4.0] - 2026-12-02

### Added
- **Simultaneous Multi-App Multitask (`PlugIns/LiveProcess.appex`):**
  - Preserves and provisions `PlugIns/LiveProcess.appex` (`<main>.LiveProcess` App ID + shared App Group + 128 LiveContainer keychain access groups) during both **SignForge PC** and **Zero-PC (`mobile-core` Rust)** signing so users can run 2+ Container apps at the same time (e.g., modded Spotify + modded WhatsApp) inside 1 Free Apple ID slot while still stripping unused extensions (`ShareExtension`, `LaunchAppExtension`).
  - Added 1-tap **Shared App Converter** in `ContainerBridge.swift` (atomic bundle + `LCDataUUID`/`LCContainers` migration with automatic rollback), global Multitask toggle, per-app `Multi` launch button, and `Shared`/`Multi` badges in `ShieldTabView`.
- **Zero-Delay 3-Tier Container Notification System:**
  - **Tier 1 (Native Hooks + Cold Launch):** Enforces `dontLoadTweakLoader = false` and `dontInjectTweakLoader = false` when enabling Container notifications; adds `@UIApplicationDelegateAdaptor(SignForgeAppDelegate.self)` with a thread-safe cold-launch tap queue (`markAppReadyAndFlushPending`) so tapping alerts when terminated launches the exact guest app cleanly.
  - **Tier 2 (Real-Time Live SSE `< 200ms`):** Actor-isolated `NtfyRelayService` using `URLSession.bytes(for:)` with exponential reconnect backoff, iOS Keychain Bearer token support for private topics, native `?poll=1&since=<lastSeenId>` cursor polling, `.timeSensitive` interruption level, and lifecycle start/stop hooks on `scenePhase`.
  - **Tier 3 (Locked-Screen APNs Bridge `< 0.5s`):** 1-tap `ntfy://` deep-link subscription in the official App Store `ntfy` app plus ready-to-copy `Click: signforge://livecontainer-launch?...` deep link and `curl` webhook snippets.
- **Rust `mobile-core` Engine Upgrades:**
  - Added `sf_cancel_job` and `sf_clear_credentials_cache` C FFI exports, 4 Tokio worker threads, panic-catching sideload supervisor, global `SIDELOAD_LOCK`, RAII temporary workspace cleanup (`TempDirGuard`), and `spawn_blocking` offload for extract/sign/cleanup so iOS `HeartbeatGuard` is never starved.
  - Direct `apple-codesign-quick::sign_bundle` signing with `expand_entitlements_for_bundle` matching SignForge PC's wildcard and 128 LiveContainer keychain groups 1:1.
  - Added 300s 2FA timeout, validate-before-consume `submit_2fa`, atomic `0o600` SPD cache writes, and `MaxCertsBehavior::Prompt` protecting `"SignForge PC"` certificates.
- **PC Backend, Frontend, Tauri & CI Hardening:**
  - Graceful `POST /api/system/shutdown` endpoint used by Tauri before force-kill so SQLite WAL flushes cleanly.
  - Strict JSON `/api/health` validation and Win32 Job Object handle cleanup in `src-tauri/src/main.rs`.
  - Dynamic engine version readout in Desktop `Sidebar`, exponential WebSocket reconnect backoff, drag-depth counter in `WorkbenchView`, and concurrent per-device action tracking in `DevicesView`.
  - Pinned `dylibify` to immutable commit SHA + SHA-256 checksum verification, least-privilege GitHub Actions `permissions: contents: read`, and automated `MH_DYLIB` + `PlugIns/LiveProcess.appex` CI smoke checks.

### Fixed
- **Nested `.appex` Signing (`0xe8008015` on iOS 15–27):** Worked around an upstream `rcodesign 0.29.0` bug that preserved stale Slot 7 DER entitlements on nested `.appex` bundles during recursive signing by signing each extension as a primary bundle first and passing `--exclude <rel_ext>` on the parent pass.
- **XcodeGen `Info.plist` Overwrite Bug:** Removed the `info:` generator block in `ios/project.yml` so Xcode compiles the checked-in `SignForgeMobile/Info.plist` with authentic `v1.4.0 (build 11)`, permissions, `BGTaskSchedulerPermittedIdentifiers`, and URL schemes intact in both `SignForge-iOS.ipa` and `SignForge-AllInOne.ipa`.
- **Tri-State App Group Preservation (PC + Mobile):** Fixed renewal wiping App-Group-less apps (such as `AyuGram` on `/Library/AppGroupFallback`) on both PC and Zero-PC engines.
- **Security Hardening:** Fixed `UnboundLocalError` in `auto_refresh.py`, replaced PowerShell toast string interpolation with environment variables, enforced `CompanionPatchOptions` allowlist (`extra="forbid"`, blocking `inject_dylibs`), tightened SSRF checks to `ip.is_global` (blocking CGNAT/Tailscale), stripped `companion_token_enc` from `GET /api/shield/apps`, guarded `hmac.compare_digest` against non-ASCII Bearer headers, and capped CgBI deflate-bomb expansion in Rust.
- **iOS UX Fixes:** Fixed `selfRenewSignForge()` and `installRepoApp()` placeholder deadlock, fixed `Optional("...")` display in `PairingTabView`, fixed WebClip server fallback icon and `beginBackgroundTask` lifecycle, added explicit camera authorization handling in `QRScannerSheet`, and added LTR enforcement on technical inputs + OTP Done toolbar.

---

## [1.3.4] - 2026-12-01

### Fixed
- Preserved installed app `application-groups` during on-device Zero-PC renewal so `AyuGram` / Telegram forks never lose `/Library/AppGroupFallback` login data.

## [1.3.3] - 2026-12-01

### Fixed
- Case-insensitive Apple Developer Portal App ID and App Group resolution for exact in-place Zero-PC renewals plus extension bundle ID patching.

## [1.3.2] - 2026-12-01

### Added
- Persistent minimized floating job pill on iOS with auto-reopen when Apple 2FA is requested.
- On-device Apple GrandSlam SPD session caching and job concurrency lock.

## [1.3.1] - 2026-11-30

### Added
- iOS `HeartbeatGuard` keep-alive for `iOS 17.4–27` Wireless/Loopback installations.
- Automatic `iOS 26.4+ / iOS 27` Wi-Fi subnet `/32` helper for `LocalDevVPN`.
- Codemagic Apple Silicon `mac_mini_m2` CI workflow (`codemagic.yaml`).

## [1.3.0] - 2026-11-30

### Added
- Unified Cobalt-Graphite iOS UI matching SignForge Windows Desktop 1:1 with custom machined SignForge App Icon (`SFAppIcon`).
- Initial Container Notification Booster (`fixLocalNotification`, `fixBackgroundTaskIdentifiers`, `ntfy` relay polling) and exact in-place Zero-PC renewal.

## [1.2.0] - 2026-11-29

### Added
- **SignForge All-in-One (`SignForge-AllInOne.ipa`):** Embedded dylibified `SignForge Mobile` inside the `LiveContainer` runtime with automatic JIT-less ZSign arming, Unified Container Launchpad, 1-tap Home Screen WebClip app icons, On-Device Pure-Rust IPA Studio & App Cloner, CgBI PNG Uncrusher, AltStore/SideStore JSON Repo Store, Apple Shortcuts `AppIntents`, `BGAppRefreshTask`, and concurrent Anisette v3 speed benchmarker.

## [1.1.0] - 2026-11-28

### Added
- **SignForge Mobile Companion Bridge:** Opt-in LAN/Tailscale pairing server (`:18421`) with QR pairing, Bearer token auth, and parallel multi-interface auto-discovery from iPhone.
- Embedded pure-Rust `mobile-core` static library (`aarch64-apple-ios`) for on-device Zero-PC signing over `LocalDevVPN`.

## [1.0.0] - 2026-11-26

### Added
- Initial public release of **SignForge Desktop (Windows x64)**: Tauri v2 + React 19 + FastAPI engine, native `rcodesign` Slot 5/Slot 7/WWDR G3 signing, Exclusive Per-PC Private Anisette v3 + LockoutGuard, 7-Day Wi-Fi Auto-Refresh Tray Shield, Direct Wi-Fi mDNS discovery, IPA Inspector & Patcher, 1-Year `.p12` Vault, Zero-PC `RPPairing` export, System Doctor, and full Arabic (RTL) + English (LTR) interface.
