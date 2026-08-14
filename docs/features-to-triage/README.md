# Scrim — Features to triage

Rough, triage-ready feature briefs. Each file is a **starting point for the triage → plan → work pipeline** (ship-feature / ship-fleet), not a finished spec — triage expands assumptions and open questions.

**The rule (also in CLAUDE.md): every new feature request lands here FIRST** as a brief (copy `BRIEF-TEMPLATE.md`), then the pipeline runs on the brief. Never build a feature straight from chat — the brief is what makes the work resumable, reviewable, and visible to the orchestrators.

IDs: briefs are named `SCR-<slug>.md`; formal ledger IDs are allocated at triage (a serialized write — don't self-allocate). Grounding: cite `docs/deep-research/` reports and `OVERVIEW.md` where a brief's claims come from research rather than the owner's ask.

## How to read the `Pipeline` field

- **`web-pipeline`** — buildable/testable by the web pipeline (design-craft → triage → plan → work → Playwright acceptance).
- **`native / logic-only`** — pure Swift/Rust logic, fully verifiable off-device (`swift test` / `cargo test`).
- **`native / device-gated`** — needs a real device/simulator or signing to fully validate; the pipeline still delivers mocks + tested logic, on-device validation is a tracked follow-up.

## Index

| Brief | Surface | Pipeline | Priority |
|---|---|---|---|
| [`SCR-drive-oauth-keychain`](SCR-drive-oauth-keychain.md) | macos | native / device-gated | P0 |
| [`SCR-enumeration-and-sync-anchor`](SCR-enumeration-and-sync-anchor.md) | macos | native / logic-only | P0 |
| [`SCR-fetch-contents-materialization`](SCR-fetch-contents-materialization.md) | macos | native / device-gated | P0 |
| [`SCR-fileprovider-domain-lifecycle`](SCR-fileprovider-domain-lifecycle.md) | macos | native / device-gated | P0 |
| [`SCR-local-change-upload`](SCR-local-change-upload.md) | macos | native / device-gated | P0 |
| [`SCR-pin-offline-spike`](SCR-pin-offline-spike.md) | macos | native / device-gated | P0 |
| [`SCR-sync-state-store`](SCR-sync-state-store.md) | macos | native / logic-only | P0 |
| [`SCR-conflict-handling`](SCR-conflict-handling.md) | macos | native / logic-only | P1 |
| [`SCR-error-surfaces`](SCR-error-surfaces.md) | macos | native / device-gated | P1 |
| [`SCR-eviction-free-up-space`](SCR-eviction-free-up-space.md) | macos | native / device-gated | P1 |
| [`SCR-finder-badges-decorations`](SCR-finder-badges-decorations.md) | macos | native / device-gated | P1 |
| [`SCR-finder-custom-actions`](SCR-finder-custom-actions.md) | macos | native / device-gated | P1 |
| [`SCR-menubar-status-app`](SCR-menubar-status-app.md) | macos | native / device-gated | P1 |
| [`SCR-workspace-docs`](SCR-workspace-docs.md) | macos | native / logic-only | P1 |
| [`SCR-diagnostics-and-rebuild`](SCR-diagnostics-and-rebuild.md) | macos | native / device-gated | P2 |
| [`SCR-marketing-site`](SCR-marketing-site.md) | web | web-pipeline | P2 |
| [`SCR-spotlight-search`](SCR-spotlight-search.md) | macos | native / device-gated | P2 |
| [`SCR-thumbnails`](SCR-thumbnails.md) | macos | native / logic-only | P2 |
