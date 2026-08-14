# spec-SCR-0007 — Saving, creating, moving and deleting

**ID:** SCR-0007 · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P0
**Status:** Triaged — ready to plan
**Brief:** `docs/features-to-triage/consumed/SCR-local-change-upload.md`
**Related surfaces:** `design/mocks/html/menubar-transfers-expanded.html`, `design/mocks/html/state-drive-full.html`

**Review lane:** the adversarial spec review of 2026-08-15 ran **in-family** — a Claude model
reviewing a Claude-authored spec — because the out-of-family lane (codex `gpt-5.6-sol`) is
rate-limited until 2026-08-20. Logged downgrade. The failure mode an in-family review is worst at is
the shared prior: both models misreading the same citation the same way, or agreeing about what the
framework "obviously" does. The clauses most exposed to that are flagged in Risk 7. Re-run
out-of-family before this spec is used to justify a release claim.

## Summary

The local-change write path: `createItem`, `modifyItem` and `deleteItem` on the replicated
extension, mapped onto Drive `files.create` / `files.update` (resumable above 5 MB) and Drive's
trash, backed by a transfer queue in the shared SQLite store that survives an extension kill and
never produces a duplicate Drive file. Content transfer and metadata-only transfer are separate
paths: a rename or move issues no content bytes.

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
- **The three completion handlers do not have the same shape.** `openai-gpt56.md` §1.6:
  `createItem` and `modifyItem` complete with `(NSFileProviderItem?, NSFileProviderItemFields, Bool,
  Error?)` — final item, fields still pending, should-fetch flag, error. **`deleteItem` completes
  with `(Error?)` alone and returns no item.** Any requirement written over "every completion
  handler" has to exclude `deleteItem` from the item-returning clause.
- **Upload mechanics.** `claude-local.md` §5.4 and `openai-gpt56.md` §1.11: ≤5 MB no metadata →
  `uploadType=media`; ≤5 MB with metadata → `multipart`; **">5 MB or flaky network" → `resumable`,
  which the same source calls "a good default… costing one additional HTTP request per upload"** —
  so 5 MB is the floor above which resumable is *required*, not a ceiling forbidding it below;
  chunks "in multiples of 256 KB … except for the final chunk"; session URI "expires after one
  week" and after a week of inactivity; resume probe is an empty `PUT` with
  `Content-Range: */TOTAL`; `308` → read `Range` ("`bytes=0-42` indicates that the first 43 bytes
  … were received"), absent `Range` = zero bytes received, `404` = session expired, restart;
  retry/resume on 5xx, retry on 403 rate limit, **any 4xx during a resumable session means restart
  the whole upload**.
- **File-backed transfers only.** `claude-local.md` §5.4 and §6.3; `openai-gpt56.md` §1.6: stream
  through `URLSessionUploadTask`, never `Data`. There is no documented macOS extension memory
  limit and no basis for asserting its absence (`claude-local.md` §6.3 CONFLICTING_EVIDENCE), so
  design as though one exists. The same section fixes the instrument: enforcement is against
  resident pages, and one developer found "Instruments' Allocations/Leaks showed a steady 6 MB with
  no leak, yet rpages kept climbing" — profile with `footprint`.
- **Version identity.** `claude-local.md` §5.4: `headRevisionId` (or `md5Checksum`) →
  `contentVersion`; Drive's monotonic `version` → `metadataVersion`. Workspace-native files have
  neither `headRevisionId` nor a checksum (`SYNTHESIS.md`), so `version` + `modifiedTime` is all
  there is.
- **The system's pending set will not show this work.** `SYNTHESIS.md`: "The pending set is a
  stuck-work view, not a work-in-progress view. A new local file never appears in it, even during a
  multi-minute upload." This is the whole reason an own-queue exists rather than a read of the
  system's pending set, and it is what R8 and R21 are for.
- **Economics.** `SYNTHESIS.md` and `claude-local.md` §5.3: 325,000 quota units/min/user;
  `files.update` = 50 units; **750 GB/day upload cap** across My Drive and shared drives, copies
  included, and "exceeding blocks uploads for 24 hours"; **5 TB maximum file size**.
  `state-drive-full.html` establishes that a Drive-quota failure is a distinct class with a fix that
  is not on this Mac.
- **Nothing establishes how the 750 GB/day cap is signalled.** The corpus documents the cap and its
  24-hour block, and says nothing about the HTTP status or `reason` string Drive returns when it
  trips. Distinguishing it from `storageQuotaExceeded` is an unverified premise, not a settled fact
  — see Open question 2.
- **Multiple parents.** `claude-local.md` §5.4: Drive files historically carry multiple parents
  while File Provider is a strict tree with one `parentItemIdentifier`. Moves must be expressed as
  `addParents`/`removeParents` against the canonical parent.
- **Drive does not reject colliding names.** `SYNTHESIS.md` and `claude-local.md` §5.5: File
  Provider compares filenames case-insensitively, "Drive is case-*sensitive* and permits two files
  named `Report.pdf` and `report.pdf` in one folder", and it is the client that "must detect and
  disambiguate these yourself or the system will report `filenameCollision`". There is no Drive
  error to map onto `filenameCollision` — the collision is ours to detect, and SCR-0017 owns it.
- **Copy and typography.** `DESIGN.md` line 72: per-row transfer state is set in a **monospace
  typeface** — a typographic rule about a status vocabulary, not a claim about how many states a row
  may hold. `DESIGN.md` lines 91–94: three of the four failure classes are not faults; never blame
  the user, name the fix.
- **What the transfers mock actually contains.** `menubar-transfers-expanded.html` carries two row
  states — active (`st-active`, drawn as a percentage or an ETA) and done (`st-done`, "Complete") —
  plus a separate "Needs attention" notice block that is not a row state, and a "Done — 12 today"
  group header. It shows **no `waiting` row and no `paused` row.** Those two are this spec's
  addition, justified by the pending-set finding above; SCR-0008 owns whether and how they render.

## Requirements

1. The extension implements `createItem(basedOn:fields:contents:options:request:completionHandler:)`,
   `modifyItem(_:baseVersion:changedFields:contents:options:request:completionHandler:)` and
   `deleteItem(identifier:baseVersion:options:request:completionHandler:)` with the signatures in
   `openai-gpt56.md` §1.6, each returning a live `Progress`.
2. Within the code this spec owns — the File Provider extension target and the transfer engine — no
   FSEvents, `DispatchSource` or `kqueue` watcher observes the domain root, and File Provider
   callbacks are the sole local-change input. Scoped to this target rather than to "the product",
   which this spec does not own, and enforced by the gate in R26.
3. No rename, move or replace heuristic exists. A `modifyItem` carrying `.filename` and/or
   `.parentItemIdentifier` is treated as exactly that, with no attempt to correlate it with a
   nearby create or delete, and **no state is retained between callbacks for the purpose of such a
   correlation** — the observable that makes this assertable (AC16).
4. Dispatch is driven by `changedFields`. Content bytes are transferred only when `.contents` is
   present; `.filename`, `.parentItemIdentifier`, `.creationDate`, `.contentModificationDate`,
   `.extendedAttributes`, `.tagData` and `.fileSystemFlags` resolve to a metadata-only
   `files.update` — a `PATCH` carrying **no `uploadType` parameter and no content bytes**. The
   request is not bodiless: it has a small metadata JSON body. "Zero body bytes" would be false.
5. A move issues `files.update` with `addParents` set to the new canonical parent's Drive `fileId`
   and `removeParents` set to the old canonical parent's, in the same request as any `name` change.
6. Upload type is chosen by size and link quality: content ≤ 5 MB with no metadata uses
   `uploadType=media`; ≤ 5 MB with metadata uses `multipart`; content > 5 MB uses
   `uploadType=resumable`. A ≤ 5 MB transfer **may** use `resumable` when the connection has recently
   failed, per the cited "flaky network" guidance; the extra round trip is the documented cost.
7. Resumable chunk size is a multiple of 256 KB (256 × 1024 bytes) for every chunk except the last.
   Which multiple is an implementation choice tuned for throughput and quota — 256 KB per request is
   conforming but pathological at ≈4,000 requests per GB, and Open question 6 has to be answered
   before a value is fixed.
8. **Before the first byte of any content transfer is sent — `resumable`, `media` or `multipart`** —
   a queue row is committed to the shared SQLite store (SCR-0001) carrying: the item identifier, the
   operation, the source clone path, the total byte count, the session URI (null for `media` and
   `multipart`), the confirmed byte offset (initially 0), and — for `createItem` — a
   client-generated idempotency key. The confirmed offset is updated only from a server-reported
   `Range`, never from bytes optimistically written. A metadata-only `files.update` (R4) also gets a
   row, committed before the request is issued, so a rename that fails is visible.
9. On extension relaunch, any queue row in a non-terminal state is resumed. A row holding a session
   URI is probed with an empty `PUT` and `Content-Range: */TOTAL`: `308` resumes from the byte after
   the `Range` end; `308` with no `Range` header resumes from byte 0; `404` discards the session URI
   and restarts the upload. A row with **no** session URI (`media` / `multipart`) has no probe
   available and is re-driven through R12's idempotency resolution rather than blindly re-sent.
10. A session URI older than 7 days, or unused for 7 days, is treated as expired and discarded
    without a probe. The 7-day clock reads from an injectable time source, so this is assertable
    without a 7-day test (AC15).
11. Any 4xx other than 403-rate-limit and 429 received during a resumable session restarts the whole
    upload from byte 0 with a fresh session URI. 5xx responses resume from the confirmed offset with
    exponential backoff and jitter; 403 rate-limit and 429 retry with the same backoff.
    **Flagged deviation:** the cited error policy (`claude-local.md` §5.4) carves only 403-rate-limit
    out of the blanket 4xx-restart rule. 429 is carved out here by inference from the same source's
    backoff section ("backend checks may return `429: Rate limit exceeded`"), on the grounds that
    restarting a multi-gigabyte upload because the server asked us to slow down is self-evidently
    wrong. Verify against a live 429 before release; if Drive does invalidate the session on 429,
    this reverts to a restart and AC7's 429 clause inverts.
12. A `createItem` whose idempotency key already appears on a **completed** queue row completes with
    the recorded Drive `fileId` and performs no upload. A key appearing on a **non-terminal** row —
    the extension died between issuing the create and recording its result — is resolved before any
    retransfer by querying Drive for a file carrying that key in `appProperties`; if one is found,
    the create completes with it and no bytes move. The key is therefore written into
    `appProperties` on the create request itself, which is what makes a killed-mid-create `media`
    upload recoverable at all (R9). A resumed or replayed create never produces two Drive files **at
    any size** — the earlier resumable-only rule left every file under 5 MB unprotected.
13. `createItem` completes with `false` for the "should fetch content" flag, suppressing the
    redundant `fetchContents` that would otherwise follow the upload.
14. All content transfers use `URLSessionUploadTask` with a file-backed body — `uploadTask(with:
    fromFile:)`, or a file-slice equivalent for a resumable chunk — and no code path constructs a
    `Data` over the whole clone. Local reads are memory-mapped (`NSDataReadingMappedAlways`, per
    `claude-local.md` §6.3). The observable this is held to is the resident-memory budget in AC13;
    the previous phrasing ("no file body is read into memory … in chunks larger than one 256 KB
    frame") was both unassertable and, read literally, a mandate for 256 KB HTTP chunks.
15. `modifyItem` uploads the clone URL the system supplies in `contents`, not the item's path in the
    domain, and does not re-stat or re-read the live file.
16. `createItem` and `modifyItem` complete with the item's final post-operation state, with
    `contentVersion` derived from Drive `headRevisionId` (falling back to `md5Checksum`) and
    `metadataVersion` from Drive's monotonic `version`, so the system can reconcile local state to
    the server's truth; each also passes the set of fields still pending as the second parameter.
    **`deleteItem` completes with an error or `nil` only** — its signature carries no item — so a
    delete reports its outcome through the error alone.
17. `deleteItem` sets `trashed=true` via `files.update`. **The default is trash, and only the default
    is load-bearing here.** A per-account setting selecting permanent `files.delete` is proposed
    (Assumption 2) but is not settled — Open question 1 — and no existing mock carries the control.
    Build the trash path; build the `files.delete` path behind a setting only once Open question 1 is
    answered, or that work is speculative.
18. `deleteItem` completes successfully when Drive reports the item already trashed or already
    absent (404), so a replayed delete is not an error.
19. Drive API failures map to `NSFileProviderError` cases: `storageQuotaExceeded` →
    `insufficientQuota`; expired or revoked credentials → `notAuthenticated`, but only after the
    single refresh-and-retry in Assumption 4 has itself failed; no route to host or connection
    failure → `serverUnreachable`. Anything unmapped is returned as a transient error so the system
    retries. **`filenameCollision` is not on this list**: Drive accepts duplicate and case-variant
    names in a folder, so there is no Drive response to map onto it. Collision detection belongs to
    SCR-0017.
20. If and only if the 750 GB/day cap is distinguishable in Drive's response — unverified, Open
    question 2 — it is recorded as a distinct queue-row failure reason, separate from
    `insufficientQuota`, and does not present as a Drive-full state. Until a live cap rejection has
    been captured this is not a build requirement, and the second half of AC12 does not gate.
21. A queue row carries one of: `waiting`, `active`, `paused`, `failed` (with a reason string) or
    `complete`. `active` and `complete` correspond to the two row states present in
    `menubar-transfers-expanded.html`; `waiting`, `paused` and `failed` are this spec's additions —
    `waiting` because the system's pending set never shows a new local file mid-upload, `failed`
    because the mock's "Needs attention" notice needs a reason to render. How any of them are drawn
    is SCR-0008's. New local files reach `waiting` the moment the row is committed, before any bytes
    move.
22. Cancelling the `Progress` returned by any of the three callbacks cancels the underlying
    `URLSessionTask`, marks the queue row terminal, and leaves no partially-created Drive file
    beyond an abandoned resumable session, which expires on its own.
23. Extended attributes and `tagData` arriving in `changedFields` are persisted in the shared SQLite
    store keyed by Drive `fileId`. `claude-local.md` §6.2 offers Drive `appProperties` as the
    alternative "if cross-device fidelity matters"; the local store is chosen because Scrim is a
    single-device client at first release and `appProperties` would cost a Drive write on every tag
    change. Revisit if a second device ever shares an account. No xattr is synthesised into Drive's
    own file-metadata fields.
24. A `.contents` change on a Google Workspace-native item (a web-shortcut stub) is **rejected**, not
    silently dropped: `modifyItem` completes with an error — `NSFileProviderError.excludedFromSync`
    unless SCR-0011 settles a different disposition — rather than reporting success for bytes that
    were never sent. Completing successfully would tell Finder the user's edit was saved when it was
    discarded. `createItem` of such a stub uploads no content. **SCR-0011 owns stub semantics and
    export**; if it lands a different disposition, that one wins and this requirement follows it.
25. Drive rejects files above **5 TB**. A content transfer whose total byte count exceeds that limit
    fails its queue row before the first byte, with a reason naming the limit, rather than uploading
    for hours and failing at the end.
26. A repo gate asserts R2: a grep over the extension target for `FSEventStream`, `DispatchSource`
    and `kqueue` returns nothing, wired into the macOS build script alongside `pnpm gate`.

## Acceptance criteria

Criteria marked **(D)** are device-gated — a real Mac, a registered domain and a live Drive account.
The rest run in the unit harness against test doubles. (The previous draft marked only AC1, which
misrepresented how much of this spec can be verified in CI.)

- **AC1 (D)** Saving a file from TextEdit inside the domain produces exactly one `modifyItem` call,
  one Drive `files.update`, and one new Drive revision. No second Drive file appears in the parent
  folder.
- **AC2 (D)** A 2 GB upload interrupted by a network drop at ~40% resumes from the persisted
  confirmed offset. Asserted three ways, because a byte total alone cannot tell resume from restart
  — a full restart after a 40% failure totals 1.4× the file, which the previous 1.5× threshold
  admitted as a pass:
  (a) the queue row's confirmed offset immediately after the drop is > 0, and the first chunk sent
  after reconnect starts at exactly that offset — read from the row and from the `Content-Range`
  header captured by an instrumented `URLProtocol` installed on the extension's `URLSession`;
  (b) total bytes sent across the whole transfer is **< 1.05×** the file size;
  (c) the resulting Drive file's `md5Checksum` matches the local file's.
- **AC3 (D)** Killing the extension process mid-`createItem` of a 2 GB file and letting
  `fileproviderd` relaunch it resumes the same session URI — asserted by comparing the URI on the
  queue row before the kill with the URI on the first request after relaunch — and exactly one Drive
  file exists for that item afterwards.
- **AC4** A unit test that replays a `createItem` with an already-completed idempotency key asserts
  zero HTTP requests are issued and the recorded `fileId` is returned. A second case replays a
  `createItem` whose key sits on a *non-terminal* row and asserts one `files.list` lookup by
  `appProperties`, zero content bytes, and the existing `fileId` returned (R12).
- **AC5 (D)** Renaming a 500 MB file in Finder issues exactly one `files.update` whose captured
  request carries a `name` field, no `uploadType` query parameter, and a body under 1 KB — asserted
  from the captured request, not from "a byte counter over the upload session", which a metadata
  `PATCH` never opens.
- **AC6 (D)** Moving that file between folders issues one `files.update` carrying `addParents` and
  `removeParents`, no `uploadType` parameter, and a body under 1 KB.
- **AC7** A test double returning `404` to a resume probe asserts the client discards the session
  URI and restarts from offset 0; a double returning `400` mid-session asserts the same restart; a
  double returning `503` asserts resume from the confirmed offset; a double returning `429` asserts
  resume from the confirmed offset after a backoff, **not** a restart (R11's flagged deviation —
  invert this case if live verification contradicts it).
- **AC8** A test double returning `308` with `Range: bytes=0-42` asserts the next chunk starts at
  byte 43; with no `Range` header, asserts it starts at byte 0.
- **AC9** Every resumable chunk length except the final one is asserted to be a multiple of 262144.
- **AC10** `createItem`'s completion handler is asserted to pass `false` for the fetch flag, and no
  `fetchContents` is recorded for that identifier within the same test.
- **AC11 (D)** Deleting an item in Finder results in Drive reporting `trashed: true` for its
  `fileId`. The permanent-delete half of this criterion is deferred with R17 until Open question 1
  is answered; asserting a `files.delete` path that has not been agreed would gate on speculation.
- **AC12** A Drive `storageQuotaExceeded` response is asserted to surface as
  `NSFileProviderError.insufficientQuota`. **Conditional second half:** once a real 750 GB cap
  rejection has been captured (Open question 2), a double replaying it is asserted to surface as a
  distinct reason string rather than `insufficientQuota`. Until such a response exists, this half is
  unassertable and does not gate.
- **AC13 (D)** Peak resident memory of the extension process during a 2 GB upload stays under 50 MB,
  measured with `footprint` rather than Instruments' allocation view. **This is our own budget, not
  a documented platform limit** (Risk 5): 50 MB is headroom chosen against the developer-reported,
  iOS-scoped 20 MB figure, and it gates our engineering rather than asserting conformance.
- **AC14** A new local file of **1 MB** — below the resumable threshold, the size class the earlier
  R8 wording left uncovered — has a `waiting` queue row readable from the shared store before the
  first byte is sent. Repeated at 2 GB.
- **AC15** With the injectable time source advanced past 7 days, a queue row's session URI is
  asserted to be discarded and a fresh session opened, with zero probe requests issued (R10).
- **AC16** A `createItem`, a `modifyItem` carrying `.filename`, and a `deleteItem` for neighbouring
  identifiers in the same parent within one second are asserted to produce three independent
  operations and no correlation record — the guard on R3, the brief's headline rule, which the
  previous draft left with no acceptance criterion at all. Asserted by the R26 grep gate plus a unit
  test that no state survives between the three calls.
- **AC17** A `.contents` change on a Workspace-native stub is asserted to complete with an error,
  not with success and zero bytes (R24).
- **AC18** A transfer whose total byte count exceeds 5 TB is asserted to fail its queue row with the
  size-limit reason before any request is issued (R25).

## Out of scope

- Conflict detection, conflict-copy naming and case-collision disambiguation — **SCR-0017**,
  including detecting the case-variant collisions Drive permits and File Provider does not.
- Download and materialization (`fetchContents`) — **SCR-0006**.
- Enumeration and the change anchor — **SCR-0005**.
- Pin-for-offline and eviction — **SCR-0015**, **SCR-0016**.
- Workspace-doc export and stub authoring, including the disposition R24 defers to — **SCR-0011**.
- Menu bar rendering of the transfer queue and error surfaces, including how `waiting` / `paused` /
  `failed` are drawn and which failure classes exist — **SCR-0008**, **SCR-0018**.
- The SQLite schema and cross-process write discipline itself — **SCR-0001**; this spec consumes it.

## Assumptions

1. The shared SQLite store from SCR-0001 exists and the extension may write transfer rows to it.
   **This is weaker than it reads:** SCR-0001's own spec opens with a spike that settles empirically
   whether a shared WAL database across the App Group is viable at all, because the research panel
   disagreed and `claude-local` returned INSUFFICIENT_EVIDENCE. If that spike fails and SCR-0001
   lands on an XPC-only control plane, R8's "commit a row before the first byte" moves onto a
   cross-process round trip whose failure mode is *the host process is not running* — the normal case
   when `fileproviderd` launches the extension. That changes R8's hot path and its error handling,
   not merely a storage location. Re-open R8 and R9 if the spike fails.
2. "Per the configured policy" in the brief is read as a per-account setting defaulting to trash,
   since trash is recoverable and permanent delete is not. **No mock carries this control** —
   `settings-sync.html`, `settings-general.html` and `settings-advanced.html` were checked on
   2026-08-15 and contain no trash/delete panel. (An earlier draft cited `settings-sync.html` for it;
   that citation was false.) The surface has to be designed before the setting can be built, which is
   why R17 ships only the default.
3. The canonical parent for an item with multiple Drive parents is chosen deterministically by
   SCR-0005; this spec consumes that choice rather than making it.
4. OAuth token acquisition and refresh are provided by SCR-0002 — brief only, no spec written yet, so
   this is a dependency on unspecified work. A 401 here means "ask the token provider to refresh,
   then retry once" before mapping to `notAuthenticated`; R19 is written to match rather than
   contradicting it.
5. Idempotency keys are UUIDs generated by the extension, stored on the queue row **and written to
   the Drive file's `appProperties` on the create request**. Drive documents no request-idempotency
   parameter, so replay safety is a local row plus a server-side lookup key. Without the
   `appProperties` half, a create killed after the request left the machine but before its response
   was recorded is unrecoverable and duplicates — which is exactly Risk 2.
6. Package files (`.app`, `.rtfd`) arrive already zipped by the system where the extension requests
   it, and are uploaded as single blobs. Grounded in `claude-local.md` §6.2 quoting WWDC21: "The
   system will also zip package files for you if you request and present you with consistent
   package-level changes."

## Open questions

1. **Trash or permanent delete, and where does the control live?** Recommended: default to trash with
   a per-account setting, per Assumption 2. Two things are unsettled — whether the setting exists at
   all, and which settings surface carries it, since no current mock does. R17 ships the default only
   until this is answered.
2. **Is the 750 GB/day cap even distinguishable in the response?** The corpus documents the cap and
   its 24-hour block and nothing about the error Drive returns when it trips. Until a real rejection
   is captured, R20 and half of AC12 are conditional. How it is *surfaced* is SCR-0018's
   failure-class taxonomy to settle, not this spec's; the "auth / quota / rate-limit / disk" grouping
   floated in an earlier draft is uncited and does not match `DESIGN.md`'s own framing (rate
   limiting, automatic eviction and offline as the three non-faults).
3. **Does a paused-by-`disconnect(reason:)` domain need queue rows moved to `paused`, or does the
   system's own pause presentation cover it?** Interacts with SCR-0008.
4. **Retention of `complete` queue rows.** The mock shows "Done — 12 today"; the retention window
   and pruning rule are unset.
5. **Delete on a shared drive without permission** — Drive returns 403 `insufficientFilePermissions`.
   Reject the delete and restore the item locally, or accept it and let enumeration re-add it?
6. **Do resumable chunk `PUT`s each cost quota units?** R7's chunk size trades throughput against
   request count, and the corpus prices `files.update` at 50 units without saying whether a resumable
   session's chunk PUTs are individually priced. At 256 KB chunks a 2 GB upload is ~8,000 requests;
   at 50 units each that is 400,000 units against a 325,000/min ceiling. Measure before fixing a
   chunk size.

## Risks

1. **Resume correctness is the whole feature.** A confirmed-offset bug uploads corrupt bytes with a
   200 response and no local signal. Mitigation: the offset advances only from a server `Range`, and
   AC2 asserts offset provenance, a ≤1.05× byte total and an end-to-end checksum match. A byte total
   alone cannot distinguish resume from restart, which is why the original 1.5× threshold was not a
   test of anything.
2. **Duplicate Drive files from a replayed create** are the most user-visible possible failure and
   the hardest to detect afterwards. The original mitigation covered resumable transfers only: a
   `media`-uploaded file under 5 MB, killed between request and response, had no protection at all.
   Mitigation now: the row and the key are written before the first byte **at every size** (R8), and
   the key is server-side queryable via `appProperties` so a create with no session URI is still
   recoverable (R12, Assumption 5, AC4, AC14).
3. **The "any 4xx restarts the whole upload" rule is brutal at multi-gigabyte sizes** — a single
   transient 4xx re-sends the entire file, burning against the 750 GB/day cap. Mitigation: classify
   403 rate-limit and 429 out of the 4xx restart rule (R11, flagged as a deviation from the cited
   policy and requiring live verification), and instrument restart frequency before release.
4. **`openai-gpt56.md` §1.6's replacement-correlation advice contradicts `claude-local.md` §6.2.**
   Following it would reintroduce the rename heuristics both the brief and Apple's own guidance
   forbid. Recorded so a later reader does not "fix" R3 back to it; AC16 is the guard.
5. **Unmeasured extension memory ceiling.** No documented macOS limit exists and no benchmark was
   found (`claude-local.md` §6.3 MISSING_DATA). AC13 sets our own budget rather than trusting one,
   and now says so rather than presenting 50 MB as a platform fact.
6. **Quota units are a shared budget.** At 50 units per `files.update`, a large batch of renames
   competes with enumeration's 100-unit `files.list` calls against the same 325,000/min ceiling;
   backoff here can starve sync elsewhere unless the rate limiter is domain-wide. Open question 6
   asks whether chunk PUTs compound this.
7. **This spec was reviewed in-family.** The out-of-family reviewer was rate-limited (see header), so
   shared-prior errors — both models misreading the same citation the same way — are uncovered. The
   highest-exposure clauses are the ones resting on inference rather than a verbatim quote: R11's 429
   carve-out, R12's `appProperties` idempotency scheme (no source in the corpus describes using
   `appProperties` this way), R20's premise that the 750 GB cap is distinguishable at all, and AC13's
   50 MB figure. Each is a candidate for reversal by the 2026-08-20 out-of-family pass.
