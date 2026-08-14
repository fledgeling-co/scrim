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
7. Resumable chunk size is **8 MiB (32 × 256 KB)** for every chunk except the last, which is the
   remainder. The multiple must be a multiple of 256 KB (256 × 1024 bytes) — that part is Drive's
   rule; the value is ours, and it is fixed here rather than deferred because the question that
   blocked it is closed. That question was quota: an earlier reading had each chunk `PUT` costing 50
   units, which would have made large uploads look quota-prohibitive. The Decisions section settles
   it — a chunk `PUT` goes to the session URI and is not priced as a `files.update`, so only the
   initiate request costs units. With quota out of the way the choice is throughput against
   retry-on-failure granularity: 256 KB is conforming but pathological at ≈4,000 requests per GB,
   while 8 MiB is ≈128 and re-sends at most 8 MiB after a dropped connection. It is one constant, and
   changing it changes no logic.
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
11a. **Every Drive request this spec issues sends `supportsAllDrives=true`** — `files.create`,
    `files.update`, `files.delete` and `files.list` alike, enforced on the Drive client rather than
    remembered per call site. SCR-0005 clause 14 and SCR-0006 clause 4 already require it on their
    paths, and SCR-0004 A1 puts Shared Drives under the account root, so every Shared Drive item is
    reachable from Finder and reachable by these callbacks. Without the parameter a rename, move,
    content save, trash or empty-trash on a Shared Drive item returns **404 `notFound`** — and
    clause 18 reads a 404 as "already gone" and completes the delete as success. The file is still
    on Drive, Finder believes it is deleted, and the next enumeration puts it back. AC5, AC6 and
    AC11 assert the query parameter on the captured request, because nothing else would catch its
    omission until a user with a Shared Drive hit it.

12. A `createItem` **mints a Drive id up front rather than reconciling afterwards.** Before the first
    byte, call `files.generateIds` (5 quota units) and send the result as the `id` field on
    `files.create`. A replayed create re-sends the same id and Drive answers **409 Conflict**, which
    completes with that id and moves no bytes — there is never a second file to find. This is the
    mechanism Drive documents for exactly this race, and it is cheaper than the alternative:
    `files.list` costs 100 units and is how you *find* a file whose id you already lost, not how you
    avoid losing it. The generated id is the `idempotency_key` column of clause 21a.

    A `createItem` whose key already appears on a **completed** queue row completes with the recorded
    Drive `fileId` and performs no upload. The `appProperties` + `files.list` lookup an earlier draft
    specified is retained **only** as a fallback for files created by a build that predates the
    pre-generated id. A resumed or replayed create never produces two Drive files **at any size** —
    the earlier resumable-only rule left every file under 5 MB unprotected.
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
    `contentVersion` **exactly as SCR-0005 clause 5 derives it** — `md5Checksum` where Drive
    supplies one, else `headRevisionId`; Workspace-native items use SCR-0011 clause 10 — and
    `metadataVersion` from Drive's monotonic `version`, so the system can reconcile local state to
    the server's truth; each also passes the set of fields still pending as the second parameter.
    This spec does **not** restate or invert that rule. An earlier draft had the two fields the other
    way round (the research note's order), which SCR-0017 records as its blocker B1: for any binary
    file carrying both fields the two orders emit different `NSData`, so a `baseVersion` minted by
    the enumerator and a `contentVersion` minted by this upload path are not comparable, and
    SCR-0017 clause 1 would report a conflict on files that never diverged. SCR-0005's order is the
    one that survives a metadata-only rename, and one formula has to win.
    **`deleteItem` completes with an error or `nil` only** — its signature carries no item — so a
    delete reports its outcome through the error alone.
17. **Trash is a `modifyItem`, not a `deleteItem`.** A `modifyItem` whose `.parentItemIdentifier`
    becomes `.trashContainer` is Drive trash: `files.update` with `trashed=true` and
    `supportsAllDrives=true`. A `modifyItem` leaving `.trashContainer` is untrash: `trashed=false`
    plus `addParents` of the destination. Neither path passes `.trashContainer` to
    `addParents`/`removeParents` — that identifier is not a Drive folder and has no `fileId`.

    This corrects an earlier draft that mapped Finder's Move to Trash onto `deleteItem`. It could not
    work: SCR-0004 A5 leaves `supportsSyncingTrash` at its documented default of `YES`, so the system
    reparents trashed items rather than deleting them (SCR-0005 clause 16 and AC12 already specify
    exactly that). Under the old wording Finder delete never reached `deleteItem` at all, and the
    reparent was instead handled as an ordinary move that tried to `addParents` a container with no
    Drive id — while AC11, written against `deleteItem`, stayed green throughout.
18. `deleteItem` **permanently removes** the item from Drive with `files.delete`
    (`supportsAllDrives=true`). The header is explicit about when the system calls it: *"This is
    called when the user deletes an item that was already in the Trash."* So this is Empty Trash, not
    Move to Trash. Already-absent (404 / `notFound`) completes success, per the header's
    already-deleted-remotely guidance. **Already-trashed is the normal input, not a
    success-without-work case** — the item is still on Drive until this call, and treating it as a
    no-op (the earlier wording) made permanent deletion unreachable: the file stayed in Drive trash
    and SCR-0005's trash enumerator kept showing it. Without `NSFileProviderDeleteItemRecursive` in
    the options, a non-empty directory is rejected with `NSFileProviderError.directoryNotEmpty`
    rather than passed to `files.delete`, which would take every descendant with it.
19. Drive API failures map to `NSFileProviderError` cases: `storageQuotaExceeded` →
    `insufficientQuota`; expired or revoked credentials → `notAuthenticated`, but only after the
    single refresh-and-retry in Assumption 4 has itself failed; no route to host or connection
    failure → `serverUnreachable`; Drive 403 `insufficientFilePermissions` on a delete →
    `fileProviderErrorForRejectedDeletion(of:)` carrying the current item; a non-recursive delete of
    a non-empty directory → `directoryNotEmpty` (clause 18).

    **Every error returned from these callbacks must be in `NSCocoaErrorDomain` or
    `NSFileProviderErrorDomain`** — the header closes the list, and anything else is reconstructed by
    the system as `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid`. A raw `NSURLError` from
    `URLSession` is in neither domain, so an earlier draft's "anything unmapped is returned as a
    transient error so the system retries" describes behaviour the header does not promise: the
    result is unspecified, not a retry. Unmapped failures are therefore wrapped as
    `NSXPCConnectionReplyInvalid` with the original under `NSUnderlyingErrorKey`, which is the rule
    SCR-0006 clause 9 already adopted for the fetch path.

    **`filenameCollision` is not on this list**: Drive accepts duplicate and case-variant names in a
    folder, so there is no Drive response to map onto it. Collision detection belongs to SCR-0017.
20. If and only if the 750 GB/day cap is distinguishable in Drive's response — unverified, Open
    question 2 — it is recorded as a distinct queue-row failure reason, separate from
    `insufficientQuota`, and does not present as a Drive-full state. Until a live cap rejection has
    been captured this is not a build requirement, and the second half of AC12 does not gate.
21. A queue row carries one of SCR-0001's shipped `TransferState` cases: **`pending`**, `inFlight`,
    `failed` (with a reason string), `completed` or **`cancelled`**. That enum is merged
    (`SyncStore/Models.swift`) and this spec names it rather than renaming it — an earlier draft here
    said `queued`/`active`/`complete`, which is the *presentation* vocabulary, not the state's.
    SCR-0008's `TransferRowMapping` already states the translation in one place ("SCR-0001 names the
    queued state `pending`; the spec and the mocks call it `queued`"), which is why SCR-0008 AC4 can
    assert that the queued state renders as `Waiting` without either side owning the other's word.
    Two properties of the set are load-bearing and survive the renaming: there is **no `paused`
    state**, because SCR-0008 clause 9 puts pause on `disconnect`/`reconnect` and says plainly "no
    local paused flag gates transfers"; and `cancelled` exists because clause 22 marks a cancelled
    row terminal and no other case means that — it is not `completed` (nothing completed) and not
    `failed` (nothing failed).
    SCR-0001 R9's reclaim of a dead lease must return a row to `queued`; aligning that word is
    SCR-0001's own change. How any state is drawn is SCR-0008's.
    New local files reach `queued` the moment the row is committed, before any bytes move.

21a. **The `transfers` table needs columns SCR-0001 did not specify, and this spec owns the delta.**
    SCR-0001 R8 gives direction, `fileId`, requested content version, byte progress, session URI and
    expiry, attempt count, next-attempt time, state and claim lease. Add:

    - `item_identifier` — the File Provider item identifier. **Required, and it is the replay key**:
      a `createItem` has no Drive `fileId` until the create returns, so SCR-0001's unique index on
      `(fileId, direction, requested_version)` cannot prevent a duplicate in-flight create. The
      template identifier is stable across a crash replay, which is what makes it usable here.
    - `operation` — `create` / `modifyContent` / `modifyMetadata` / `trash` / `untrash` / `delete`.
    - `clone_path` — nullable, a file **we** own. The system unlinks the URL passed in `contents`
      after completion, so a transfer that outlives the callback must have cloned into our container
      first; without this column clause 9 cannot resume after a kill.
    - `total_bytes` and `confirmed_offset` — kept distinct from SCR-0001's "byte progress", because
      the offset may advance **only** from a server `Range` response and never from bytes we believe
      we wrote.
    - `idempotency_key` — nullable; the pre-generated Drive id (see clause 12).

22. Cancelling the `Progress` returned by any of the three callbacks cancels the underlying
    `URLSessionTask`, writes the queue row **`cancelled`**, and **calls the completion handler
    exactly once with the header's cancellation tuple** (`NSUserCancelledError`; for create and
    modify, `(nil, [], NO, error)`). Calling the handler is not optional bookkeeping: the header
    states that a missing completion — "including crashes of the extension process" — causes the
    system to **retry the creation or modification**, so an earlier draft that only cancelled the
    task and marked the row would have produced a second upload of the same file. SCR-0017 clause 4
    cancels through this path, so without the handler its upload-race cancel never releases
    `modifyItem` either.

    A `createItem` that has already returned a Drive `fileId` is left as that file — a successful
    create is not undone with `files.delete` because the user cancelled the progress after Drive
    committed. A resumable session with no `fileId` is abandoned and expires on its own.

22a. **On extension relaunch a non-terminal row is not started on its own.** The system replays the
    callback with the same `itemIdentifier`, and that replay claims the existing row and continues
    it. A relaunch scanner that began uploading every non-terminal row would race the system's own
    retry and produce two drivers for one file.
23. Extended attributes and `tagData` arriving in `changedFields` are persisted in the shared SQLite
    store keyed by Drive `fileId`. `claude-local.md` §6.2 offers Drive `appProperties` as the
    alternative "if cross-device fidelity matters"; the local store is chosen because Scrim is a
    single-device client at first release and `appProperties` would cost a Drive write on every tag
    change. Revisit if a second device ever shares an account. No xattr is synthesised into Drive's
    own file-metadata fields.
24. A `.contents` change on a Google Workspace-native item (a web-shortcut stub) is **rejected by
    restoring the stub, not by returning an error.** `modifyItem` completes **successfully** with the
    current stub item, `stillPendingFields` empty and **`shouldFetchContent == YES`**, issues no Drive
    request and creates no conflict copy; the `fetchContents` that follows restores the stub over the
    user's edit. SCR-0011 clause 12 owns this disposition and this spec follows it.

    **Two error codes were proposed here and both are wrong**, which is worth recording because the
    second was written into this clause on 2026-08-15 and corrected the same day when a second
    out-of-family review disagreed with the first and the header settled it:

    - `excludedFromSync` **destroys the document** — the header has the system download the item and
      every descendant and then issue `deleteItem` for it.
    - `notAuthenticated` is `-1000`, "The user credentials cannot be verified". Reporting it on
      `modifyItem` makes the system "present an appropriate error message and **back off until the
      next time it is signalled**" — so one TextEdit save on a Google Doc would tell a signed-in user
      they are signed out and stall every other modification in the domain. FileProviderUI treats the
      same code as the cue to show the sign-in sheet.

    The header's own mechanism for "the bytes on disk are not what I have" is
    `shouldFetchContent`, and there is no "write not allowed" terminal error in the `modifyItem`
    taxonomy at all — `NSFileWriteNoPermissionError` is retried forever and `cannotSynchronize`
    marks the item permanently broken until the next disk change. The real prevention is upstream:
    the stub's `capabilities` omit `AllowsWriting` (and therefore `AllowsAddingSubItems`) and its
    `fileSystemFlags` omit `.userWritable`, so this path is the Terminal edge case rather than the
    common one.

    **Do not use `excludedFromSync` here; it destroys the document.** Verbatim from
    `NSFileProviderError.h` (read 2026-08-15, shipping SDK): *"When a provider returns this error, it
    causes the item to be excluded from sync. The system will ensure that the item (and any
    descendents, in case of a directory), are downloaded, and then issue a `deleteItem` call to the
    provider for the item."* That code means "keep it on disk, drop it from the cloud", and the drop
    is a real `deleteItem` — which clause 18 now maps to `files.delete`. An earlier draft named it as
    the default, so a user who merely edited a Google Doc would have had the Doc permanently removed
    from Drive, and on a directory the whole subtree downloaded and then deleted. AC17 asserted only
    "an error, not success and zero bytes", so an implementation returning `excludedFromSync` passed
    the criterion and deleted the file anyway. `notAuthenticated` presents an error and backs off
    until `signalErrorResolved`, issuing no `deleteItem`. Completing successfully would tell Finder the user's edit was saved when it was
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
  `createItem` whose key sits on a *non-terminal* row and asserts the **same pre-generated id is
  re-sent on `files.create`**, that Drive's `409 Conflict` completes with that id, that zero content
  bytes move, and that **no `files.list` is issued at all** (R12, clause 12). The `appProperties` +
  `files.list` lookup this criterion used to assert was demoted by clause 12 to a legacy fallback;
  asserting it here would have enforced the mechanism the clause replaced, and the negative half —
  no `files.list` — is what distinguishes the two.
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
- **AC11 (D)** Three assertions, because the old single one was green while trash was broken.
  (a) Moving an item to Trash in Finder issues exactly one `modifyItem` whose
  `.parentItemIdentifier` is `.trashContainer`, and exactly one `files.update` whose body carries
  `trashed: true` and no `uploadType`; Drive then reports `trashed: true`. **No `deleteItem` is
  issued and no `addParents` names `.trashContainer`.**
  (b) Emptying that item from Trash issues exactly one `deleteItem` and one `files.delete`, and a
  subsequent `files.get` returns 404.
  (c) A `deleteItem` against a non-empty directory *without* `NSFileProviderDeleteItemRecursive`
  returns `directoryNotEmpty` and issues **zero** `files.delete` calls. (R17, R18)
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
  operations and **no correlation record** — meaning no correlation table and no in-memory
  create/delete pairing, and specifically **not** "no state survives between the three calls", which
  a correct clause 21a implementation cannot satisfy because the queue row *is* state. The three
  operations produce three queue rows that do not reference one another — the guard on R3, the brief's headline rule, which the
  previous draft left with no acceptance criterion at all. Asserted by the R26 grep gate plus a unit
  test that no state survives between the three calls.
- **AC17** A `.contents` change on a Workspace-native stub completes **successfully** with
  `shouldFetchContent == YES` and empty `stillPendingFields`; the returned item's `capabilities` omit
  `AllowsWriting`; and the case issues **zero** Drive write requests, **zero** `deleteItem` calls, and
  returns none of `notAuthenticated`, `cannotSynchronize`, `excludedFromSync` or `noSuchItem`.
  The original form asserted only "an error, not success and zero bytes" — satisfied by
  `excludedFromSync`, which deletes the Doc. Its replacement pinned `notAuthenticated`, which stalls
  the domain and tells a signed-in user they are signed out. Asserting the *absence* of all four
  codes alongside the success path is what stops the next implementer reaching for one of them. (R24)
- **AC18** A transfer whose total byte count exceeds 5 TB is asserted to fail its queue row with the
  size-limit reason before any request is issued (R25).

## Known gaps carried into implementation

The out-of-family review found four requirements with no covering acceptance criterion. They are
recorded here rather than silently dropped; each is small, and the last is the one that can mint a
duplicate Drive file.

- **R4's combined `.contents` + `.filename` write.** The header says those two fields "should be
  synced together" or other devices observe a name/bytes mismatch. R4's phrasing can be read as two
  exclusive paths, and no AC asserts a single request carrying both `name` and bytes. Assert one.
- **R23's xattr / `tagData` persistence.** SCR-0001's `items` columns do not include them, and no AC
  covers the round trip. The column addition is SCR-0001's change.
- **`NSExtensionFileProviderAppliesChangesAtomically`** is never chosen, only mentioned. The default
  is non-atomic, which means the working set can observe a half-applied create. Leaving it at the
  default is fine — but say so deliberately rather than by omission.
- **`createItem` options `MayAlreadyExist` and `DeletionConflicted`.** The latter is the create that
  follows a remote delete of a locally edited file; ignoring the flag mints a **second** Drive file.
  This needs a clause and an AC, and ownership is probably shared with SCR-0017.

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
2. **Withdrawn 2026-08-15.** "Per the configured policy" in the brief was read as a per-account
   setting defaulting to trash. There is no setting: Finder's own Move to Trash and Empty Trash are
   the policy, and they arrive as two distinct framework calls (clauses 17 and 18). The rest of this
   assumption is kept only as the record of what was checked. **No mock carries this control** —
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
5. Idempotency keys are **Drive ids minted up front by `files.generateIds`**, stored on the queue
   row as `idempotency_key` and sent as the `id` field on `files.create` (clause 12). Drive
   documents no request-idempotency parameter, so replay safety is a local row plus an id the server
   will refuse to issue twice: a replayed create re-sends the same id and Drive answers `409
   Conflict`, which completes with that id and moves no bytes.

   **This supersedes an earlier assumption** that keys were extension-generated UUIDs written to the
   file's `appProperties` and recovered with a `files.list` lookup. That scheme costs 100 units to
   *find* a file whose id was lost, where this one costs 5 units to never lose it, and clause 12
   demoted it to a legacy fallback. Risk 2 — a create killed after the request left the machine but
   before its response was recorded — is closed by the generated id rather than by the lookup, and no
   criterion may assert the `files.list` path.
6. Package files (`.app`, `.rtfd`) arrive already zipped by the system where the extension requests
   it, and are uploaded as single blobs. Grounded in `claude-local.md` §6.2 quoting WWDC21: "The
   system will also zip package files for you if you request and present you with consistent
   package-level changes."

## Decisions (formerly open questions)

Settled 2026-08-15 by out-of-family review (`docs/reviews/review-SCR-0007.md`). None waits on a
human, a later spec, or an experiment we cannot run.

- **Trash or permanent delete, and where does the control live?** ~~Open~~ — **the question was
  wrong.** Finder already is the control: Move to Trash and Empty Trash arrive as two different
  framework calls. Trash is a `modifyItem` reparent to `.trashContainer` → `trashed=true`; permanent
  delete is `deleteItem` → `files.delete` (clauses 17, 18). No setting, and a setting would fight the
  framework.
- **Is the 750 GB/day cap distinguishable in the response?** **Not from any published Drive error.**
  Leave R20 conditional and **do not invent a failure class here** — instead persist the raw status
  and `reason` on the failed row so a live capture can be classified later. SCR-0018 A7 already
  places this under `driveFull` if one ever appears.
- **Does `disconnect(reason:)` need queue rows moved to `paused`?** **No, and there is no `paused`
  row state** (clause 21). Pause is SCR-0008's `disconnect`, and its clause 9 already says no local
  paused flag gates transfers. On disconnect: cancel in-flight *resumable* tasks while keeping the
  session URI and confirmed offset, so the work resumes rather than restarts.
- **Retention of `complete` queue rows.** **Until local midnight, then pruned, with a hard cap of 200
  oldest-first** so a busy day cannot grow the table without bound. `failed` and `cancelled` rows
  stay until the user acts on them — they are the ones carrying information.
- **Delete on a shared drive without permission.** **Reject with
  `fileProviderErrorForRejectedDeletion(of:)`** (`NSFileProviderError.deletionRejected`) carrying the
  current item. The header states this causes the system to re-create the item on disk, which is the
  correct outcome: the file still exists on Drive and Finder should show it again rather than
  pretending the delete worked.
- **Do resumable chunk `PUT`s each cost 50 quota units?** **No.** A chunk `PUT` goes to the session
  URI, not to `files.update`; the 50-unit price is the `files.update` *method* in Drive's per-method
  table. The initiate request is the one priced call. An earlier reading would have made large
  uploads look quota-prohibitive and pushed the design toward avoiding resumable uploads — which are
  the only thing that survives a kill.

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
   the key **is the Drive id the file will have**, so a create with no session URI is recovered by
   re-sending that id and reading Drive's `409` — no lookup required (R12, clause 12, Assumption 5,
   AC4, AC14).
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
   carve-out, R20's premise that the 750 GB cap is distinguishable at all, and AC13's 50 MB figure.
   Each is a candidate for reversal by the 2026-08-20 out-of-family pass.

   **One entry left this list rather than being reversed.** R12's idempotency scheme was the
   `appProperties` + `files.list` one, and it was listed here precisely because no source in the
   corpus described using `appProperties` that way. It is now `files.generateIds` plus Drive's `409`,
   which *is* the mechanism Drive documents for this race — so the clause stopped resting on
   inference instead of being defended.
