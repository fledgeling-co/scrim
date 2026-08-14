# SCR-eviction-free-up-space — reclaiming disk, honestly

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P1
**Source:** deep research — `claude-local.md` §2.3; mock `state-partial-eviction.html`

## What

`evictItem` driven from the Finder action and the menu bar, with partial-failure reporting and the
automatic-eviction explanation.

## Why

Eviction on a directory **is natively recursive** — the counterpart to download, which is not. But
it fails partially by design: it stops at the first non-evictable child and may already have
evicted others, so the result is a count and a list of blockers, never a boolean. The failure
taxonomy is specific (`unsyncedEdits`, `nonEvictable`, `nonEvictableChildren`, `EBUSY`, `EMLINK`)
and each maps to different user-facing wording. The system also evicts automatically under disk
pressure without involving us, and will only evict what we report as uploaded — so reporting
`isUploaded` honestly is what keeps purgeable-space accounting correct.

## Acceptance sketch

- Free Up Space on a folder converts eligible descendants to cloud-only in one call.
- A descendant with unsynced edits is skipped and named in the result, and the result reports partial success.
- An open file blocks eviction and is reported as such rather than failing silently.
- Pinned folders are never evicted automatically under disk pressure.
- Local files are never removed by deleting from the storage path directly.

## Open questions

- Do we proactively evict against the user's cache ceiling, or leave it entirely to macOS?
