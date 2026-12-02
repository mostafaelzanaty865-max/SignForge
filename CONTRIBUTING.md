# Contributing to SignForge

Thank you for helping improve **SignForge**!

## Architecture Overview (4 Stacks)

| Directory | Stack | Purpose |
| :--- | :--- | :--- |
| `backend/` | Python 3.12 · FastAPI · `pymobiledevice3` | Windows PC signing, Apple GrandSlam/Portal, Companion bridge, 7-Day Tray Shield |
| `frontend/` | React 19 · TypeScript · Tailwind v4 · Vite | Dark Graphite Desktop UI (Arabic RTL + English LTR) |
| `src-tauri/` | Rust · Tauri v2 | Native Windows desktop shell, tray icon, single-instance mutex, Win32 Job Object |
| `mobile-core/` | Rust (`aarch64-apple-ios`) | Pure-Rust static FFI library (`isideload`, `idevice`, `apple-codesign-quick`, CgBI) |
| `ios/` | SwiftUI · XcodeGen (`project.yml`) | Native iOS app (`SignForge-iOS.ipa` + `SignForge-AllInOne.ipa` Container runtime) |

## Development Prerequisites

### Windows Desktop (Windows 10/11)
- **Python 3.12+** and [`uv`](https://docs.astral.sh/uv/)
- **Node.js 20+** and `npm`
- **Rust (stable)** with `cargo` + Visual Studio C++ Build Tools (MSVC)
- **Apple Mobile Device Drivers / iTunes 64-bit**

```powershell
.\install.ps1
```

### iOS / `mobile-core` (macOS for Xcode builds, Windows/Linux/macOS for Rust unit tests)
- **Rust (stable)** + `rustup target add aarch64-apple-ios`
- **Xcode 16+**, **XcodeGen** (`brew install xcodegen`), and **`ldid`** (`brew install ldid`)

## Running All Tests & Checks

```powershell
# 1. Backend tests (28 tests including cryptographic rcodesign & LiveProcess verification)
cd backend
uv run pytest tests/test_engine.py -v

# 2. Pure-Rust mobile-core unit tests (5 tests including entitlements, 2FA cancel & CgBI)
cd ..\mobile-core
cargo test -- --nocapture

# 3. Frontend strict TypeScript + Vite build
cd ..\frontend
npm run build

# 4. Tauri v2 shell check
cd ..\src-tauri
cargo check
```

## Contribution Guidelines

- **Zero Secrets or Personal Data:** Never commit real Apple IDs, passwords, UDIDs, Team IDs, `.p12` certificates, `.mobileprovision` profiles, `.mobiledevicepairing` records, API tokens, or `.ipa` files.
- **Sync Lockfiles:** Whenever updating versions or dependencies, keep `backend/uv.lock`, `frontend/package-lock.json`, `mobile-core/Cargo.lock`, and `src-tauri/Cargo.lock` in sync so locked CI builds pass.
- **Bilingual UI Parity:** Keep both **Arabic (`RTL`)** and **English (`LTR`)** copy in sync across `frontend/src/i18n.ts` and `ios/SignForgeMobile/Core/L10n.swift`, and enforce `.leftToRight` on URLs, IPs, Bundle IDs, and OTP inputs.
- **Tests Required:** Add self-contained regression tests in `backend/tests/test_engine.py` and/or `mobile-core/src/lib.rs` for every security or signing change.
- **UI Consistency:** Follow the Dark Graphite design tokens (`frontend/src/styles.css` and `ios/SignForgeMobile/Views/Theme.swift`).
