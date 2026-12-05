# SignForge

[![Latest Release](https://img.shields.io/github/v/release/mostafaelzanaty865-max/SignForge?color=3b82f6&label=Release)](https://github.com/mostafaelzanaty865-max/SignForge/releases/latest)
[![Website](https://img.shields.io/badge/Website-SignForge%20Pages-3b82f6)](https://mostafaelzanaty865-max.github.io/SignForge/)
[![CI & Release](https://github.com/mostafaelzanaty865-max/SignForge/actions/workflows/ci-release.yml/badge.svg)](https://github.com/mostafaelzanaty865-max/SignForge/actions/workflows/ci-release.yml)
[![iOS Build](https://github.com/mostafaelzanaty865-max/SignForge/actions/workflows/ios-build.yml/badge.svg)](https://github.com/mostafaelzanaty865-max/SignForge/actions/workflows/ios-build.yml)
[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-4cc38a.svg)](LICENSE)
[![Platforms](https://img.shields.io/badge/Platforms-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20iOS%2015%E2%80%9327-19191b)](#quick-start)

**Open-source 5-surface ecosystem for iOS sideloading: Cross-Platform Desktop (`Windows`, `macOS`, `Linux`), Native iOS (`SwiftUI`), Unlimited Multi-App Container (`SignForge-AllInOne` + `LiveProcess`), Pure-Rust On-Device Core (`mobile-core` FFI), and Standalone Pure-Rust CLI (`signforge-cli`) — featuring Mach-O `.dylib`/`.deb` (`gz`/`xz`/`lzma`/`zst`) tweak injection, Auto-Mount DDI 1-Tap Hardware JIT, PC Auto-Vault Sync, Resilient 2-Phase Zero-PC Installer, 3-Tier Zero-Delay Notifications, Curated Open-Source Repos, and 7-Day Auto-Renewal (iOS 15–27).**

> **منظومة مفتوحة المصدر متكاملة (ويندوز + ماك + لينكس + أداة CLI بلغة Rust + تطبيق آيفون وحاوية بلا حدود) لتوقيع وحقن التويكات `.dylib`/`.deb` وتفعيل JIT بضغطة زر مع تحميل DDI تلقائياً، ومزامنة تلقائية لملفات IPA إلى خزنة الآيفون من اليوم الأول، وتثبيت مستقل على الشاشة الرئيسية بدون كمبيوتر عبر محرك Rust ثنائي المراحل فائق الثبات، وتشغيل عدة تطبيقات معاً عبر `LiveProcess`، وإشعارات فورية من 3 طبقات حتى iOS 27.**

[Website & Downloads](https://mostafaelzanaty865-max.github.io/SignForge/) · [Quick Start](#quick-start) · [1-Tap iOS Repo (`repo.json`)](https://mostafaelzanaty865-max.github.io/SignForge/repo.json) · [Multi-App Multitask & Zero-Delay Notifications](docs/MULTITASK_AND_NOTIFICATIONS.md) · [Architecture](#architecture) · [Changelog](CHANGELOG.md) · [Security](SECURITY.md)

> **Official AltStore / SideStore / Feather Source:** `https://mostafaelzanaty865-max.github.io/SignForge/repo.json` — or open the [SignForge Website](https://mostafaelzanaty865-max.github.io/SignForge/#ios-source) on iPhone for 1-tap **Add to SideStore / AltStore / Feather**.

![SignForge Signing Workbench](docs/screenshots/workbench-en.png)

---

## Screenshots

### Native iOS App (`SignForge-AllInOne` v2.1.0 — iOS 15–27)

| 7-Day Shield & LiveProcess Multi-App (EN) | 3-Tier Zero-Delay Container Alerts (EN) |
| :---: | :---: |
| <img src="docs/screenshots/ios-shield-en.png" alt="SignForge iOS 7-Day Shield and LiveProcess Multi-App" width="310" /> | <img src="docs/screenshots/ios-notifications-en.png" alt="SignForge iOS 3-Tier Zero-Delay Container Notifications" width="310" /> |

| System Doctor & Anisette v3 Benchmark (EN) | الواجهة العربية الكاملة RTL — درع التجديد |
| :---: | :---: |
| <img src="docs/screenshots/ios-settings-en.png" alt="SignForge iOS System Doctor and Anisette v3 Benchmark" width="310" /> | <img src="docs/screenshots/ios-shield-ar.png" alt="SignForge iOS Arabic RTL Renewal Shield" width="310" /> |

### Cross-Platform Desktop Studio (v2.1.0 — Windows / macOS / Linux)

| 7-Day Renewal Shield (EN) | Open-Source Repos & 1-Tap JIT + Auto-DDI |
| :---: | :---: |
| ![7-Day Renewal Shield](docs/screenshots/shield-en.png) | ![Open-Source Repos and 1-Tap JIT](docs/screenshots/repos-jit-en.png) |

| Zero-PC & Companion Bridge Lab | Full Native Arabic Interface (RTL) |
| :---: | :---: |
| ![Zero-PC Lab](docs/screenshots/zeropc-en.png) | ![SignForge Arabic RTL](docs/screenshots/shield-ar.png) |

---

## What Makes SignForge v2.1 Different?

Most iOS sideloading tools force you to choose between closed-source desktop utilities or juggling multiple fragile apps on your iPhone. **SignForge v2.1** unifies **five tightly integrated surfaces** — **Cross-Platform Desktop (`Windows`, `macOS`, `Linux` — `Tauri v2` + `React 19` + `FastAPI`)**, **Standalone Pure-Rust CLI (`signforge-cli`)**, **Native iOS (`SwiftUI`)**, **Pure-Rust On-Device Core (`mobile-core` FFI)**, and the **`SignForge-AllInOne` Unlimited Container (`LiveContainer` + `LiveProcess.appex`)** — with first-class **Arabic (RTL)** and **English (LTR)** UX:

| Capability | SignForge v2.1 | Sideloadly | AltServer | SideStore + LC | iloader |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **100% Open Source (GPL-3.0) + Windows / macOS / Linux + Pure-Rust CLI** | Yes | No | Partial | Yes | Yes |
| **Built-In `.dylib` / `.deb` (`gz`/`xz`/`lzma`/`zst`) Mach-O Tweak Injector** | Yes (PC + iOS + CLI) | PC Only | No | No | No |
| **1-Tap Hardware JIT + Auto-Mount DDI (PC + Zero-PC On-Device iOS 17–27)** | Yes | No | Partial | Separate App | No |
| **PC Auto-Vault Sync (Day-1 Zero-PC Renewal Without Manual Import)** | Yes | No | No | No | No |
| **Resilient 2-Phase Streaming Zero-PC Installer + Self-Healing Heartbeat** | Yes | N/A | N/A | Basic | N/A |
| **All-in-One iPhone App + Unlimited Container + Standalone Zero-PC Install** | Yes | No | No | Manual 2-step | No |
| **Simultaneous Multi-App (`LiveProcess.appex` + Shared Apps)** | Yes (Auto-Signed) | No | No | Manual | No |
| **3-Tier Zero-Delay Container Notifications (Hooks + SSE + APNs Bridge)** | Yes | No | No | Tier 1 Only | No |
| **Official Open-Source Repo Directory + Smart Update Tracker** | Yes (PC + iOS) | No | Partial | iOS Only | No |
| **Encrypted `.sfbak` Profile Backup (AES-256-GCM) & 60s Onboarding** | Yes | No | No | No | No |
| **Hybrid Renewal: Parallel PC LAN/Tailscale + On-Device Rust Zero-PC** | Yes | PC Only | PC Only | VPN Only | PC Only |
| **iOS 26.4+ / iOS 27 Same-Subnet `LocalDevVPN` Auto-Helper** | Yes | N/A | N/A | Manual | N/A |
| **Tri-State App Group Preservation (Protects AyuGram / Telegram Data)** | Yes | No | No | No | No |
| **2-Step Nested `.appex` Signing (Fresh Slot 5 XML + Slot 7 DER + WWDR G3)** | Yes | Custom | Custom | Partial | Partial |
| **Full Native Arabic (RTL) & English (LTR) Desktop + iOS UI** | Yes | No | No | No | No |

---

## Core Capabilities

### 1. `SignForge-AllInOne.ipa` — Unlimited Apps & Simultaneous Multi-App Multitask
Install **one** app (`SignForge-AllInOne.ipa`) using a single Free Apple ID slot and run unlimited `.ipa` apps at **100% native ARM64 speed** (zero JIT required on iOS 26/27 — `jitless_cert.json` ZSign is armed automatically on install):
- **Run 2+ Modded Apps Simultaneously (`PlugIns/LiveProcess.appex`):** Keep modded **Spotify** playing in the background (or in a floating Virtual Window) while using modded **WhatsApp** at the exact same time inside the same Container slot.
- **1-Tap Shared App Converter:** Atomically migrates any private Container app + all its `LCDataUUID` / `LCContainers` folders into the shared App Group (with automatic rollback on failure) so `LiveProcess` and Dual-Container modes share live data seamlessly.
- **Unified Container Launchpad & 1-Tap Home Screen Icons:** Uncrushes real Apple CgBI PNG icons in pure Rust and serves collision-free `.mobileconfig` WebClips (`signforge://livecontainer-launch?...`) from an ephemeral background-protected loopback server.

### 2. Zero-Delay 3-Tier Container Notification System
Free Apple IDs cannot hold Apple remote APNs push certificates, so SignForge provides a cohesive **3-Tier Notification Architecture** with zero perceived delay (see full setup in [docs/MULTITASK_AND_NOTIFICATIONS.md](docs/MULTITASK_AND_NOTIFICATIONS.md)):

| Tier | Mechanism | Delivery Latency | Works When Screen Locked? |
| :---: | :--- | :---: | :---: |
| **Tier 1** | **Native Container Hooks + `TweakLoader`** (`fixLocalNotification` + `fixBackgroundTaskIdentifiers` + `SignForgeAppDelegate` cold-launch tap queue) | Instant (`< 50ms`) | Local timers / scheduled alerts |
| **Tier 2** | **Real-Time Foreground Live SSE (`ntfy`)** (`URLSession.bytes` streaming + Keychain Bearer Tokens + atomic per-folder cursor polling `?poll=1&since=<id>`) | Real-time (`< 200ms`) | While foreground + `BGAppRefreshTask` |
| **Tier 3** | **Locked-Screen APNs Bridge** (1-tap `ntfy://` subscription in the free App Store `ntfy` app + ready-to-copy `Click: signforge://livecontainer-launch?...` deep link) | **Sub-second (`< 0.5s`)** | **Yes — 0% battery drain, real Apple APNs** |

### 3. Hybrid Zero-PC (`mobile-core` Rust) + PC Companion Bridge
- **PC-First Zero-VPN Renewal:** Races all PC interfaces (LAN Wi-Fi, Hotspot, Tailscale) in parallel over an authenticated Companion bridge so apps renew silently at home without toggling any VPN.
- **Pure-Rust On-Device Zero-PC Engine (`isideload` + `idevice` + `apple-codesign-quick`):** Renews all 7-day apps — including `SignForge` itself — directly on iPhone over `LocalDevVPN` with:
  - **iOS 26.4+ / iOS 27 Wi-Fi Subnet Auto-Helper:** Computes matching unused `/32` Tunnel/Device IPs in your current Wi-Fi subnet and auto-probes active `utun*` peers.
  - **Apple GrandSlam SPD Session Cache (`0o600`):** Eliminates repeated 2FA prompts across renewals, with automatic 300s 2FA timeout, live cancel button, and minimized floating progress pill that auto-reopens if 2FA is requested.
  - **Tri-State App Group Preservation:** Inspects live installed entitlements on iPhone before provisioning so apps like **AyuGram / Telegram** (installed without App Groups on `/Library/AppGroupFallback`) **never lose their chats or login state** during renewal.
  - **AltStore / SideStore JSON Repo Store**, **On-Device IPA Studio & App Cloner**, **Concurrent Anisette v3 Speed Benchmarker**, **Apple Shortcuts (`AppIntents`)**, and **`BGAppRefreshTask`**.

### 4. Cross-Platform Desktop Studio (`Tauri v2` + `React 19` + `FastAPI`)
- **2-Step Native Cryptographic Signing (`rcodesign`):** Signs nested `.appex` extensions (like `PlugIns/LiveProcess.appex`) individually first and passes `--exclude` on the parent pass so **both Slot 5 XML and Slot 7 DER entitlements** are freshly sealed with the Apple WWDR G3 chain and verified cryptographically before installation (fixing an upstream `rcodesign 0.29.0` nested DER bug that caused `0xe8008015` on iOS 15–27).
- **Exclusive Per-PC Private Anisette v3 + LockoutGuard:** Provisions a persistent per-PC ADI identity in `%LOCALAPPDATA%\SignForge\anisette_v3.json` (Windows), `~/Library/Application Support/SignForge/` (macOS), or `~/.local/share/signforge/` (Linux) with a 60-second anti-lockout cooldown on risky Apple error codes.
- **7-Day Wi-Fi Tray Shield:** Discovers paired iPhones directly over LAN Wi-Fi (`_apple-mobdev2._tcp` mDNS + TCP 62078 Lockdown), syncs live `misagent` expiration dates + `SpringBoard` app icons, and renews silently in the background.
- **System Doctor:** Instant cross-platform diagnostics covering `rcodesign`, Apple Root/WWDR G3 certs, Private Anisette v3 identity, `usbmuxd`, Apple Mobile Device drivers, USB interfaces, and live Anisette mirror latencies.

---

## Architecture

```mermaid
flowchart TB
    subgraph PC["Cross-Platform Desktop Studio (Windows / macOS / Linux)"]
        UI["Tauri v2 Native Shell + System Tray\nReact 19 · Tailwind v4 · AR RTL / EN LTR"]
        API["Local FastAPI Engine (127.0.0.1:18420)\nOrigin/Host/CSP Guard · Graceful Shutdown"]
        SIGN["2-Step Native Rust Signer (rcodesign)\nFresh Slot 5 XML + Slot 7 DER · WWDR G3"]
        GSA["Apple GrandSlam SRP-6a + Dev Portal\nPrivate Anisette v3 · LockoutGuard"]
        DEV["pymobiledevice3\nLockdown · RPPairing Ed25519 · HouseArrest · Misagent"]
        VAULT["Local Vault (DPAPI / AES-256-GCM)\nSQLite WAL · Encrypted .sfbak Backups"]
        COMP["Opt-In Companion Bridge (:18421)\nBearer Auth · LAN / Tailscale · Patch Allowlist"]
    end

    subgraph IOS["SignForge-AllInOne on iPhone (iOS 15–27)"]
        SWIFT["SignForge Mobile (SwiftUI)\nLaunchpad · IPA Studio · Repo Store · 3-Tier Alerts"]
        CORE["Pure-Rust mobile-core (Static FFI + CLI)\nisideload · idevice · apple-codesign-quick · CgBI"]
        LC["LiveContainer + PlugIns/LiveProcess.appex\nUnlimited Native Apps · Simultaneous Multitask · JIT-less ZSign"]
        NOTIF["3-Tier Zero-Delay Notification Engine\nTier 1 TweakLoader · Tier 2 Live SSE · Tier 3 ntfy APNs"]
    end

    UI <-->|HTTP + WS| API
    API --> GSA
    API --> SIGN
    API --> DEV
    API --> VAULT
    API <--> COMP

    COMP <-->|Wi-Fi / Tailscale LAN| SWIFT
    DEV -->|USB / Direct Wi-Fi Install + Auto-Vault Sync| LC
    SWIFT <-->|C FFI| CORE
    SWIFT <-->|App Group + Launch URLs| LC
    SWIFT <--> NOTIF
    CORE -->|LocalDevVPN Same-Subnet Loopback| LC
```

---

## Repository Layout

```text
signforge/
├── backend/                # FastAPI signing & device engine (Python 3.12, pymobiledevice3, SRP-6a, 36 pytest tests)
│   ├── api/                # REST + WebSocket routes (origin/host/CSP-locked)
│   ├── core/               # apple_gsa, signer, pipeline, ipa_studio, macho_injector, jit_enabler, device_manager, auto_refresh, companion, backup_vault, repo_directory, db, vault
│   └── tests/              # Comprehensive unit, security & synthetic Mach-O cryptographic test suite
├── frontend/               # React 19 + TypeScript + Tailwind v4 desktop UI (Dark Graphite AR RTL / EN LTR)
├── src-tauri/              # Tauri v2 cross-platform desktop shell, instant splash, tray icon, Job Object & graceful shutdown
├── mobile-core/            # Pure-Rust iOS static library (libsignforge_core.a) + standalone CLI (signforge-cli) (11 tests)
├── ios/                    # Native SwiftUI SignForge Mobile app + XcodeGen project.yml
│   └── SignForgeMobile/    # Core (AppStore, ContainerBridge, NotificationManager, RustCoreBridge) & Views
├── packaging/              # Windows Package Manager (winget) & Homebrew Cask manifests
├── scripts/                # Portable Windows x64 release bundler (build-release.ps1)
├── docs/                   # User guides (Multitask & Zero-Delay Notifications) and UI screenshots
├── .github/workflows/      # Cross-platform CI/Release (ci-release.yml) & macOS iOS/All-in-One builds (ios-build.yml)
└── codemagic.yaml          # Fast Apple Silicon M2 iOS build workflow
```

---

## Quick Start

### Option 1: Ready-to-Use Releases (Windows + macOS + Linux + CLI + iPhone)
1. **Install Apple Drivers on Windows:** Install Apple's 64-bit iTunes drivers from [apple.com/itunes/download/win64](https://www.apple.com/itunes/download/win64) *(recommended for full Bonjour + Wi-Fi discovery; Microsoft Store **Apple Devices** also works)*.
2. **Download Release v2.1.0** from [**GitHub Releases**](https://github.com/mostafaelzanaty865-max/SignForge/releases/latest):
   - **`SignForge-v2.1.0-Windows-x64-Portable.zip`** / **`macOS-x64-Portable.tar.gz`** / **`Linux-x64-Portable.tar.gz`** — extract and run *(no Python or Rust needed; macOS x64 runs natively on Intel and via Rosetta 2 on Apple Silicon)*.
   - **`SignForge-CLI-v2.1.0-*`** — Standalone zero-dependency Pure-Rust CLI (`inspect`, `inject`, `patch`, `anisette-bench`, `jit`).
   - **`SignForge-AllInOne.ipa`** — *(Recommended)* SignForge Mobile + Unlimited Multi-App Container (`LiveProcess.appex`) in **1 Apple ID slot**.
   - **`SignForge-iOS.ipa`** — Standalone SignForge Mobile app (without Container).
3. **Install on iPhone:** Drop `SignForge-AllInOne.ipa` (or any standalone `.ipa`) into SignForge Desktop → click **Sign & Install**. SignForge signs `PlugIns/LiveProcess.appex`, registers your App Group, arms JIT-less ZSign, pushes your Zero-PC pairing file + Companion token, **and automatically syncs every installed `.ipa` into your iPhone's `IPA_Vault`** so Zero-PC `"Renew All"` works on Day 1!
4. **Next Steps:** See [docs/MULTITASK_AND_NOTIFICATIONS.md](docs/MULTITASK_AND_NOTIFICATIONS.md) to enable **Simultaneous Multi-App (Spotify + WhatsApp)**, **Zero-Delay 3-Tier Notifications**, and **iOS 26.4+/27 `LocalDevVPN`**.

### Option 2: Standalone Pure-Rust CLI (`signforge-cli`)

```bash
# Inspect an IPA + CgBI icon + Mach-O architectures
signforge-cli inspect ./MyApp.ipa

# Inject .dylib / .deb (gz, xz, lzma, zst) directly into an IPA (zero macOS/Python needed)
signforge-cli inject ./MyApp.ipa ./MyTweak.deb ./Output.ipa

# Patch metadata / clone bundle ID / inject tweaks in one command
signforge-cli patch ./MyApp.ipa ./Output.ipa --bundle-id com.example.clone --file-sharing --tweak ./MyTweak.deb

# Benchmark Anisette v3 mirrors concurrently
signforge-cli anisette-bench

# Arm Hardware JIT over LocalDevVPN (iOS 17–27)
signforge-cli jit ./device.mobiledevicepairing 192.168.1.241 com.utmapp.UTM
```

### Option 3: Build & Run From Source (Developers)

**Prerequisites (Windows / macOS / Linux):** Python 3.12+ (`uv`), Node.js 22+, Rust (`cargo`), and Apple Mobile Device drivers (on Windows) or `usbmuxd` (on Linux).

```powershell
# Windows one-command setup & launch
.\install.ps1
.\start-signforge.ps1

# Build self-contained portable Windows x64 release ZIP locally
.\scripts\build-release.ps1 -Version 2.1.0
```

```bash
# macOS / Linux developer setup & run
(cd backend && uv sync --dev --locked)
(cd frontend && npm ci && npm run build)
cargo install apple-codesign --version 0.29.0 --root bin
(cd src-tauri && cargo run)
```

---

## Running Tests & Verification

SignForge ships **47 automated tests** across all stacks:

```bash
# 1. PC Backend unit, security, LiveProcess, tweak injector, JIT & crypto tests (36 tests)
cd backend && uv run pytest tests/ -v

# 2. Pure-Rust iOS mobile-core + signforge-cli tests (11 tests)
cd ../mobile-core && cargo test -- --nocapture && cargo run --bin signforge-cli -- version

# 3. Frontend TypeScript strict check + Vite production bundle
cd ../frontend && npm run build

# 4. Native Tauri v2 desktop shell check
cd ../src-tauri && cargo check
```

> iOS binaries (`SignForge-iOS.ipa` and `SignForge-AllInOne.ipa`) are compiled automatically on macOS via GitHub Actions ([`.github/workflows/ios-build.yml`](.github/workflows/ios-build.yml)) or Codemagic ([`codemagic.yaml`](codemagic.yaml)) with SHA-256-pinned `dylibify` and automated `MH_DYLIB` + `PlugIns/LiveProcess.appex` smoke checks.

---

## Security & Privacy

- All PC credentials, SQLite WAL state, and private Anisette v3 identities remain strictly local, encrypted with **Windows DPAPI** (on Windows) or a `0o600` per-machine **AES-256-GCM** key (on macOS/Linux).
- All iOS credentials (Apple ID password, Companion token, private `ntfy` Bearer tokens) are stored atomically in **iOS Hardware Keychain** (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
- Local API binds exclusively to `127.0.0.1:18420` with strict Origin/Host/WebSocket/CSP guards, SSRF `ip.is_global` redirect validation hooks, and an explicit Companion patch allowlist.
- Always prefer a secondary Apple ID when sideloading with a free Personal Team account.
- Read [SECURITY.md](SECURITY.md) for the full 5-surface security model.

---

## Credits & Licensing

- **Copyright © 2026 Mostafa Elzanaty.**
- Licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE).
- Powered by open-source community projects including [`apple-codesign`](https://github.com/indygreg/apple-platform-rs), [`pymobiledevice3`](https://github.com/doronz88/pymobiledevice3), [`Tauri v2`](https://v2.tauri.app/), and open Apple protocol research from the [`SideStore`](https://github.com/SideStore/SideStore), [`LiveContainer`](https://github.com/LiveContainer/LiveContainer), [`isideload`](https://github.com/nab138/isideload), and [`idevice`](https://github.com/jkcoxson/idevice) communities.
- UI design system follows Damir Sokolovsky's **unslop** design guide, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

> **Disclaimer:** SignForge is an independent open-source developer tool and is not affiliated with, endorsed by, or sponsored by Apple Inc. Use SignForge only to sign and test software you own or are legally authorized to install on your own devices.
