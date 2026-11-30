# Contributing to SignForge

Thank you for helping improve SignForge!

## Development Prerequisites (Windows 10/11)

- **Python 3.12+** and [`uv`](https://docs.astral.sh/uv/)
- **Node.js 20+** and `npm`
- **Rust (stable)** with `cargo` (for Tauri v2 and `apple-codesign`)
- **Apple Mobile Device Drivers / iTunes 64-bit** (direct Apple download recommended)

## Local Setup

```powershell
.\install.ps1
```

## Running Tests & Builds

```powershell
# Backend unit & cryptographic signing tests
cd backend
uv run pytest tests/test_engine.py -v

# Frontend typecheck & production bundle
cd ..\frontend
npm run build

# Native Tauri v2 desktop binary
cd ..\src-tauri
cargo check
```

## Guidelines

- Never commit real Apple credentials, `.p12` certificates, `.mobileprovision` profiles, `.mobiledevicepairing` records, or `.ipa` files.
- Keep `backend/core/` modules tested with self-contained fixtures in `backend/tests/test_engine.py`.
- Follow the project's Dark Graphite UI tokens (`frontend/src/styles.css`) and keep both Arabic (`RTL`) and English (`LTR`) strings in sync in `frontend/src/i18n.ts`.
