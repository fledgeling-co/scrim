# plan-SCR-0007 — Saving, creating, moving and deleting

**Spec:** `docs/specs/spec-SCR-0007.md` (corrected 2026-08-15 by `docs/reviews/review-SCR-0007.md`,
out-of-family) · **Surface:** macos · **Mocks:** `menubar-transfers-expanded.html`,
`state-drive-full.html`
**Depends on:** SCR-0001 (the `transfers` table and `Transfer` — merged), SCR-0002 (`TokenProvider`,
`Backoff`, `DateProviding`, `Sleeping` — merged), SCR-0004 (`FileProviderExtension` principal class —
merged), SCR-0005 (`DriveClient`, `ItemIdentifier`, `ItemMapping`, `CanonicalParent` — in flight),
SCR-0006 (the error-wrapping rule this path reuses — in flight)

Header claims below were re-read on 2026-08-15 from
`MacOSX.sdk/System/Library/Frameworks/FileProvider.framework/Headers/`, not from
`docs/deep-research/`. Every framework claim the spec rests on survived that read; the four things
that did not survive are in **Spec clauses I could not plan against as written**.

## Shape

**The callback is the driver. The queue row is not work anyone picks up.**

That is the tension, and it runs against the grain of everything else in this repo. SCR-0001 shipped
`claimNextTransfer(domainId:owner:)` — a pull-based drainer, which is the right shape for downloads
and the wrong shape here. The header is explicit that the system is already the retry engine: a
missing completion, "including crashes of the extension process, will be considered to be transient
and will cause the creation to be retried", and the template `itemIdentifier` is "guaranteed to stay
the same for a given item in case the creation is replayed after a crash." So after a kill there is
already exactly one driver for the file — the replayed callback — and a relaunch scanner that started
every non-terminal row would be a second one. Clause 22a says this; the shipped store API invites the
opposite.

So the row is bookkeeping that a callback **attaches to**, never work a scheduler claims:

- Commit before the first byte (R8), advance the offset only from a server `Range`, write terminal
  state in the completion path.
- Claim by `item_identifier`, not by "next pending row in this domain". That needs a new store read
  (below); it is not `claimNextTransfer` with a filter.
- Nothing in this item runs on a timer except R11's backoff between attempts *inside* one open
  callback.

Three further separations follow, and they are what keeps most of the spec inside `swift test`:

1. **Deciding is pure; moving bytes is not.** Which Drive verb, which upload type, which offset,
   which `NSError` — R4, R5, R6, R9, R10, R11, R17, R19, R24, R25 — are all functions of values, so
   they are tables, not branches at a call site. Only AC1/2/3/5/6/11/13 need a device.
2. **Content and metadata are different requests, and trash is metadata.** A rename, a move and a
   Move-to-Trash are one `PATCH` with a small JSON body and no `uploadType`. Only `.contents` opens
   an upload session. The spec's own worst historical defect was conflating the trash reparent with
   `deleteItem`, and the shape that prevents its return is that trash never reaches the transport
   layer at all.
3. **A create knows its Drive id before it sends anything.** `files.generateIds` (5 units) up front,
   sent as `id` on `files.create`; a replay re-sends the same id and Drive answers `409`. This is
   also what lets the row satisfy SCR-0001's `file_id NOT NULL` at insert time — the column that
   otherwise has no value until the create returns, which is the hole the review found.

## Files

**Add — `apps/macos/Sources/AppCore/Upload/`**

| File | Holds |
|---|---|
| `UploadPlan.swift` | the pure dispatcher: `(changedFields, totalBytes, isWorkspaceStub, recentLinkFailure) →` one of `.metadataOnly(fields)`, `.media`, `.multipart`, `.resumable`, `.trash`, `.untrash`, `.rejectedOverLimit`, `.restoreStub`. R4/R5/R6/R17/R24/R25 are one decision table, and trash resolving to `.trash` **here** is what stops it reaching the transport |
| `ResumeDecision.swift` | pure `(status, Range header, sessionAge, now) → .resumeFrom(Int64) / .restart / .backoffThenResume / .freshSessionNoProbe`. R9/R10/R11, AC7/AC8/AC15. Owns the arithmetic: `bytes=0-42` means 43 received and the next byte is **43** — Google's own resume walkthrough says 44 and is wrong |
| `WriteErrorMapper.swift` | pure `(status, Drive reason, transport error, operation) → NSError`, closed to `NSCocoaErrorDomain` / `NSFileProviderErrorDomain`; everything else `NSXPCConnectionReplyInvalid` with the original under `NSUnderlyingErrorKey` (SCR-0006 clause 9's rule, reused not restated). Also emits the raw `(status, reason, body snippet)` the row persists for SCR-0018 to classify later |
| `TransferJournal.swift` | the row lifecycle: commit-before-first-byte, claim-by-`item_identifier`, offset advanced **only** from a server `Range`, terminal writes, and the midnight prune with its 200-row cap |
| `CloneStore.swift` | clones the system's `contents` URL into our container before the handler returns, and owns `clone_path` lifetime. The header: the file at `url` "is owned by the system and is unlinked after the completion handler is called." Without this, R9 cannot resume anything |
| `UploadTransport.swift` | `UploadTransporting` + a recording double. File-backed only — `uploadTask(with:fromFile:)` and a chunk-slice variant; no member of this type takes or returns a whole-clone `Data`, so R14 is a property of the type rather than a rule call sites remember |
| `DriveWriting.swift` | the write verbs — `generateIds`, `create`, `update`, `delete`, `startResumableSession`, `putChunk`, `probe` — and the recording double. Conformance ships as `extension DriveClient: DriveWriting` **in this file**, so `supportsAllDrives=true` stays applied at SCR-0005's one site (R11a) rather than at seven new call sites |
| `LocalChangeCoordinator.swift` | the only thing the extension calls. Three entry points, the `Progress` each returns, its cancellation handler, and the exactly-once completion. Assembly only — every decision above it is already made |

**Change**

- `Sources/FileProviderExtension/FileProviderExtension.swift` (SCR-0004's) — three methods stop
  returning `NSFeatureUnsupportedError` and forward to `LocalChangeCoordinator`.
- **extends `Transfer` / the `transfers` table (owned by SCR-0001)** — adds `item_identifier`
  (required; the replay key), `operation`, `clone_path`, `confirmed_offset`, `idempotency_key`,
  `completed_at`, and `failure_status` / `failure_reason` / `failure_body`. `total_bytes`,
  `session_uri` and `session_uri_expires_at` already ship. Also **extends `ExtensionStore` (owned by
  SCR-0001)** with a claim-by-`item_identifier` read; `claimNextTransfer` is the wrong shape here and
  must not be reused with a filter.
- `Signing/Info-Extension.plist` — add `NSExtensionFileProviderAppliesChangesAtomically = NO`
  explicitly. The default is already non-atomic; the known-gaps list asks for it chosen rather than
  inherited, and the key is the only place that choice is legible.
- `docs/TESTING.md` — the upload row and the device lane.

**Not declared here.** `Cause` / `FailureClassifier` / `ErrorRowStore` are SCR-0018's; this item
persists the raw Drive failure and classifies nothing. `TransferState` is SCR-0001's and is consumed
unrenamed (see below). `TransferRowModel` is SCR-0008's.

## Order

1. **`WriteErrorMapper` and its table, first.** Every irreversible outcome in this item is an error
   code: `excludedFromSync` has the system download the item and then issue `deleteItem`, and clause
   18 now maps `deleteItem` to `files.delete` — so returning it on a Google Doc the user merely edited
   permanently removes the document, and on a directory it takes the subtree. Pinning the closed set
   before a single call site exists is what stops the next implementer reaching for one, and it is the
   same reason SCR-0006 put its classifier first.
2. `UploadPlan` — trash-is-metadata and the Workspace-stub disposition land before any transport
   exists to route them wrongly.
3. `TransferJournal` plus the SCR-0001 column and claim-read delta. Before any byte moves: R8 is
   "commit before the first byte", and a column set cannot be retrofitted once rows exist in a
   shipped App Group database.
4. `ResumeDecision` (AC7, AC8, AC15).
5. `CloneStore`, then `UploadTransport`.
6. `DriveWriting` conformance on SCR-0005's `DriveClient`.
7. `LocalChangeCoordinator` — cancellation, exactly-once completion, callback-replay attach.
8. The extension adapter, the plist key, the R26 source scan.

## Tests (`Tests/AppCoreTests/Upload/`)

- **AC16 / R3 — no correlation record.** A create, a `.filename` modify and a delete on neighbouring
  identifiers within one second produce three rows, none referencing another, plus the R26 scan.
  *Passes while broken:* the review's original "no state survives between the three calls" — a
  correct clause-21a implementation **fails** it, and an implementation holding an in-memory
  create/delete pairing while writing no row **passes** it. Assert the absence of a reference, not
  the absence of state.
- **AC4 / R12 — replayed create.** Completed key ⇒ zero HTTP and the recorded `fileId`. Non-terminal
  key ⇒ the same pre-generated id re-sent on one `files.create`, a `409` completing with it, zero
  content bytes and **zero `files.list`**. *Passes while broken:* asserting "one Drive file exists"
  against a double that could never have produced two.
- **R8 / AC14 — the row exists before the bytes.** 1 MB **and** 2 GB, both read back from the store
  before the first request. *Passes while broken:* testing only at 2 GB — the pre-review R8 left every
  sub-5 MB create with no protection at all, which is Risk 2.
- **AC2(a) provenance — the offset moves only from the server.** Return `200` with no `Range`; the
  confirmed offset must not advance. *Passes while broken:* any byte-total assertion — a full restart
  after a 40% drop totals 1.4× the file, which the pre-review 1.5× threshold admitted as a pass.
- **AC7 / AC8 table.** `404` and `400` ⇒ restart from 0 with a fresh session; `503` ⇒ resume from the
  confirmed offset; `429` ⇒ backoff then resume, **not** restart (R11's flagged deviation — invert
  this row if a live 429 contradicts it). `Range: bytes=0-42` ⇒ next chunk starts at 43; no `Range` ⇒
  0. *Passes while broken:* a client that always restarts satisfies every restart row and no other.
- **AC11 — the trash split, three ways.** (a) `.parentItemIdentifier == .trashContainer` ⇒ exactly one
  `files.update` with `trashed: true`, `supportsAllDrives=true`, no `uploadType`, **zero `deleteItem`**
  and no `addParents` naming `.trashContainer`. (b) empty-trash ⇒ one `files.delete`. (c) non-empty
  directory without `NSFileProviderDeleteItemRecursive` ⇒ `directoryNotEmpty` and zero `files.delete`.
  *Passes while broken:* the pre-review single AC, written against `deleteItem`, which stayed green
  while Finder's delete never reached `deleteItem` at all.
- **AC17 — the Workspace stub.** Success, `shouldFetchContent == true`, empty `stillPendingFields`,
  returned capabilities omit `AllowsWriting`, zero Drive writes, zero `deleteItem`, and the returned
  error is none of `notAuthenticated`, `cannotSynchronize`, `excludedFromSync`, `noSuchItem`.
  *Passes while broken:* "an error, not success and zero bytes" — satisfied by `excludedFromSync`,
  which deletes the document.
- **AC5 / AC6 — metadata-only.** Assert the **captured request**: `name`, or `addParents` +
  `removeParents`; `supportsAllDrives=true`; no `uploadType` parameter; body under 1 KB and non-empty
  (R4 — the request is not bodiless). Plus the known-gap case the spec asks for: one `modifyItem`
  carrying `.contents` and `.filename` together issues **one** request carrying both name and bytes,
  because the header says those fields "should be synced together." *Passes while broken:* a byte
  counter over an upload session, which a metadata `PATCH` never opens.
- **R22 — cancellation.** Cancelling the `Progress` calls the handler exactly once with
  `(nil, [], NO, NSUserCancelledError)`, writes `cancelled`, and issues no `files.delete` against a
  create that already returned a `fileId`. *Passes while broken:* asserting only the row state — the
  header treats a missing completion as a crash and retries, so that implementation uploads the file
  a second time and the row still reads correct.
- **R22a — replay attaches, nothing drains.** A non-terminal row is claimed by the replayed callback's
  `itemIdentifier`; with no callback, a drainer-style poll issues zero requests. Positive control: the
  same fixture with a callback does issue one.
- **AC15 / retention.** With `DateProviding` advanced past 7 days, the session URI is discarded with
  **zero probe requests**. Same injected clock: `completed` rows dated to a previous local day are
  pruned and more than 200 survivors trim oldest-first (the review's Job-2 decision 4, which has no
  numbered AC in the spec).
- **AC18 / R25.** A 5 TB+ total fails its row before any request, with the limit named in the reason.
- **R14 memory, structurally.** A source scan over `Upload/` finds no `Data(contentsOf:)`, no
  whole-clone `Data`, and no non-file `uploadTask` variant, with a positive control that the scan
  matched these files at all. *Passes while broken:* a byte-count assertion, which an implementation
  that buffers also satisfies. AC13's 50 MB `footprint` figure is device work and is our own budget,
  not a platform limit.
- **R26 gate.** A source scan over the extension target for `FSEventStreamCreate`,
  `DispatchSource.makeFileSystemObjectSource` and `kqueue`/`EVFILT_VNODE`, matching the
  `DomainSourceScanTests` / `SourceScanTests` house shape with its positive control. Scoped to file
  watchers, not to the bare word `DispatchSource` — the review is right that a bare grep bans the GCD
  timer R11's backoff wants.

## Boundaries stubbed, and why

| Boundary | Protocol | What stays unverified until a device |
|---|---|---|
| Drive write HTTP | `DriveWriting` | that Drive answers `409` to a replayed pre-generated id (AC4's premise), and that a live `429` does not invalidate a resumable session (R11's flagged deviation, AC7's `429` row) |
| Upload bytes on the wire | `UploadTransporting` | AC2's ≤1.05× total and `md5Checksum` match; AC3's session-URI identity across a kill |
| `NSProgress` cancellation from Finder | our own recorder | that the system honours the cancellation tuple without re-issuing the callback |
| The system's `contents` clone URL | injected directory | that the URL is unlinked exactly when the header says, which is what `CloneStore` exists to survive |
| Extension resident memory | — | AC13's 50 MB, measured with `footprint`; Instruments' Allocations view is documented in the corpus as reading flat while `rpages` climbs |
| Finder's Move to Trash and Empty Trash | — | AC11 in full — that the two arrive as `modifyItem` and `deleteItem` respectively under `supportsSyncingTrash=YES` |
| The 750 GB/day cap's HTTP shape | — | R20 and AC12's second half, which by decision **do not gate**; the row persists the raw status and reason so a live capture can be classified later |

## Spec clauses I could not plan against as written

Four, each planned to the corrected reading and flagged so the spec can catch up.

1. **R21's state words contradict merged code.** R21 requires `queued | active | failed | complete |
   cancelled` and justifies `queued` by "SCR-0008 AC4 already asserts that a row in state `queued`
   renders as `Waiting`". The shipped enum is `pending | inFlight | completed | failed | cancelled`
   (`Sources/SyncStore/Models.swift`), and `Sources/AppCore/MenuBar/TransferRowModel.swift:121`
   already records the divergence and maps `.pending → .waiting`. The five states R21 asks for all
   exist; only the words differ. This plan **consumes `TransferState` unrenamed** — renaming a merged
   enum is SCR-0001's change and it moves shipped SCR-0008 code and tests for a word.
2. **AC4's second case contradicts clause 12.** Clause 12 makes `files.generateIds` the mechanism and
   demotes `appProperties` + `files.list` to a fallback for files created by an older build; AC4 still
   asserts "one `files.list` lookup by `appProperties`" on a non-terminal row, which on a fresh build
   asserts the fallback as the primary path. Assumption 5 still describes the superseded UUID scheme
   too. Planned to clause 12; AC4(b) needs restating as "zero `files.list`, one `files.create`
   re-sending the same id, `409` completes with it."
3. **R7's chunk size is stale.** R7 says "Open question 6 has to be answered before a value is fixed",
   but the Decisions section settles OQ6 and the review fixes 8 MiB (32 × 256 KiB). Planned at
   **8,388,608 bytes**; AC9's multiple-of-262,144 assertion is unaffected.
4. **The spec carries two clause 22s.** The second (the pre-review wording: cancel the task, mark the
   row terminal, no completion handler) is exactly what review Finding 6 replaced, and implementing it
   produces a second upload of the same file. Planned to the first; the second should be deleted.

Two header details the spec does not state and the implementation needs. On `createItem` the returned
item's `itemIdentifier` must be **the provider's** identifier, not the template's — so the row's
`item_identifier` (the replay key) and the completed item's identifier are deliberately different
values. And `NSFileProviderErrorFilenameCollision` **is** a legitimate rejection the header will
resolve by bouncing an item; R19's "not on this list" means no *Drive response* maps onto it, not
that it can never be returned. Detection stays SCR-0017's.

## Carried decisions

The review's Job-2 answers are settled and not reopened: no trash/delete setting (Finder is the
control), no `paused` row state, 8 MiB chunks, `deletionRejected` on a permission-refused delete,
midnight retention with a 200-row cap, and no invented failure class for the 750 GB cap. Two of them —
retention and `deletionRejected` — reached the spec as prose in Decisions and never became numbered
requirements or acceptance criteria; both are built here and both are tested above, but nothing in the
spec gates them.

`contentVersion` is read from the value SCR-0005 clause 5 derived, never re-derived on this path
(`md5Checksum` where Drive supplies one, else `headRevisionId`). This is SCR-0017's blocker B1 and the
reason the two orders cannot coexist: they emit different `NSData`, so a `baseVersion` from the
enumerator and a `contentVersion` from this upload path stop being comparable and conflicts get
reported on files that never diverged.

The `supportsAllDrives=true` requirement is satisfied structurally rather than by discipline — it lives
on SCR-0005's client, and the conformance in `DriveWriting.swift` routes through it. If `DriveClient`
does not expose a request builder when this item starts, **add one there** rather than standing up a
second client here; a second client is how the parameter goes missing on one of four verbs and a
Shared Drive delete silently 404s into "already gone".
