# SCR-thumbnails — previews without downloading

**Surface:** macos
**Pipeline:** native / logic-only
**Priority:** P2
**Source:** deep research — `claude-local.md` §3.4

## What

`NSFileProviderThumbnailing` backed by Drive's `thumbnailLink`, disk-cached and rate-limited
separately from content transfers.

## Why

Rendering thumbnails locally would force materialization of dataless files — browsing a folder
would silently download it. Drive already exposes a thumbnail URL, and the per-thumbnail completion
handler is designed for exactly this streaming-batch shape.

## Acceptance sketch

- Icon-view browsing of a cloud-only folder produces thumbnails and downloads no file contents.
- Thumbnails are cached by file id, version and requested size.
- Thumbnail fetches do not compete with a user-initiated download for bandwidth.

## Open questions

- Does QuickLook on a dataless item force materialization? Unknown in every source — measure it.
