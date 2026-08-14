# SCR-workspace-docs — Google Docs, Sheets and Slides

**Surface:** macos
**Pipeline:** native / logic-only
**Priority:** P1
**Source:** deep research — `claude-local.md` §2.4, `openai-gpt56.md` §1.8; mock `finder-workspace-doc.html`

## What

Represent `application/vnd.google-apps.*` items as web shortcuts that open in the browser, with an
explicit, separate Export Copy action.

## Why

These are not files. They carry **no `md5Checksum`, no `sha256Checksum` and no `headRevisionId`**,
so none of the version or conflict machinery applies to them. `files.export` is **hard-capped at
10 MB** and produces a conversion, not the original — presenting an export as the authoritative
document would create misleading edit semantics and silent data loss. Shortcuts match what Google's
own desktop client does and have zero conflict surface.

## Acceptance sketch

- A Google Doc appears in Finder and opens the browser at the correct document.
- Keep Offline is unavailable on these items and the reason is discoverable.
- Export Copy produces a file with the chosen extension beside the original, marked read-only.
- A document over 10 MB fails export with a specific message, not a generic error.
- Drive shortcuts (`vnd.google-apps.shortcut`) resolve to their target where the target is in-domain.

## Open questions

- Does the 10 MB export limit return a distinguishable error, or must we pre-check size?
- What fraction of a real Drive is Workspace-native? It bounds what "offline" can honestly promise.
