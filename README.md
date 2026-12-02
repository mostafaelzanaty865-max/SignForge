# SignForge

**Open-source Windows desktop studio for iOS sideloading, IPA patching, 7-day Wi-Fi auto-renewal, and one-click Zero-PC `LiveContainer + SideStore` provisioning (iOS 14 – iOS 27).**

> **ستوديو مفتوح المصدر لنظام ويندوز لتوقيع وتعديل وتثبيت تطبيقات iOS، وتجديدها تلقائياً عبر Wi-Fi قبل انتهاء الـ 7 أيام، وإعداد وضع بدون كمبيوتر (`LiveContainer + SideStore`) بضغطة واحدة (يدعم iOS 14 حتى iOS 27).**

![SignForge Signing Workbench](docs/screenshots/workbench-en.png)

---

## Screenshots

| 7-Day Renewal Shield (EN) | Zero-PC Independence Lab (`LiveContainer + SideStore`) |
| :---: | :---: |
| ![7-Day Renewal Shield](docs/screenshots/shield-en.png) | ![Zero-PC Lab](docs/screenshots/zeropc-en.png) |

<details open>
<summary><strong>Full Native Arabic Interface (RTL) — الواجهة العربية الكاملة</strong></summary>
<br />

![SignForge Arabic RTL](docs/screenshots/shield-ar.png)

</details>

---

## Why SignForge?

Most Windows iOS sideloading tools force you to choose between closed-source utilities or stitching together three separate CLI tools. **SignForge** combines the entire workflow into a single native desktop application (`Tauri v2` + `Rust` + `Python` + `React`) with first-class **Arabic (RTL)** and **English (LTR)** interfaces:

| Capability | SignForge | Sideloadly | AltServer | iloader |
| :--- | :---: | :---: | :---: | :---: |
| **100% Open Source** | Yes | No | Partial | Yes |
| **Exclusive Per-PC Private Anisette v3 + LockoutGuard** | Yes | N/A | Local Mail/iCloud | Yes |
| **Native Rust Signer (`apple-codesign` Slot 5 + Slot 7 DER + WWDR G3)** | Yes | Custom | Custom | Yes |
| **Trusted Device + SMS 2FA** | Yes | Yes | Yes | Yes |
| **7-Day Wi-Fi Auto-Refresh Background Tray Shield** | Yes | Limited | Yes | No |
| **One-Click `LiveContainer + SideStore` (App Group + `ALTCertificate` + 128 Keychain Groups)** | Yes | Manual | Partial | Yes |
| **iOS 17.4–27 Combined `RPPairing` (Ed25519) + Lockdown Auto-Push via USB** | Yes | No | No | Yes |
| **IPA Inspector (Pure-Python CgBI Icon Uncrusher + Mach-O Arch) & Patcher** | Yes | Yes | No | No |
| **1-Year `.p12` + `.mobileprovision` Vault (with Cert Fingerprint Match)** | Yes | No | No | No |
| **Hybrid iOS Companion App (PC-First Wi-Fi + Embedded Rust Zero-PC)** | Yes | No | Partial | No |
| **Full Arabic (RTL) & English (LTR) Native UI** | Yes | No | No | No |

---

## Key Features

- **SignForge Mobile & All-in-One (`SignForge-AllInOne.ipa` + `SignForge-iOS.ipa`):** Native SwiftUI iPhone companion + unlimited 100%-native App Container (`iOS 15–27`, Arabic RTL + English LTR) in a single 1-App-ID slot:
  - **Unified Container Launchpad:** Scans installed Container apps, uncrushes Apple CgBI icons via pure Rust, launches any app at 100% native device speed in 1 tap, and generates collision-free 1-tap Home Screen WebClip app icons with each app's real icon.
  - **On-Device Pure-Rust IPA Studio & App Cloner:** Inspects `.ipa` Mach-O architectures, icons, and App ID costs directly on iPhone; renames apps, clones Bundle IDs for duplicate installs, strips PlugIns/Watch extensions, and downloads direct `.ipa` URLs with live progress.
  - **Dual-Engine Hybrid Auto-Renewal:** Races all PC interfaces (LAN, Hotspot, Tailscale) in parallel for zero-VPN renewal, AND embeds a pure-Rust (`isideload` + `idevice` + `rustls` + `ring`) on-device signer over `LocalDevVPN` (`10.7.0.1`) with sequential multi-app renewal, self-renewal, Apple Shortcuts `AppIntents`, `BGAppRefreshTask`, System Doctor, and a concurrent Anisette v3 speed benchmarker.
- **Native Cryptographic iOS Signing (`rcodesign`):** Signs arm64 bundles on Windows with Slot 5 XML Entitlements, Slot 7 DER Entitlements (required on iOS 15–27), Team ID in `CodeDirectory`, full Apple WWDR G3 certificate chain, wildcard entitlement expansion (`TEAMID.*`), and Unix `+x` (`0o755`) ZIP permissions — verified cryptographically before packaging.
- **Exclusive Per-PC Private Anisette v3 + LockoutGuard:** Provisions a private, persistent per-PC Apple ADI identity stored locally in `%LOCALAPPDATA%\SignForge\anisette_v3.json` (so your PC never shares a public v1 machine ID with other users) and contacts mutually-compatible HTTPS Anisette v3 endpoints to mint fresh per-session OTPs, backed by a 60-second anti-lockout cooldown on risky Apple error codes.
- **Zero-PC Independence Lab (`LiveContainer + SideStore`):** Automatically registers the Apple Developer Portal App Group (`APG3427HIY`), injects `ALTCertificate.p12` + `ALTDeviceID` + 128 isolated LiveContainer keychain access groups, enables `EnableWifiDebugging`, generates a combined **iOS 17.4–27 RemotePairing (`RPPairing` Ed25519) + Lockdown** pairing file, and delivers it straight into `/Documents/SideStore/Documents/ALTPairingFile.mobiledevicepairing` over USB.
- **7-Day Renewal Shield (with Native Direct Wi-Fi Discovery):** Runs quietly in the Windows system tray, discovers paired iPhones directly over LAN Wi-Fi (`_apple-mobdev2._tcp` mDNS + TCP 62078 Lockdown — even with iTunes closed, on iTunes 12.13+, or with iOS Private Wi-Fi Address enabled), monitors live on-device provisioning lifetimes via `misagent`, and silently re-signs apps over Wi-Fi or USB before expiry (preserving 100% of app data) with DPAPI-encrypted credential storage.
- **IPA Studio & Pre-Sign Patcher:** Extracts uncrushed CgBI PNG app icons, Mach-O architectures, frameworks, and App ID budgets; supports display name override, Bundle ID cloning, version/MinOS override, Files/iTunes document sharing, and extension stripping.
- **System Doctor:** Instant 7-point diagnostics covering `rcodesign`, Apple Root/WWDR G3 certs, Private Anisette v3 identity, `usbmuxd` (`127.0.0.1:27015`), Apple Mobile Device drivers, USB PnP interfaces, and Anisette v3 latency.

---

## Architecture

```mermaid
flowchart LR
    UI["Tauri v2 Native Shell + Tray\n(React 19 · Tailwind v4 · AR RTL / EN LTR)"]
    API["Local FastAPI Engine\n127.0.0.1:18420 · Origin-Locked"]
    GSA["Apple GrandSlam SRP-6a\nPrivate Anisette v3 · Dev Portal"]
    SIGN["Native Rust Signer\napple-codesign (rcodesign)"]
    DEV["pymobiledevice3\nLockdown · RPPairing · HouseArrest · Misagent"]
    VAULT["Local Vault (%LOCALAPPDATA%\\SignForge)\nSQLite WAL · Windows DPAPI"]

    UI <-->|HTTP + WebSocket| API
    API --> GSA
    API --> SIGN
    API --> DEV
    API --> VAULT
```

---

## Quick Start

### Option 1: Portable Windows x64 Release (No Python or Rust Required)
1. Install Apple's direct 64-bit iTunes drivers from [apple.com/itunes/download/win64](https://www.apple.com/itunes/download/win64) *(recommended — installs Apple Mobile Device + Bonjour services for automatic Wi-Fi discovery and renewal; Windows 11 Microsoft Store **Apple Devices** also works over USB and LAN Wi-Fi)*.
2. Download `SignForge-v1.2.0-Windows-x64-Portable.zip` (and `SignForge-AllInOne.ipa` / `SignForge-iOS.ipa`) from [**GitHub Releases**](https://github.com/mostafaelzanaty865-max/SignForge/releases/latest) and extract it.
3. Run `SignForge.exe`. *(Windows 11 includes WebView2 out of the box; on older Windows 10 builds without Edge WebView2, install the [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/en-us/microsoft-edge/webview2/). If Windows SmartScreen appears on first launch because the binary is community open-source without a paid EV certificate, click **More info → Run anyway**).*

### Option 2: Build & Run From Source (Developers)

**Prerequisites (Windows 10/11):** Python 3.12+ (`uv`), Node.js 20+, Rust (`cargo`) with Visual Studio C++ Build Tools (MSVC linker), and Apple Mobile Device drivers.

```powershell
# One-command developer setup (backend deps, frontend build, rcodesign.exe)
.\install.ps1

# Launch SignForge
.\start-signforge.ps1
```

To build the self-contained portable Windows release ZIP locally:

```powershell
.\scripts\build-release.ps1 -Version 1.0.6
```

---

## Running Tests

SignForge includes a self-contained backend test suite (including a synthetic arm64 Mach-O IPA fixture for cryptographic `rcodesign` Slot 5/Slot 7/WWDR G3/Unix-permission verification, DPAPI vault round-trips, CORS origin enforcement, and SSRF protection):

```powershell
cd backend
uv run pytest tests/test_engine.py -v
```

---

## Security & Privacy

- All user data, DPAPI-encrypted credentials, SQLite database, and private Anisette v3 state stay strictly on your PC inside `%LOCALAPPDATA%\SignForge`.
- The local engine binds exclusively to `127.0.0.1:18420` and rejects cross-origin mutating requests and external WebSocket connections.
- Always prefer a secondary Apple ID when sideloading with a free Personal Team account.
- See [SECURITY.md](SECURITY.md) for full details.

---

## Credits & Licensing

- **Copyright © 2026 Mostafa Elzanaty.**
- Licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE).
- Powered by open-source community projects including [`apple-codesign`](https://github.com/indygreg/apple-platform-rs), [`pymobiledevice3`](https://github.com/doronz88/pymobiledevice3), [`Tauri v2`](https://v2.tauri.app/), and open Apple protocol research from the [`SideStore`](https://github.com/SideStore/SideStore), [`LiveContainer`](https://github.com/LiveContainer/LiveContainer), and [`isideload`](https://github.com/nab138/isideload) communities.
- UI design system follows Damir Sokolovsky's **unslop** design guide, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

> **Disclaimer:** SignForge is an independent open-source developer tool and is not affiliated with, endorsed by, or sponsored by Apple Inc. Use SignForge only to sign and test software you own or are legally authorized to install on your own devices.
