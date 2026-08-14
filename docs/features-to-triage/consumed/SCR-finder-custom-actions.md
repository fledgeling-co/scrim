# SCR-finder-custom-actions — the right-click menu

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P1
**Source:** deep research — `claude-local.md` §3.3; mocks `finder-context-menu.html`, `finder-preflight-alert.html`

## What

Keep Offline, Free Up Space, Copy Drive Link, Open in Google Drive, Export Copy, Retry and Resolve
Conflict — declared in `Info.plist` with activation predicates, plus the pre-flight alert before a
large pin.

## Why

Two rules cost people days. **An action without a predicate never appears at all** — use
`TRUEPREDICATE` to always show one — and predicates can test `userInfo` keys, which is how
"Keep Offline" and "Free Up Space" become mutually exclusive off our own pin state. Actions needing
their own UI (Share, conflict resolution) must live in a separate FileProviderUI extension. The
framework also supports a pre-flight alert configured in `Info.plist`, which is the correct place
to warn "this will download 40 GB".

## Acceptance sketch

- Every declared action appears on the item types it should, and on no others.
- Keep Offline is disabled on a Google Doc and on an already-pinned folder.
- Pinning a folder over a size threshold shows the pre-flight alert with a real byte count.
- Copy Drive Link puts a working URL on the clipboard without materializing the file.
- UI-bearing actions open the FileProviderUI extension rather than blocking the extension process.

## Open questions

- What size threshold triggers the pre-flight alert — fixed, or a fraction of free disk?
