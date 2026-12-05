# Contributing to SignForge

Thank you for helping improve **SignForge**!

## Architecture Overview (5 Surfaces)

| Directory | Stack | Purpose |
| :--- | :--- | :--- |
| `backend/` | Python 3.12 · FastAPI · `pymobiledevice3` | Cross-platform desktop signing, Mach-O injector, 1-Tap JIT + DDI, Apple GrandSlam/Portal, Companion bridge, 7-Day Tray Shield |
| `frontend/` | React 19 · TypeScript · Tailwind v4 · Vite | Dark Graphite Desktop UI (Arabic RTL + English LTR) |
| `src-tauri/` | Rust · Tauri v2 | Cross-platform desktop shell (Windows / macOS / Linux), instant splash, tray icon, graceful shutdown |
| `mobile-core/` | Rust (`aarch64-apple-ios` + host CLI) | Pure-Rust static FFI library (`isideload`, `idevice`, `apple-codesign-quick`, CgBI, Mach-O injector) + standalone `signforge-cli` |
| `ios/` | SwiftUI · XcodeGen (`project.yml`) | Native iOS app (`SignForge-iOS.ipa` + `SignForge-AllInOne.ipa` Container runtime) |

## Development Prerequisites

### Windows Desktop (Windows 10/11)
- **Python 3.12+** and [`uv`](https://docs.astral.sh/uv/)
- **Node.js 22+** and `npm`
- **Rust (stable)** with `cargo` + Visual Studio C++ Build Tools (MSVC)
- **Apple Mobile Device Drivers / iTunes 64-bit**

```powershell
.\install.ps1
```

### macOS / Linux Desktop
- **Python 3.12+** (`uv`), **Node.js 22+**, **Rust (stable)**
- On Linux: `libwebkit2gtk-4.1-dev libappindicator3-dev librsvg2-dev patchelf libssl-dev usbmuxd`

```bash
(cd backend && uv sync --dev --locked)
(cd frontend && npm ci && npm run build)
cargo install apple-codesign --version 0.29.0 --root bin
```

### iOS / `mobile-core` (macOS for Xcode builds; Windows/Linux/macOS for Rust unit tests & CLI)
- **Rust (stable)** + `rustup target add aarch64-apple-ios`
- **Xcode 16+**, **XcodeGen** (`brew install xcodegen`), and **`ldid`** (`brew install ldid`)

## Running All Tests & Checks

```bash
# 1. Backend tests (36 tests including cryptographic rcodesign, LiveProcess, tweak injector & security)
cd backend && uv run pytest tests/ -v

# 2. Pure-Rust mobile-core & CLI unit tests (11 tests including entitlements, symlink/Zip-Slip, CgBI & Mach-O)
cd ../mobile-core && cargo test -- --nocapture && cargo run --bin signforge-cli -- version

# 3. Frontend strict TypeScript + Vite build
cd ../frontend && npm run build

# 4. Tauri v2 shell check
cd ../src-tauri && cargo check
```

## Contribution Guidelines

- **Zero Secrets or Personal Data:** Never commit real Apple IDs, passwords, UDIDs, Team IDs, `.p12` certificates, `.mobileprovision` profiles, `.mobiledevicepairing` records, `.sfbak` backups, API tokens, or `.ipa` files.
- **Sync Lockfiles:** Whenever updating versions or dependencies, keep `backend/uv.lock`, `frontend/package-lock.json`, `mobile-core/Cargo.lock`, and `src-tauri/Cargo.lock` in sync so locked CI builds pass.
- **Bilingual UI Parity:** Keep both **Arabic (`RTL`)** and **English (`LTR`)** copy in sync across `frontend/src/i18n.ts` and `ios/SignForgeMobile/Core/L10n.swift`, and enforce `dir="ltr"` / `.leftToRight` on URLs, IPs, Bundle IDs, versions, and OTP inputs.
- **Tests Required:** Add self-contained regression tests in `backend/tests/` and/or `mobile-core/src/lib.rs` for every security or signing change.
- **UI Consistency:** Follow the Dark Graphite design tokens (`frontend/src/styles.css` and `ios/SignForgeMobile/Views/Theme.swift`).
