# spec-SCR-0007 — Saving, creating, moving and deleting

**ID:** SCR-0007 · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P0
**Status:** Triaged — ready to plan
**Brief:** `docs/features-to-triage/consumed/SCR-local-change-upload.md`
**Related surfaces:** `design/mocks/html/menubar-transfers-expanded.html`, `design/mocks/html/state-drive-full.html`

## Summary

The local-change write path: `createItem`, `modifyItem` and `deleteItem` on the replicated
extension, mapped onto Drive `files.create` / `files.update` (resumable above 5 MB) and Drive's
trash, backed by a transfer queue in the shared SQLite store that survives an extension kill and
never produces a duplicate Drive file. Content transfer and metadata-only transfer are separate
paths: a rename or move issues no bytes.

## Context & evidence

- **File Provider is the only local-change channel.** `openai-gpt56.md` §1.6 (High Confidence):
  map creates, edits, renames, moves, xattr changes and deletes through the three callbacks and
  "do not attempt to detect edits by watching the File Provider root with your own FSEvents-based
  shadow sync loop" — a parallel watcher produces duplicate and contradictory change detection.
- **Atomic saves are already handled.** `claude-local.md` §6.2 quoting WWDC21: "the kernel detects
  safe saves and remaps your item identifiers to the new file IDs transparently." TextEdit/Office
  write-to-temp-then-rename surfaces as `modifyItem`, not delete+create. Rename heuristics fight
  the framework. `openai-gpt56.md` §1.6 disagrees at Medium Confidence, recommending a
  "replacement correlation" record for create–replace–delete; `claude-local` cites Apple verbatim
  and wins. **The brief settles this: no rename heuristics.**
- **`modifyItem` is handed a clone.** `claude-local.md` §2.1 quoting WWDC21: "If the contents of the
  file have changed, the system will hand you a clone of the changed file so you can upload a
  consistent version even in the event of further changes."
- **The redundant-fetch suppression.** `claude-local.md` §2.1: `createItem`'s completion handler
  boolean — returning `false` prevents a `fetchContents()` immediately after upload
  (developer.apple.com/forums/thread/743408).
- **Upload mechanics.** `claude-local.md` §5.4 and `openai-gpt56.md` §1.11: ≤5 MB no metadata →
  `uploadType=media`; ≤5 MB with metadata → `multipart`; >5 MB or flaky network → `resumable`;
  chunks "in multiples of 256 KB … except for the final chunk"; session URI "expires after one
  week" and after a week of inactivity; resume probe is an empty `PUT` with
  `Content-Range: */TOTAL`; `308` → read `Range` ("`bytes=0-42` indicates that the first 43 bytes
  … were received"), absent `Range` = zero bytes received, `404` = session expired, restart;
  retry/resume on 5xx, retry on 403 rate limit, **any 4xx during a resumable session means restart
  the whole upload**.
- **File-backed transfers only.** `claude-local.md` §5.4 and §6.3; `openai-gpt56.md` §1.6: stream
  through `URLSessionUploadTask`, never `Data`. There is no documented macOS extension memory
  limit and no basis for asserting its absence (`claude-local.md` §6.3 CONFLICTING_EVIDENCE), so
  design as though one exists.
- **Version identity.** `claude-local.md` §5.4: `headRevisionId` (or `md5Checksum`) →
  `contentVersion`; Drive's monotonic `version` → `metadataVersion`. Workspace-native files have
  neither `headRevisionId` nor a checksum (`SYNTHESIS.md`), so `version` + `modifiedTime` is all
  there is.
- **Economics.** `SYNTHESIS.md`: 325,000 quota units/min/user; `files.update` = 50 units;
  **750 GB/day upload cap**. `state-drive-full.html` establishes that a Drive-quota failure is a
  distinct class with a fix that is not on this Mac.
- **Multiple parents.** `claude-local.md` §5.4: Drive files historically carry multiple parents
  while File Provider is a strict tree with one `parentItemIdentifier`. Moves must be expressed as
  `addParents`/`removeParents` against the canonical parent.
- **Copy.** `DESIGN.md`: per-row transfer state is always mono; three of the four failure classes
  are not faults; never blame the user, name the fix.

## Requirements

1. The extension implements `createItem(basedOn:fields:contents:options:request:completionHandler:)`,
   `modifyItem(_:baseVersion:changedFields:contents:options:request:completionHandler:)` and
   `deleteItem(identifier:baseVersion:options:request:completionHandler:)` with the signatures in
   `openai-gpt56.md` §1.6, each returning a live `Progress`.
2. No FSEvents, DispatchSource or other filesystem watcher observes the domain root anywhere in the
   product. File Provider callbacks are the sole local-change input.
3. No rename, move or replace heuristic exists. A `modifyItem` carrying `.filename` and/or
   `.parentItemIdentifier` is treated as exactly that, with no attempt to correlate it with a
   nearby create or delete.
4. Dispatch is driven by `changedFields`. Content bytes are transferred only when `.contents` is
   present; `.filename`, `.parentItemIdentifier`, `.creationDate`, `.contentModificationDate`,
   `.extendedAttributes`, `.tagData` and `.fileSystemFlags` resolve to a metadata-only
   `files.update` with **zero** body bytes.
5. A move issues `files.update` with `addParents` set to the new canonical parent's Drive `fileId`
   and `removeParents` set to the old one, in the same request as any `name` change.
6. Upload type is chosen by size: content ≤ 5 MB with no metadata uses `uploadType=media`; ≤ 5 MB
   with metadata uses `multipart`; content > 5 MB uses `uploadType=resumable`.
7. Resumable chunk size is a multiple of 256 KB (256 × 1024 bytes) for every chunk except the last.
8. Before the first byte of a resumable transfer is sent, a queue row is committed to the shared
   SQLite store (SCR-0001) carrying: the item identifier, the operation, the source clone path, the
   total byte count, the session URI, the confirmed byte offset (initially 0), and — for
   `createItem` — a client-generated idempotency key. The confirmed offset is updated only from a
   server-reported `Range`, never from bytes optimistically written.
9. On extension relaunch, any queue row in a non-terminal state is resumed by probing its session
   with an empty `PUT` and `Content-Range: */TOTAL`. A `308` response resumes from the byte after
   the `Range` end; a `308` with no `Range` header resumes from byte 0; a `404` discards the session
   URI and restarts the upload.
10. A session URI older than 7 days, or unused for 7 days, is treated as expired and discarded
    without a probe.
11. Any 4xx other than 403-rate-limit received during a resumable session restarts the whole upload
    from byte 0 with a fresh session URI. 5xx responses resume from the confirmed offset with
    exponential backoff and jitter; 403 rate-limit and 429 retry with the same backoff.
12. A `createItem` whose idempotency key already appears on a completed queue row completes with the
    recorded Drive `fileId` and performs no upload, so a resumed or replayed create never produces
    two Drive files.
13. `createItem` completes with `false` for the "should fetch content" flag, suppressing the
    redundant `fetchContents` that would otherwise follow the upload.
14. All content transfers use `URLSessionUploadTask` with a file-backed body. No file body is read
    into memory in whole or in chunks larger than one 256 KB frame, and local reads are memory-mapped.
15. `modifyItem` uploads the clone URL the system supplies in `contents`, not the item's path in the
    domain, and does not re-stat or re-read the live file.
16. Every completion handler returns the item's final post-operation state, with `contentVersion`
    derived from Drive `headRevisionId` (falling back to `md5Checksum`) and `metadataVersion` from
    Drive's monotonic `version`, so the system can reconcile local state to the server's truth.
17. `deleteItem` sets `trashed=true` via `files.update` by default. A user setting selects permanent
    `files.delete`; the default is trash and the setting is per-account.
18. `deleteItem` completes successfully when Drive reports the item already trashed or already
    absent (404), so a replayed delete is not an error.
19. Drive API failures map to `NSFileProviderError` cases: `storageQuotaExceeded` →
    `insufficientQuota`; expired or revoked credentials → `notAuthenticated`; no route to host or
    connection failure → `serverUnreachable`; a name that Drive rejects as colliding →
    `filenameCollision`. Anything unmapped is returned as a transient error so the system retries.
20. Exceeding the 750 GB/day upload cap is a distinct queue-row failure reason, separate from
    `insufficientQuota`, and does not present as a Drive-full state.
21. A queue row carries one of: `waiting`, `active`, `paused`, `failed` (with a reason string) or
    `complete`, matching the per-row vocabulary in `menubar-transfers-expanded.html`. New local
    files appear as `waiting` the moment the row is committed, before any bytes move.
22. Cancelling the `Progress` returned by any of the three callbacks cancels the underlying
    `URLSessionTask`, marks the queue row terminal, and leaves no partially-created Drive file
    beyond an abandoned resumable session, which expires on its own.
23. Extended attributes and `tagData` arriving in `changedFields` are persisted in the shared SQLite
    store keyed by Drive `fileId`; Drive has no extended-attribute concept and none are synthesised
    into Drive file metadata.
24. `createItem` and `modifyItem` on a Google Workspace-native item (a web-shortcut stub) perform no
    content upload; a `.contents` change on such an item completes without transferring bytes.

## Acceptance criteria

- **AC1** Saving a file from TextEdit inside the domain produces exactly one `modifyItem` call, one
  Drive `files.update`, and one new Drive revision. No second Drive file appears in the parent
  folder. (Device-gated.)
- **AC2** A 2 GB upload interrupted by a network drop at ~40% resumes from the persisted confirmed
  offset after the network returns; total bytes sent to Drive is less than 1.5× the file size, and
  the resulting Drive file's `md5Checksum` matches the local file's.
- **AC3** Killing the extension process mid-upload and letting `fileproviderd` relaunch it resumes
  the same session URI; exactly one Drive file exists for that item afterwards.
- **AC4** A unit test that replays a `createItem` with an already-completed idempotency key asserts
  zero HTTP requests are issued and the recorded `fileId` is returned.
- **AC5** Renaming a 500 MB file in Finder issues one `files.update` with a `name` field and a body
  of zero bytes; a byte counter over the upload session asserts 0.
- **AC6** Moving that file between folders issues one `files.update` carrying `addParents` and
  `removeParents` and zero body bytes.
- **AC7** A test double returning `404` to a resume probe asserts the client discards the session
  URI and restarts from offset 0; a double returning `400` mid-session asserts the same restart; a
  double returning `503` asserts resume from the confirmed offset.
- **AC8** A test double returning `308` with `Range: bytes=0-42` asserts the next chunk starts at
  byte 43; with no `Range` header, asserts it starts at byte 0.
- **AC9** Every resumable chunk length except the final one is asserted to be a multiple of 262144.
- **AC10** `createItem`'s completion handler is asserted to pass `false` for the fetch flag, and no
  `fetchContents` is recorded for that identifier within the same test.
- **AC11** Deleting an item in Finder results in Drive reporting `trashed: true` for its `fileId`
  under the default setting, and a `files.delete` under the permanent setting.
- **AC12** A Drive `storageQuotaExceeded` response is asserted to surface as
  `NSFileProviderError.insufficientQuota`, and a 750 GB/day cap rejection is asserted to surface as
  a distinct reason string, not as `insufficientQuota`.
- **AC13** Peak resident memory of the extension process during a 2 GB upload stays under 50 MB,
  measured with `footprint` rather than Instruments' allocation view.
- **AC14** A new local file has a `waiting` queue row readable from the shared store before the
  first byte is sent.

## Out of scope

- Conflict detection, conflict-copy naming and case-collision disambiguation — **SCR-0017**.
- Download and materialization (`fetchContents`) — **SCR-0006**.
- Enumeration and the change anchor — **SCR-0005**.
- Pin-for-offline and eviction — **SCR-0015**, **SCR-0016**.
- Workspace-doc export and stub authoring — **SCR-0011**.
- Menu bar rendering of the transfer queue and error surfaces — **SCR-0008**, **SCR-0018**.
- The SQLite schema and cross-process write discipline itself — **SCR-0001**; this spec consumes it.

## Assumptions

1. The shared SQLite store from SCR-0001 exists and the extension may write transfer rows to it.
   If SCR-0001 lands on an XPC-only control plane, the queue lives in an extension-owned store and
   the host reads it over XPC; the requirements above are unchanged apart from the storage location.
2. "Per the configured policy" in the brief means a per-account setting defaulting to trash, since
   trash is recoverable and permanent delete is not. Surfaced in `settings-sync.html`'s panel.
3. The canonical parent for an item with multiple Drive parents is chosen deterministically by
   SCR-0005; this spec consumes that choice rather than making it.
4. OAuth token acquisition and refresh are provided by SCR-0002; a 401 here means "ask the token
   provider to refresh, then retry once" before mapping to `notAuthenticated`.
5. Idempotency keys are UUIDs generated by the extension and stored on the queue row; Drive has no
   documented request-idempotency parameter, so replay safety is entirely local.
6. Package files (`.app`, `.rtfd`) arrive already zipped by the system where the extension requests
   it, and are uploaded as single blobs.

## Open questions

1. **Trash or permanent delete?** Recommended: default to trash with a per-account setting, per
   Assumption 2. Confirm before the settings surface is built.
2. **How is the 750 GB/day cap surfaced?** It is neither a fault nor a Drive-full state; it clears
   on its own. Candidate: a fourth error class alongside auth / quota / rate-limit / disk, with
   copy naming the reset rather than a fix.
3. **Does a paused-by-`disconnect(reason:)` domain need queue rows moved to `paused`, or does the
   system's own pause presentation cover it?** Interacts with SCR-0008.
4. **Retention of `complete` queue rows.** The mock shows "Done — 12 today"; the retention window
   and pruning rule are unset.
5. **Delete on a shared drive without permission** — Drive returns 403 `insufficientFilePermissions`.
   Reject the delete and restore the item locally, or accept it and let enumeration re-add it?

## Risks

1. **Resume correctness is the whole feature.** A confirmed-offset bug uploads corrupt bytes with a
   200 response and no local signal. Mitigation: the offset advances only from a server `Range`, and
   AC2 asserts a checksum match end-to-end.
2. **Duplicate Drive files from a replayed create** are the most user-visible possible failure and
   the hardest to detect after the fact. Mitigation: the idempotency key is written before the first
   byte, not after the last (R8, R12, AC4).
3. **The "any 4xx restarts the whole upload" rule is brutal at multi-gigabyte sizes** — a single
   transient 4xx re-sends the entire file, burning against the 750 GB/day cap. Mitigation: classify
   403 rate-limit out of the 4xx restart rule, and instrument restart frequency before release.
4. **`openai-gpt56.md` §1.6's replacement-correlation advice contradicts `claude-local.md` §6.2.**
   Following it would reintroduce the rename heuristics both the brief and Apple's own guidance
   forbid. Recorded so a later reader does not "fix" R3 back to it.
5. **Unmeasured extension memory ceiling.** No documented macOS limit exists and no benchmark was
   found (`claude-local.md` §6.3 MISSING_DATA). AC13 sets our own budget rather than trusting one.
6. **Quota units are a shared budget.** At 50 units per `files.update`, a large batch of renames
   competes with enumeration's 100-unit `files.list` calls against the same 325,000/min ceiling;
   backoff here can starve sync elsewhere unless the rate limiter is domain-wide.
