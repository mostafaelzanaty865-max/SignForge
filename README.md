# SignForge

[![Latest Release](https://img.shields.io/github/v/release/mostafaelzanaty865-max/SignForge?color=3b82f6&label=Release)](https://github.com/mostafaelzanaty865-max/SignForge/releases/latest)
[![Windows CI](https://github.com/mostafaelzanaty865-max/SignForge/actions/workflows/ci-release.yml/badge.svg)](https://github.com/mostafaelzanaty865-max/SignForge/actions/workflows/ci-release.yml)
[![iOS Build](https://github.com/mostafaelzanaty865-max/SignForge/actions/workflows/ios-build.yml/badge.svg)](https://github.com/mostafaelzanaty865-max/SignForge/actions/workflows/ios-build.yml)
[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-4cc38a.svg)](LICENSE)
[![Platforms](https://img.shields.io/badge/Platforms-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20iOS%2015%E2%80%9327-19191b)](#quick-start)

**Open-source 4-stack ecosystem for iOS sideloading, Mach-O `.dylib`/`.deb` tweak injection, 1-tap hardware JIT (PC + Zero-PC iOS), unlimited 100%-native multi-app containers (`LiveProcess`), 3-tier zero-delay notifications, curated open-source repo updates, and hybrid 7-day auto-renewal (Windows, macOS, Linux & iOS 15–27).**

> **منظومة مفتوحة المصدر متكاملة (ويندوز + ماك + لينكس + تطبيق آيفون + حاوية تطبيقات غير محدودة) لتوقيع وحقن التويكات `.dylib`/`.deb` وتفعيل JIT بضغطة زر (بدون كمبيوتر أو عبر الكمبيوتر)، وتشغيل أكثر من تطبيق في نفس الوقت عبر `LiveProcess`، ودليل سورسات مفتوحة المصدر مع فحص التحديثات الذكي، وإشعارات فورية من 3 طبقات، ونسخ احتياطي مشفّر `.sfbak` حتى iOS 27.**

[Quick Start](#quick-start) · [Multi-App Multitask & Zero-Delay Notifications](docs/MULTITASK_AND_NOTIFICATIONS.md) · [Architecture](#architecture) · [Changelog](CHANGELOG.md) · [Security](SECURITY.md)

![SignForge Signing Workbench](docs/screenshots/workbench-en.png)

---

## Screenshots

### Native iOS App (`SignForge-AllInOne` v1.4.0 — iOS 15–27)

| 7-Day Shield & LiveProcess Multi-App (EN) | 3-Tier Zero-Delay Container Alerts (EN) |
| :---: | :---: |
| <img src="docs/screenshots/ios-shield-en.png" alt="SignForge iOS 7-Day Shield and LiveProcess Multi-App" width="310" /> | <img src="docs/screenshots/ios-notifications-en.png" alt="SignForge iOS 3-Tier Zero-Delay Container Notifications" width="310" /> |

| System Doctor & Anisette v3 Benchmark (EN) | الواجهة العربية الكاملة RTL — درع التجديد |
| :---: | :---: |
| <img src="docs/screenshots/ios-settings-en.png" alt="SignForge iOS System Doctor and Anisette v3 Benchmark" width="310" /> | <img src="docs/screenshots/ios-shield-ar.png" alt="SignForge iOS Arabic RTL Renewal Shield" width="310" /> |

### Windows Desktop Studio (v1.4.0 — Windows x64)

| 7-Day Renewal Shield (EN) | Zero-PC & Companion Bridge Lab |
| :---: | :---: |
| ![7-Day Renewal Shield](docs/screenshots/shield-en.png) | ![Zero-PC Lab](docs/screenshots/zeropc-en.png) |

<details open>
<summary><strong>Full Native Arabic Desktop Interface (RTL) — واجهة الكمبيوتر العربية الكاملة</strong></summary>
<br />

![SignForge Arabic RTL](docs/screenshots/shield-ar.png)

</details>

---

## What Makes SignForge v1.5 Different?

Most iOS sideloading tools force you to choose between closed-source desktop utilities or juggling multiple fragile apps on your iPhone. **SignForge** unifies **four tightly integrated stacks** — **Cross-Platform Desktop (`Windows`, `macOS`, `Linux` — `Tauri v2` + `React 19` + `FastAPI`)**, **Native iOS (`SwiftUI`)**, **Pure-Rust On-Device Core (`mobile-core` FFI)**, and the **`SignForge-AllInOne` Unlimited Container (`LiveContainer` + `LiveProcess.appex`)** — with first-class **Arabic (RTL)** and **English (LTR)** UX:

| Capability | SignForge v1.5 | Sideloadly | AltServer | SideStore + LC | iloader |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **100% Open Source (GPL-3.0) + Windows / macOS / Linux** | Yes | No | Partial | Yes | Yes |
| **Built-In `.dylib` / `.deb` Mach-O Tweak Injector (PC + On-Device iOS)** | Yes | PC Only | No | No | No |
| **1-Tap Hardware JIT Enabler (PC + Zero-PC On-Device iOS 17–27)** | Yes | No | Partial | Separate App | No |
| **All-in-One iPhone App + Unlimited Native Container (1 Slot)** | Yes | No | No | Manual 2-step | No |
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

### 4. Windows Desktop Studio (`Tauri v2` + `React 19` + `FastAPI`)
- **2-Step Native Cryptographic Signing (`rcodesign`):** Signs nested `.appex` extensions (like `PlugIns/LiveProcess.appex`) individually first and passes `--exclude` on the parent pass so **both Slot 5 XML and Slot 7 DER entitlements** are freshly sealed with the Apple WWDR G3 chain and verified cryptographically before installation (fixing an upstream `rcodesign 0.29.0` nested DER bug that caused `0xe8008015` on iOS 15–27).
- **Exclusive Per-PC Private Anisette v3 + LockoutGuard:** Provisions a persistent per-PC ADI identity in `%LOCALAPPDATA%\SignForge\anisette_v3.json` with a 60-second anti-lockout cooldown on risky Apple error codes.
- **7-Day Wi-Fi Tray Shield:** Discovers paired iPhones directly over LAN Wi-Fi (`_apple-mobdev2._tcp` mDNS + TCP 62078 Lockdown), syncs live `misagent` expiration dates, and renews silently in the background.
- **System Doctor:** Instant diagnostics covering `rcodesign`, Apple Root/WWDR G3 certs, Private Anisette v3 identity, `usbmuxd`, Apple Mobile Device drivers, USB PnP interfaces, and live Anisette mirror latencies.

---

## Architecture

```mermaid
flowchart TB
    subgraph PC["Windows Desktop Studio (x64)"]
        UI["Tauri v2 Native Shell + System Tray\nReact 19 · Tailwind v4 · AR RTL / EN LTR"]
        API["Local FastAPI Engine (127.0.0.1:18420)\nOrigin/Host Guard · Graceful Shutdown"]
        SIGN["2-Step Native Rust Signer (rcodesign)\nFresh Slot 5 XML + Slot 7 DER · WWDR G3"]
        GSA["Apple GrandSlam SRP-6a + Dev Portal\nPrivate Anisette v3 · LockoutGuard"]
        DEV["pymobiledevice3\nLockdown · RPPairing Ed25519 · HouseArrest · Misagent"]
        VAULT["Local Vault (%LOCALAPPDATA%\\SignForge)\nSQLite WAL · Windows DPAPI"]
        COMP["Opt-In Companion Bridge (:18421)\nBearer Auth · LAN / Tailscale · Patch Allowlist"]
    end

    subgraph IOS["SignForge-AllInOne on iPhone (iOS 15–27)"]
        SWIFT["SignForge Mobile (SwiftUI)\nLaunchpad · IPA Studio · Repo Store · 3-Tier Alerts"]
        CORE["Pure-Rust mobile-core (Static FFI)\nisideload · idevice · apple-codesign-quick · CgBI"]
        LC["LiveContainer + PlugIns/LiveProcess.appex\nUnlimited Native Apps · Simultaneous Multitask · JIT-less ZSign"]
        NOTIF["3-Tier Zero-Delay Notification Engine\nTier 1 TweakLoader · Tier 2 Live SSE · Tier 3 ntfy APNs"]
    end

    UI <-->|HTTP + WS| API
    API --> GSA
    API --> SIGN
    API --> DEV
    API --> VAULT
    API <--> COMP

    COMP <-->|Wi-Fi / Tailscale HTTPS-ready LAN| SWIFT
    DEV -->|USB / Direct Wi-Fi Install + Auto-Push| LC
    SWIFT <-->|C FFI| CORE
    SWIFT <-->|App Group + Launch URLs| LC
    SWIFT <--> NOTIF
    CORE -->|LocalDevVPN Same-Subnet Loopback| LC
```

---

## Repository Layout

```text
signforge/
├── backend/                # FastAPI signing & device engine (Python 3.12, pymobiledevice3, SRP-6a, 28 pytest tests)
│   ├── api/                # REST + WebSocket routes (origin/host-locked)
│   ├── core/               # apple_gsa, signer, pipeline, ipa_studio, device_manager, auto_refresh, companion, db, vault
│   └── tests/              # Comprehensive unit & synthetic Mach-O cryptographic test suite
├── frontend/               # React 19 + TypeScript + Tailwind v4 desktop UI (Dark Graphite AR RTL / EN LTR)
├── src-tauri/              # Tauri v2 native Windows desktop shell, system tray, Job Object & graceful shutdown
├── mobile-core/            # Pure-Rust iOS static library (libsignforge_core.a) for Zero-PC signing, CgBI & IPA patching
├── ios/                    # Native SwiftUI SignForge Mobile app + XcodeGen project.yml
│   └── SignForgeMobile/    # Core (AppStore, ContainerBridge, NotificationManager, RustCoreBridge) & Views
├── scripts/                # Portable Windows x64 release bundler (build-release.ps1)
├── docs/                   # User guides (Multitask & Zero-Delay Notifications) and UI screenshots
├── .github/workflows/      # Automated Windows CI/Release (ci-release.yml) & macOS iOS/All-in-One builds (ios-build.yml)
└── codemagic.yaml          # Fast Apple Silicon M2 iOS build workflow
```

---

## Quick Start

### Option 1: Ready-to-Use Releases (Windows + iPhone)
1. **Install Apple Drivers on Windows:** Install Apple's 64-bit iTunes drivers from [apple.com/itunes/download/win64](https://www.apple.com/itunes/download/win64) *(recommended for full Bonjour + Wi-Fi discovery; Microsoft Store **Apple Devices** also works)*.
2. **Download Release v1.4.0** from [**GitHub Releases**](https://github.com/mostafaelzanaty865-max/SignForge/releases/latest):
   - **`SignForge-v1.4.0-Windows-x64-Portable.zip`** — extract and run `SignForge.exe` *(no Python or Rust needed)*.
   - **`SignForge-AllInOne.ipa`** — *(Recommended)* SignForge Mobile + Unlimited Multi-App Container (`LiveProcess.appex`) in **1 Apple ID slot**.
   - **`SignForge-iOS.ipa`** — Standalone SignForge Mobile app (without Container).
3. **Install on iPhone:** Drop `SignForge-AllInOne.ipa` into SignForge PC → click **Sign & Install**. SignForge automatically signs `PlugIns/LiveProcess.appex`, registers your App Group, arms JIT-less ZSign, and pushes your Zero-PC pairing file + Companion token over USB/Wi-Fi.
4. **Next Steps:** See [docs/MULTITASK_AND_NOTIFICATIONS.md](docs/MULTITASK_AND_NOTIFICATIONS.md) to enable **Simultaneous Multi-App (Spotify + WhatsApp)**, **Zero-Delay 3-Tier Notifications**, and **iOS 26.4+/27 `LocalDevVPN`**.

### Option 2: Build & Run From Source (Developers)

**Prerequisites (Windows 10/11):** Python 3.12+ (`uv`), Node.js 20+, Rust (`cargo`) with Visual Studio C++ Build Tools (MSVC), and Apple Mobile Device drivers.

```powershell
# One-command developer setup (backend deps, frontend build, rcodesign.exe)
.\install.ps1

# Launch SignForge
.\start-signforge.ps1
```

Build the self-contained portable Windows x64 release ZIP locally:

```powershell
.\scripts\build-release.ps1 -Version 1.4.0
```

---

## Running Tests & Verification

SignForge ships automated test suites across all stacks:

```powershell
# 1. PC Backend unit, security, LiveProcess & cryptographic rcodesign tests (28 tests)
cd backend
uv run pytest tests/test_engine.py -v

# 2. Pure-Rust iOS mobile-core FFI, CgBI, entitlements & 2FA cancellation tests (5 tests)
cd ..\mobile-core
cargo test -- --nocapture

# 3. Frontend TypeScript strict check + Vite production bundle
cd ..\frontend
npm run build

# 4. Native Tauri v2 desktop shell check
cd ..\src-tauri
cargo check
```

> iOS binaries (`SignForge-iOS.ipa` and `SignForge-AllInOne.ipa`) are compiled automatically on macOS via GitHub Actions ([`.github/workflows/ios-build.yml`](.github/workflows/ios-build.yml)) or Codemagic ([`codemagic.yaml`](codemagic.yaml)) with SHA-256-pinned `dylibify` and automated `MH_DYLIB` + `PlugIns/LiveProcess.appex` smoke checks.

---

## Security & Privacy

- All PC credentials, SQLite WAL state, and private Anisette v3 identities remain strictly local inside `%LOCALAPPDATA%\SignForge` encrypted with **Windows DPAPI**.
- All iOS credentials (Apple ID password, Companion token, private `ntfy` Bearer tokens) are stored atomically in **iOS Hardware Keychain** (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
- Local API binds exclusively to `127.0.0.1:18420` with strict Origin/Host/WebSocket validation, SSRF `ip.is_global` guards, and an explicit Companion patch allowlist.
- Always prefer a secondary Apple ID when sideloading with a free Personal Team account.
- Read [SECURITY.md](SECURITY.md) for the full 4-stack security model.

---

## Credits & Licensing

- **Copyright © 2026 Mostafa Elzanaty.**
- Licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE).
- Powered by open-source community projects including [`apple-codesign`](https://github.com/indygreg/apple-platform-rs), [`pymobiledevice3`](https://github.com/doronz88/pymobiledevice3), [`Tauri v2`](https://v2.tauri.app/), and open Apple protocol research from the [`SideStore`](https://github.com/SideStore/SideStore), [`LiveContainer`](https://github.com/LiveContainer/LiveContainer), [`isideload`](https://github.com/nab138/isideload), and [`idevice`](https://github.com/jkcoxson/idevice) communities.
- UI design system follows Damir Sokolovsky's **unslop** design guide, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

> **Disclaimer:** SignForge is an independent open-source developer tool and is not affiliated with, endorsed by, or sponsored by Apple Inc. Use SignForge only to sign and test software you own or are legally authorized to install on your own devices.
