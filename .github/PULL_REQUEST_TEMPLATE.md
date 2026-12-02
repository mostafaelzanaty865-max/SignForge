## Summary
- Briefly explain what this PR changes and why.

## Checklist
- [ ] `backend`: `uv run pytest tests/test_engine.py -v` passes
- [ ] `mobile-core`: `cargo test -- --nocapture` passes
- [ ] `frontend`: `npm run build` passes
- [ ] `src-tauri`: `cargo check` passes
- [ ] Arabic (RTL) and English (LTR) strings updated in sync (if UI changed)
- [ ] Verified no personal credentials, UDIDs, Team IDs, or private keys are included
