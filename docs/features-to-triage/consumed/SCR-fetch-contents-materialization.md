# SCR-fetch-contents-materialization — opening a cloud-only file

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P0
**Source:** deep research — `claude-local.md` §2.1, §3.1

## What

Implement `fetchContents` to stream a Drive blob to a staging file and return it, with a live
`Progress` wired to the download task so Finder's pie fills accurately.

## Why

This is the moment the product exists: the kernel pauses a read on a dataless file, calls us, and
unpauses when we complete. **The Finder progress pie is free** — it appears because the completion
handler has not been called yet — but it only *moves* if we return a real `Progress`. Three
contract terms are easy to violate and hard to debug: the returned URL must be on the same volume
as `temporaryDirectoryURL()` (using `NSTemporaryDirectory()` works on one Mac and fails on
external-volume domains); the returned `contentVersion` must match the requested version; and
`noSuchItem` makes the system delete the local copy while other errors are retried as transient.

## Acceptance sketch

- Opening a cloud-only file in any app blocks, downloads, and returns the correct bytes.
- Finder shows a filling pie rather than an indeterminate spinner.
- A 5 GB file materializes without process memory scaling with file size.
- The staging URL is always on the volume `temporaryDirectoryURL()` reports.
- Cancelling the download in Finder cancels the underlying HTTP request.
- A deleted-on-Drive file returns `noSuchItem`; a network drop returns a transient error and retries.

## Open questions

- Do we implement `NSFileProviderPartialContentFetching`, and for which types?
- Verify the downloaded bytes against `md5Checksum` before completing, or trust the transport?
