# SCR-finder-badges-decorations — the states macOS does not draw

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P1
**Source:** deep research — `claude-local.md` §3.2; mock `design/mocks/html/finder-item-states.html`

## What

`NSFileProviderItemDecorating` plus the `NSFileProviderDecorations` Info.plist declarations and
custom badge UTIs, for kept-offline, shared and error.

## Why

Cloud-only and downloading are already drawn by the system from `isDownloaded`/`isDownloading`, so
spending custom badges on them is waste. The hard constraint is that macOS displays **only the
first decoration in each category** (`Badge`, `Sharing`, `FolderBadge`), so a file that is both
kept-offline and failing must resolve to one winner — error outranks everything. Badge artwork is
supplied as a UTI conforming to `com.apple.icon-decoration.badge`, not as an image path.

## Acceptance sketch

- A pinned folder shows the kept-offline badge; a failing one shows the error badge instead, never both.
- Badges update when the underlying state changes without requiring a Finder relaunch.
- The declared UTIs conform to `com.apple.icon-decoration.badge` and render at every Finder icon size.
- Removing a pin removes the badge.

## Open questions

- Do we badge "shared with others", given it costs a Drive permissions read per item?
