# Out-of-family spec review — SCR-0007

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the spec's own header records that the only adversarial pass was
in-family (Claude reviewing a Claude-authored spec), and names the failure mode that
pass is worst at: shared priors on what File Provider and Drive "obviously" do. Codex
(`gpt-5.6-sol`) is rate-limited until 2026-08-20. This lane is not Codex but it is
outside Claude's family, which is the property that pass was buying. Recorded as a
substitution, not as the original gate.
**Date:** 2026-08-15
**Scope:** `docs/specs/spec-SCR-0007.md` in full, plus `spec-SCR-0001.md`,
`spec-SCR-0004.md`, `spec-SCR-0005.md`, `spec-SCR-0006.md`, `spec-SCR-0008.md`,
`spec-SCR-0011.md`, `spec-SCR-0017.md`, `spec-SCR-0018.md`, `DESIGN.md`,
`design/mocks/html/menubar-transfers-expanded.html`, the shipping headers
`MacOSX26.5.sdk/.../FileProvider.framework/Headers/{NSFileProviderReplicatedExtension,NSFileProviderError,NSFileProviderDomain,NSFileProviderItem,NSFileProviderModifyItemOptions}.h`,
and the live Drive v3 pages `manage-uploads`, `limits`, `handle-errors`,
`files.update`, `search-files`, `properties`, `delete`.

---

## Job 1 — Refute

### Header and Drive claims that are correct

These were re-read from the 26.5 SDK and from Google's pages, not from the spec's
paraphrase.

- **Signatures (R1).** `createItem(basedOn:fields:contents:options:request:completionHandler:)`
  completes `(NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?)`.
  `modifyItem` is the same shape. `deleteItem` completes `(Error?)` only. Each
  returns `NSProgress`. Matches
  `NSFileProviderReplicatedExtension.h` 580–589, 762–771, 855–860.
- **Cancellation tuples.** create/modify: `(nil, [], NO, NSUserCancelledError)`.
  delete: `(NSUserCancelledError)`. The spec's context paragraph is right; R22
  does not carry it into the requirement (Finding 6).
- **`shouldFetchContent` (R13).** Returning `false` is the documented way to
  suppress the follow-up fetch when the returned item's content matches the
  supplied URL (header 455–460, 610–615).
- **Atomic saves as `modifyItem`.** Header plus the WWDC21 remap the spec cites:
  TextEdit/Office write-to-temp-then-rename is `modifyItem`, not delete+create.
  R3 / AC1 / AC16 are the right shape for "no rename heuristics."
- **Clone ownership.** The `contents` URL is owned by the system and unlinked
  after the completion handler returns (header 515–518, 687–690). R15 (upload
  that URL, do not re-stat the live file) is right *provided the handler is
  still open*, which R16 requires.
- **Upload types (R6).** Drive `manage-uploads` (updated 2026-08-10):
  `uploadType=media` for ≤5 MB with no metadata; `multipart` for ≤5 MB with
  metadata; `resumable` for >5 MB and as "a good choice for most applications
  … one additional HTTP request." Metadata-only is `PATCH` to
  `https://www.googleapis.com/drive/v3/files/{fileId}` with no `uploadType`
  (R4, AC5, AC6).
- **Resumable mechanics (R7, R9, R10, AC8, AC9).** Chunks in multiples of
  256 × 1024 except the last; session URI expires after one week and after one
  week of inactivity; probe is empty `PUT` with `Content-Range: */TOTAL`;
  `308` + `Range: bytes=0-42` means 43 bytes received, next byte is **43**.
  Google's own resume walkthrough then says "start with byte 44" — that is
  Google's off-by-one. AC8 is the arithmetically correct one. Implementers
  must not copy the 44.
- **4xx / 5xx (R11).** `manage-uploads` "Handle media upload errors": 5xx →
  resume; 403 rate-limit → retry; "any 4xx errors (including 403) during a
  resumable upload, restart." 429 is a 4xx that `handle-errors` separately
  tells you to back off. R11's 429 carve-out is a documented judgement call,
  not a silent misread. Keep the flag.
- **`storageQuotaExceeded` (R19).** Real. `handle-errors` publishes a 403 with
  `reason: storageQuotaExceeded`, message "The user's Drive storage quota has
  been exceeded." Mapping it to `insufficientQuota` is right. The 750 GB/day
  cap is still absent from that page (Open question 2).
- **Limits (R25, economics).** `limits` (updated 2026-07-31): 325,000 quota
  units/min/user; `files.update` = 50; 750 GB/day upload including copies,
  then a 24-hour block; 5 TB max upload. Correct.
- **`addParents` / `removeParents` (R5).** `files.update` query parameters;
  body `parents` is not the update path. Current Drive v3 also says a file
  has one parent and "specifying multiple parents isn't supported." R5 is
  still the move API; the "historical multiple parents" story is now
  legacy-only (SCR-0005 clause 7 already treats it that way).
- **`appProperties` search.** `files.list` `q` of
  `appProperties has { key='…' and value='…' }` is documented. The *scheme*
  (client UUID as the create-idempotency key) is not what Drive documents
  for upload retry — that is `files.generateIds` + `409 Conflict`
  (`manage-uploads`, "Use a pre-generated ID"). Finding 4.
- **`filenameCollision` is not a Drive error (R19).** Drive accepts
  case-variant siblings. Collision detection is SCR-0017 / SCR-0005 clause 6.
  Correct.
- **`DESIGN.md` L72, L91–94.** Per-row transfer state is mono. Rate limiting,
  automatic eviction and offline are not faults. Never blame the user; name
  the fix. The spec cites them accurately.
- **The transfers mock.** `menubar-transfers-expanded.html` has `st-active`
  (percent or ETA), `st-done` ("Complete"), a "Needs attention" notice that
  is not a row state, and "Done — 12 today." No `waiting` row, no `paused`
  row. The spec's description of what it is adding is accurate.

### Findings

**1. R17 / R18 / AC11 map `deleteItem` onto trash. The header, SCR-0004 and
SCR-0005 all say trash is a `modifyItem` reparent.**

R17: "`deleteItem` sets `trashed=true` via `files.update`. **The default is
trash, and only the default is load-bearing here.**"

R18: "`deleteItem` completes successfully when Drive reports the item already
trashed or already absent (404)"

AC11: "Deleting an item in Finder results in Drive reporting `trashed: true`
for its `fileId`."

`NSFileProviderReplicatedExtension.h` 774–778, verbatim: "Delete an item
forever. This is called when the user deletes an item that was already in
the Trash and the item should no longer appear there after this call."

`NSFileProviderDomain.h` 246–253: with `supportsSyncingTrash=YES` (the
documented default, `macos(13.0)`), "the system will reparent trashed files
… to `NSFileProviderTrashContainerItemIdentifier`."

SCR-0004 A5 already locked that default on and told SCR-0005 to handle the
reparent. SCR-0005 clause 16: "A **trash** is not a delete: the SDK defines
it as the item's `parentItemIdentifier` becoming `.trashContainer`, so it
reports through `didUpdate(_:)` … Permanent removals report through
`didDeleteItems`." AC12 there asserts exactly that split.

So Finder Move to Trash is `modifyItem` with
`.parentItemIdentifier → .trashContainer`. Empty Trash / delete-from-trash
is `deleteItem` → Drive `files.delete` (permanent, and on a folder
"`all descendants owned by the user are also deleted`" —
`drive/api/guides/delete`).

Two concrete failures if R17/R18 ship as written, given SCR-0004 A5:

- Finder delete never calls `deleteItem`. R4/R5 then treat the trash
  reparent as a normal move and issue `addParents` set to "the new
  canonical parent's Drive `fileId`." `.trashContainer` has no Drive
  `fileId`. The move either 404s or writes a garbage parent. AC11, which
  is written against `deleteItem`, stays green while trash is broken.
- Emptying Trash *does* call `deleteItem`. R17 sets `trashed=true` on an
  item that is already trashed; R18 then completes success as a no-op.
  The file stays in Drive trash. SCR-0005's trash enumerator still sees
  it and it reappears. Permanent delete is unreachable.

Open question 1 ("trash or permanent delete, and where does the control
live?") is the wrong question. Finder already is the control:
trash-in-Finder vs empty-trash. A settings toggle that overrode that
would fight the framework.

**Correction.** Replace R17, R18 and AC11 with:

> 17. A `modifyItem` whose `.parentItemIdentifier` becomes
>     `.trashContainer` is Drive trash: `files.update` with
>     `trashed=true` (and `supportsAllDrives=true`). It is not a
>     `deleteItem`. A `modifyItem` that leaves `.trashContainer` is
>     untrash: `trashed=false` plus `addParents` of the destination.
>     Neither path uses `addParents`/ `removeParents` against
>     `.trashContainer` itself — that identifier is not a Drive folder.
>
> 18. `deleteItem` permanently removes the item from Drive with
>     `files.delete` (`supportsAllDrives=true`). Already-absent (404 /
>     `notFound`) completes success, per the header ("already been
>     deleted remotely … report a success"). Already-trashed is the
>     *normal* input, not a success-without-work case: trash is still
>     on Drive until this call. Without
>     `NSFileProviderDeleteItemRecursive`, a non-empty directory is
>     rejected with `NSFileProviderError.directoryNotEmpty` (header
>     814–820) rather than `files.delete`, which would take the
>     children with it.
>
> - **AC11 (D)** Moving an item to Trash in Finder issues one
>   `modifyItem` with `.parentItemIdentifier == .trashContainer` and
>   one `files.update` whose body has `trashed: true` and no
>   `uploadType`; Drive then reports `trashed: true`. Emptying that
>   item from Trash issues one `deleteItem` and one `files.delete`;
>   a subsequent `files.get` is 404. A `deleteItem` against a
>   non-empty directory without `.recursive` returns
>   `directoryNotEmpty` and issues no `files.delete`.

Delete Open question 1 (settled in Job 2).

**2. R24's default error for a Workspace-stub `.contents` write is
`excludedFromSync`. The header says that error downloads the item and
then calls `deleteItem`. SCR-0011 already picked a different error.**

R24: "`modifyItem` completes with an error —
`NSFileProviderError.excludedFromSync` unless SCR-0011 settles a
different disposition"

SCR-0011 clause 12, already written: "if a write nonetheless reaches
the extension, `modifyItem` with `.contents` … returns
`NSFileProviderError.notAuthenticated`-class rejection … issues no
Drive request, and creates no conflict copy."

`NSFileProviderError.h` 138–143, verbatim: "When a provider returns
this error, it causes the item to be excluded from sync. The system
will ensure that the item (and any descendents …) are downloaded, and
then issue a deleteItem call to the provider for the item."

So the default R24 names, if anyone implements 0007 first, does this
on a Google Doc the user tried to edit: materialise the stub, then
`deleteItem`, which Finding 1 would have mapped to trash (or, after
the fix, to `files.delete`). Either way the Drive document is removed
because the user touched a shortcut. `notAuthenticated` (header
549–554 / 731–736) presents an error and backs off until
`signalErrorResolved` — no `deleteItem`.

AC17 only asserts "an error, not success and zero bytes." An
implementation that returns `excludedFromSync` passes AC17 and still
deletes the Doc.

**Correction.** Replace the error sentence of R24 with:

> `modifyItem` completes with
> `NSFileProviderError.notAuthenticated` (SCR-0011 clause 12's
> disposition; the exact code is 0011's to keep). This error is one
> of the four the header will present and stop on. Do not use
> `excludedFromSync`: that code is "keep on disk, drop from the
> cloud," and the drop is a `deleteItem`.

Pin AC17 to that code, and assert zero `deleteItem` and zero Drive
writes.

**3. R16 inverts SCR-0005's `contentVersion` derivation. SCR-0017
already has this as blocker B1.**

R16: "`contentVersion` derived from Drive `headRevisionId` (falling
back to `md5Checksum`)"

SCR-0005 clause 5: "`contentVersion` derives from `md5Checksum` where
Drive supplies one, else `headRevisionId`. Drive's `version` does not
appear in `contentVersion`."

SCR-0006 clause 8 reads 0005's value out of the store and does not
re-derive. SCR-0017 B1: for any binary file that carries both fields
the two rules emit different `NSData`, so a `baseVersion` minted by
the enumerator and a `contentVersion` minted by the upload path are
not comparable; clause 1 there reports a conflict on files that have
not diverged.

0005's order is the one that survives a metadata-only rename (Drive
`version` moves, `md5Checksum` / `headRevisionId` do not). R16's
order is the research-note order (`claude-local.md` §5.4 listed
`headRevisionId` first). One formula has to win, and it is already
0005's.

**Correction.** Replace the version sentence of R16 with:

> `contentVersion` is the value SCR-0005 clause 5 derives
> (`md5Checksum` where Drive supplies one, else `headRevisionId`;
> Workspace-native items use SCR-0011 clause 10). This spec does not
> restate or invert that rule. `metadataVersion` is Drive's
> monotonic `version` (plus the 0005 extras on the enumerator path).

**4. The queue row R8/R12/R21 specify is not the `transfers` table
SCR-0001 specified, and the state words disagree with SCR-0001 and
SCR-0008.**

SCR-0001 R8: direction (upload/download), Drive `fileId`, requested
content version, byte progress, session URI and expiry, attempt
count, next-attempt time, state, claim lease. Partial unique index
on `(fileId, direction, requested_version)` over non-terminal rows.
R9: a dead lease returns the row to **`pending`**.

SCR-0007 R8 adds: File Provider item identifier, operation, source
clone path, total byte count, confirmed offset (only from `Range`),
create-only idempotency key. R21's states are `waiting` / `active` /
`paused` / `failed` / `complete`.

SCR-0008 AC4: a store row in state **`queued`** renders `Waiting`.
Clause 9: "No local `paused` flag gates transfers" — pause is
`disconnect`.

Three missing columns matter on day one:

- **`createItem` has no Drive `fileId` until the create returns.**
  0001's unique index cannot prevent a duplicate in-flight create.
  R12's idempotency key has nowhere specified to live.
- **Confirmed offset ≠ "byte progress."** R8 forbids advancing from
  bytes we wrote; 0001's "byte progress" does not say that.
- **Clone path.** Without it R9 cannot resume a kill. The system
  URL in `contents` is unlinked after completion (header 515–518);
  if they complete early they must clone into the container first
  (same comment). R8 should say "a path we own."

R12's `appProperties` + `files.list` lookup works (search docs
confirm the `has { key, value }` form) but it is not the mechanism
Drive documents for this race. `manage-uploads` "Use a pre-generated
ID": mint with `files.generateIds` (5 quota units, "Other actions"),
send it as `id` on `files.create`, retry yields `409 Conflict` and
no second file. `files.list` is 100 units and is how you *find* a
file you already lost the id of; `generateIds` is how you never lose
it. The File Provider template identifier is *already* stable across
a crash replay (header 433–436) and is the natural local key.

R21 `paused` as a row state contradicts SCR-0008 clause 9. R22
"marks the queue row terminal" on cancel has no state in R21 that
means cancelled.

AC16 ("no state survives between the three calls") cannot pass if
R8 is implemented: the queue row *is* state. The intent is "no
*correlation* record." As written, a correct R8 implementation fails
AC16.

**Correction.** Add a schema delta this spec owns, pointed at
SCR-0001's `transfers` table (0001 is the file; this spec adds the
columns). Minimum:

- `item_identifier` (File Provider id; required; the replay key)
- `operation` (`create` / `modifyContent` / `modifyMetadata` /
  `trash` / `untrash` / `delete`)
- `clone_path` (nullable; a file we own)
- `total_bytes`, `confirmed_offset` (offset advances only from a
  server `Range`)
- `idempotency_key` (nullable; the `files.generateIds` value for
  creates, written as the Drive `id` on `files.create`)
- states: `queued` | `active` | `failed` | `complete` | `cancelled`.
  Not `waiting`, not `paused`, not `pending`. `queued` is what
  SCR-0008 AC4 already reads. Align 0001 R9's reclaim word to
  `queued` in 0001's own change.

Replace R12's lookup with: on create, mint a Drive id via
`files.generateIds` before the first byte; send it as `id`; a `409`
completes with that id and no further bytes. Keep `files.list` by
`appProperties` only as a fallback if a build ever created without
an id.

Replace AC16's "no state survives" with: no correlation table or
in-memory create/delete pairing; the three operations produce three
queue rows that do not reference each other.

**5. Every Drive write in this spec omits `supportsAllDrives=true`.
SCR-0005 and SCR-0006 already require it. Shared-drive files 404.**

SCR-0005 clause 14: `changes.list(…, supportsAllDrives: true,
includeItemsFromAllDrives: true)`. SCR-0006 clause 4:
`files.get?alt=media&supportsAllDrives=true`. SCR-0004 A1 / 0005
clause 2 put Shared Drives under the account root.

`files.update` and `files.delete` both take `supportsAllDrives`.
Without it, a rename, move, content save, trash or empty-trash on a
Shared Drive item returns 404 `notFound`. R18 then treats that 404
as "already gone" and completes `deleteItem` as success — the Shared
Drive file is still there, Finder thinks it is deleted, next
enumeration puts it back.

**Correction.** Add one sentence to R4/R5/R17/R18 (or a single
prefix on the Drive client this spec owns): every `files.create`,
`files.update`, `files.delete` and `files.list` issued here sends
`supportsAllDrives=true`. AC5/AC6/AC11 assert the query parameter
on the captured request.

**6. R22 never calls the completion handler the header requires,
and R9 races the system's own crash-retry.**

R22: "Cancelling the `Progress` … cancels the underlying
`URLSessionTask`, marks the queue row terminal, and leaves no
partially-created Drive file beyond an abandoned resumable session"

Header 568–570 / 750–752 / 844–846: on cancel, call the completion
handler with the cancellation tuple (`NSUserCancelledError`, and
for create/modify `(nil, [], NO, …)`). If they only cancel the
`URLSessionTask` and mark the row, the system waits, then
interrupts, then treats the missing completion as a crash and
**retries the callback** (header 556–557, 738–739: "including
crashes of the extension process … will cause the creation /
modification to be retried").

The same retry is why R9 cannot mean "on relaunch, start uploading
from every non-terminal row without waiting for a callback." A kill
mid-`createItem` produces *both* a live queue row *and* a fresh
`createItem` with the same template identifier (header 433–436).
Two drivers, one file, unless the re-entered callback *attaches*
to the existing row (and R12 / `generateIds` holds). SCR-0017
clause 4 cancels via R22; if R22 does not complete the handler,
0017's upload-race cancel does not actually release `modifyItem`.

**Correction.** Replace R22 with:

> Cancelling the returned `Progress` cancels the `URLSessionTask`,
> writes the queue row `cancelled` (non-retryable, not `complete`
> and not `failed`), and calls the completion handler once with
> the header's cancellation tuple. A `createItem` that has already
> returned a Drive `fileId` is left as that file — do not
> `files.delete` a successful create because the user cancelled
> the progress after Drive committed. A resumable session with no
> `fileId` is abandoned. On extension relaunch, a non-terminal row
> is not started on its own: the system's replay of the callback
> (same `itemIdentifier`) claims the row and continues it.

Add to AC3: the first request after relaunch is issued from the
replayed `createItem`, not from a relaunch scanner, and its
`itemIdentifier` equals the pre-kill template identifier.

**7. R19's unmapped-error path ignores the header's closed domain
list, and never names `deletionRejected` / `directoryNotEmpty`.**

R19: "Anything unmapped is returned as a transient error so the
system retries."

Header 559–564 / 741–746 / 835–840: errors must be
`NSCocoaErrorDomain` or `NSFileProviderErrorDomain`. Anything else
is constructed as `NSCocoaErrorDomain` /
`NSXPCConnectionReplyInvalid` with `NSUnderlyingErrorKey`. SCR-0006
clause 9 already wrote this table for the fetch path. A raw
`NSURLError` from `URLSession` is not in those two domains; the
system's behaviour is then unspecified, not "retry."

The delete error cases the header actually names are also missing:
`deletionRejected` (permission / stale `baseVersion` — system
re-creates the item on disk; this is Open question 5) and
`directoryNotEmpty`. `insufficientFilePermissions` is a documented
Drive 403 (`handle-errors`), not an unmapped transient.

**Correction.** Adopt 0006's wrapping rule on this path. Add two
rows: Drive 403 `insufficientFilePermissions` on delete →
`fileProviderErrorForRejectedDeletion(of:)` with the current item;
non-recursive delete of a non-empty directory → `directoryNotEmpty`
(Finding 1). Unmapped → `NSXPCConnectionReplyInvalid` + underlying.

### Requirements with no covering AC (not otherwise above)

- R4 combined `.contents` + `.filename` in one `modifyItem`. The
  header (451–453, 601–603) says those two fields "should be synced
  together" or other devices see a name/bytes mismatch. R4's
  semicolon can be read as two exclusive paths. No AC asserts one
  request carrying both `name` and bytes.
- R23 xattr / `tagData` in the shared store. SCR-0001's `items`
  columns do not include them. No AC.
- R1 `NSExtensionFileProviderAppliesChangesAtomically` is mentioned
  only in the header, never chosen. Default is non-atomic (working
  set can observe a half-applied create). Fine to leave as default;
  say so.
- `createItem` options `MayAlreadyExist` and `DeletionConflicted`
  (header 462–475) are unmentioned. The latter is the create that
  follows a remote delete of a locally edited file; ignoring the
  flag will mint a second Drive file. Needs a clause and an AC;
  ownership may be shared with SCR-0017.

### Not defects

- R2 / R3 / AC1 / the "no FSEvents, no rename heuristics" rule.
  Right, and the brief's headline.
- R6 / R7 / R10 / R11 (with the 429 flag left on) / R13 / R14 /
  R15 / AC2's three-way resume / AC4's completed-key half / AC5 /
  AC6 / AC8 / AC9 / AC14 / AC15 / AC18. These match the headers or
  the Drive pages.
- R20 remaining conditional until a live 750 GB rejection is
  captured. `handle-errors` has `storageQuotaExceeded` (account
  full) and `dailyLimitExceeded` (Cloud-project query cap). Neither
  is the 750 GB/day user upload block. Do not invent a reason
  string.
- AC13's 50 MB `footprint` budget, labelled as ours. Fine.
- Assumption 1's WAL-spike caveat on R8. Still true; not a new
  defect.
- Risk 7's list of inference-heavy clauses. R11's 429 carve-out
  and R20 stay inference. R12's `appProperties` scheme is the one
  this pass replaces (Finding 4), not merely flags.

R26's bare grep for `DispatchSource` will fail the first time
anyone uses a GCD timer for R11 backoff. Scope the grep to a file
watcher (`FSEventStreamCreate`, `DispatchSource.makeFileSystemObjectSource`,
`kqueue` + `EVFILT_VNODE`) or the gate becomes a ban on timers.

---

## Job 2 — Open questions, decided

None of these wait on a human, a later spec, or an experiment we
cannot run from the headers and the Drive pages. Each decision is
the one I would implement tomorrow.

### 1. Trash or permanent delete, and where does the control live?

**Decision.** No setting. Trash is `modifyItem` → `.trashContainer`
→ Drive `trashed=true`. Permanent delete is `deleteItem` →
`files.delete`. Finder is the control. R17 ships only the trash
*reparent*, not a `deleteItem`→trash default.

**Reasoning.** The 26.5 header already splits the two calls; SCR-0004
A5 already left `supportsSyncingTrash` at `YES`; SCR-0005 clause 16
already consumes that split. A per-account toggle would have to
either lie to Finder (empty-trash still looks like empty-trash but
we only re-trash) or fight the framework (treat Finder trash as
`files.delete`). No mock has the control because the control is
Finder's.

**Cost if wrong.** If we later want a "skip trash" preference, it is
a new `modifyItem` branch, not a rewrite of `deleteItem`. If we
ship R17 as written, empty-trash is a no-op (Finding 1) and files
never leave Drive.

**Spec edit.** The R17/R18/AC11 replacement in Finding 1. Delete
this open-question bullet. Replace Assumption 2 with: there is no
trash/delete setting; Finder trash vs empty-trash is the whole
policy.

### 2. Is the 750 GB/day cap distinguishable in the response?

**Decision.** Not from any published Drive error. Leave R20
conditional. Do not invent a 0007 failure class. Persist the raw
status + `reason` on a failed row so a live capture can be
classified later. If a capture ever appears, SCR-0018 A7 already
places it under `rateLimited` (a 24-hour block is not fixed by
buying storage), not `driveFull`.

**Reasoning.** `handle-errors` lists `storageQuotaExceeded`,
`userRateLimitExceeded`, `rateLimitExceeded`, `dailyLimitExceeded`.
The last is the Cloud-project query cap ("remove any usage caps
for Queries per day"), not the 750 GB user upload cap. `limits`
documents the cap and the 24-hour block and is silent on the HTTP
shape. Building a distinct class now is a guess; recording the raw
payload is not.

**Cost if wrong.** We miss a distinct string until the first live
hit. Adding a classifier row later is cheap. Shipping a guessed
reason and mapping it to `insufficientQuota` / `driveFull` is the
SCR-0018 R1 misroute.

**Spec edit.** Keep R20's first sentence and the "does not gate"
half of AC12. Add: every failed Drive response stores status,
`reason`, and body snippet on the queue row. Delete this
open-question bullet.

### 3. Does `disconnect(reason:)` need queue rows moved to `paused`?

**Decision.** No. Do not add a `paused` row state. Pause is
SCR-0008's `disconnect`; clause 9 there already says no local
paused flag gates transfers. On disconnect: cancel in-flight
*resumable* `URLSessionTask`s (keep session URI + confirmed
offset, row stays `queued`); let an in-flight `media` /
`multipart` request finish, then do not start the next. On
`reconnect`, the next callback or the existing non-terminal row
(Finding 6's attach rule) continues.

**Reasoning.** `NSFileProviderDomain.h` 173–176: a disconnected
domain stays browsable; updates stop. The callbacks stop arriving.
Moving rows to `paused` invents a state SCR-0008 will not draw
(its paused popover is domain-level, and it already renders
`queued` as `Waiting · 22% done`). Cancelling a `media` request
throws away bytes we cannot resume; that is the only special case.

**Cost if wrong.** If disconnect does not cancel a resumable PUT,
bytes keep moving after Finder has been told the domain is paused.
If we introduce `paused` anyway, SCR-0008 AC4 and clause 9 have to
move, for no extra UI.

**Spec edit.** Drop `paused` from R21 (Finding 4's state list).
Add one sentence: `disconnect` does not write a row state; it
cancels resumable tasks in flight and leaves the row `queued`.
Delete this open-question bullet.

### 4. Retention of `complete` queue rows.

**Decision.** Keep `complete` rows until local midnight on this
Mac, then prune. Hard cap 200 `complete` rows (oldest first) so a
busy day cannot grow the table without bound. `failed` and
`cancelled` stay until the user retries, reveals-and-dismisses, or
the item is gone from Drive. The mock's "Done — 12 today" is a
calendar-day group, not a lifetime history.

**Reasoning.** The mock is the only number we have ("12 today").
SCR-0001 does not specify a prune. Forever-`complete` is a
100k-item account's upload history written to the App Group
database for no reader. Midnight local is what "today" means on a
Mac; do not invent an account timezone.

**Cost if wrong.** Too-aggressive prune empties the Done group
while the window is open across midnight — acceptable, the mock
is a daily tally. Too-loose prune is disk, not correctness. The
200 cap is a backstop, not a product claim.

**Spec edit.** New R27 / AC19: after local midnight, delete
`complete` rows with `completed_at` on a previous local day; if
more than 200 `complete` rows remain, delete oldest until 200.
Assert with the injectable clock already required by AC15. Delete
this open-question bullet.

### 5. Delete on a shared drive without permission.

**Decision.** Reject. Return
`fileProviderErrorForRejectedDeletion(of:)`
(`NSFileProviderError.deletionRejected`) with the current item.
The header (807–812) says this "will cause the system to re-create
the deleted item on disk based on the latest metadata available
from the extension." Do not complete success and wait for
SCR-0005 to put it back.

**Reasoning.** `handle-errors` documents 403
`insufficientFilePermissions` as "the user doesn't have write
access." Completing success tells Finder the item is gone until
the next poll (15 s–10 min, default 30 s). `deletionRejected` is
the API for "we refuse, put it back now." SCR-0005 AC12's
`didDeleteItems` path is for a file that is actually gone on
Drive, not for a permission miss.

**Cost if wrong.** If the file was in fact deleted remotely and
Drive 403s for another reason, it flickers back until the next
delta — a brief ghost, then 0005 removes it. The other polarity
(accept, wait for enumeration) is a file that vanishes for up to
ten minutes and then reappears, which reads as a sync bug.

**Spec edit.** The R19 row in Finding 7. New AC20: a test double
returning 403 `insufficientFilePermissions` on `files.delete`
completes `deleteItem` with `deletionRejected`, issues no second
Drive write, and the item the handler would have the system
re-create is the pre-delete item. Delete this open-question
bullet.

### 6. Do resumable chunk `PUT`s each cost 50 quota units?

**Decision.** No. A chunk `PUT` goes to the session URI, not to
`files.update`. The 50-unit price is the `files.update` *method*
(`limits` per-method table). The initiate request is one
`files.create` / `files.update` (5 or 50 units). Subsequent `PUT`s
are the upload protocol and are not in that table. Fix the chunk
size at **8 MiB** (32 × 256 KiB). Official guidance is "Keep the
chunk size as large as possible so that the upload is efficient."
256 KiB is conforming and pathological; waiting on a measurement
of a price that is not documented is how this stays unfixed.

**Reasoning.** If the scare arithmetic were right (50 units × 8,000
chunks/2 GB), a single 2 GB upload would blow the 325,000/min
ceiling by itself and nobody could use resumable upload from a
client. Google recommends resumable as the default. Even if I am
wrong and each `PUT` *were* 50 units, 8 MiB → 256 requests/2 GB ×
50 = 12,800 units, still well under the ceiling.

**Cost if wrong.** If chunk `PUT`s are priced and 8 MiB is still
too chatty under a 429 storm, raise the chunk (16 or 32 MiB) —
R7 already allows any multiple. If they are free, 8 MiB is still
the right default for progress granularity and for not holding a
multi-hundred-megabyte `Content-Range` in flight. Do not ship 256
KiB either way.

**Spec edit.** Replace R7's last sentence with: "Chunk size is
8,388,608 bytes (32 × 256 KiB) for every chunk except the last,
which may be shorter. Session-URI `PUT`s are not billed as
`files.update`." AC9 stays (multiple of 262,144). Delete this
open-question bullet.

---

## What this pass does not ask you to reopen

The 429-vs-restart flag on R11, the 50 MB memory budget, the
"complete the handler only after Drive commits" reading of R16,
and Assumption 1's WAL-spike caveat are correctly named as risks
or judgements. Finding 6 is the one of those that is *specified
wrong* (cancel without completing; relaunch scanner vs callback
replay), not merely risky.

After the Job 2 edits land, the "needs input" tone in R17 and R20
is stale. The remaining work is the trash/delete split, the
`excludedFromSync` reversal, the `contentVersion` order, the
`transfers` schema delta, `supportsAllDrives` on every write, and
the cancel/replay completion rule — all implementation-blocking,
none of them still open questions.
