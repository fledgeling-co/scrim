# spec-SCR-0005 — Listing Drive and tracking changes

**Status:** In Review — built 2026-08-15 (see Progress)
**Surface:** macos · **Pipeline:** native / logic-only · **Priority:** P0
**Brief:** `docs/features-to-triage/consumed/SCR-enumeration-and-sync-anchor.md`
**Depends on:** SCR-0001 (shared store), SCR-0002 (OAuth/token), SCR-0004 (domain lifecycle)

> **Adversarial review, 2026-08-15 — in-family lane (logged downgrade).** This spec was
> refuted by the same model family that wrote it; the out-of-family lane (codex
> `gpt-5.6-sol`) is rate-limited until 2026-08-20. An in-family reviewer shares the
> author's blind spots, so treat the SDK-header citations below as the load-bearing part
> of this pass and the prose judgements as weaker than an out-of-family verdict would be.
> Re-run the out-of-family pass before SCR-0005 merges if the lane is back.
>
> **Out-of-family substitution pass, 2026-08-15.** `grok-4.6` (a different model family, not
> Codex) reviewed this spec; findings and their disposition are in
> `docs/reviews/review-SCR-0005.md`. Clauses 2, 5, 12, 17, 20 and AC1, AC3, AC4, AC6, AC7,
> AC14, AC18 were corrected as a result. Recorded as a substitution for the Codex lane, not as
> the original gate.

## Summary

The enumeration layer of the File Provider extension: a root enumerator, a per-folder
enumerator, a working-set enumerator and a trash enumerator, all paginated; plus the delta
loop that drives them — Drive's `changes.list` polled on an interval, applied to the shared
store, followed by `signalEnumerator` on exactly the containers that changed. Shared drives keep
**separate change logs** from the user's (settled from Google's own docs — see Decisions), so the
loop reads one log per drive plus the user log, and the File Provider `syncAnchor` is a fixed-width
shared-store generation key resolving to those N tokens rather than the tokens themselves, which
would breach the 500-byte cap (clauses 12 and 18). Nothing here downloads file bytes; this feature
moves metadata only.

## Context & evidence

- **Enumerator contract.** `NSFileProviderEnumerator` requires exactly four methods —
  `enumerateItems(for:startingAt:)`, `enumerateChanges(for:from:)`, `currentSyncAnchor`,
  `invalidate()` — reporting through `NSFileProviderChangeObserver` and honouring
  `suggestedBatchSize`. Enumeration is paginated by design: "You can return less than the full
  set of items, and the system will pick up enumerating from where it left off"
  (`claude-local.md` §1.4, quoting WWDC21 10182).
- **Anchor mapping.** All five backends agree the `syncAnchor` is Drive's
  `startPageToken`/`newStartPageToken` serialised to `Data` (`SYNTHESIS.md`;
  `claude-local.md` §1.4, §5.2). `changes.list` returns changes oldest-first; `nextPageToken`
  continues pagination, `newStartPageToken` appears only at the end, max `pageSize` **1,000**
  (`openai-gpt56.md` §1.11).
- **SDK-verified constraints on that mapping** (read 2026-08-15 from
  `MacOSX26.5.sdk/System/Library/Frameworks/FileProvider.framework/Headers/`, which outranks
  the research corpus as first-party):
  - **Both the sync anchor and the page are capped at 500 bytes.**
    `NSFileProviderEnumerating.h`: "Sync anchor data is limited to 500 bytes. Setting a larger
    anchor **has the same effect as calling `finishEnumeratingWithError` with an expired sync
    anchor error**", and "Page data is limited to 500 bytes. Setting a larger `nextPage`
    interrupts the enumeration." Both failures are silent — an oversized anchor presents as a
    permanent re-enumeration loop, not as an error. This bounds clauses 8 and 18.
  - **`.pageExpired` and `.syncAnchorExpired` are the same error.**
    `NSFileProviderError.h`: `NSFileProviderErrorPageExpired = NSFileProviderErrorSyncAnchorExpired`
    (both `-1002`). They are synonyms, not distinct codes, so no test can tell them apart by
    value; only the call site (`enumerateItems` vs `enumerateChanges`) distinguishes them.
  - **`syncAnchorExpired` makes the system drop its cache.** `NSFileProviderEnumerating.h`:
    "If the enumeration fails with `NSFileProviderErrorSyncAnchorExpired`, we will drop all
    cached data and start the enumeration over starting with sync anchor nil." On a 100k-item
    domain that is the full-re-enumeration cascade named in Risks.
  - **Trashing is a re-parent, not a delete.** `NSFileProviderItem.h`: "When an item is
    trashed, its `parentItemIdentifier` becomes `NSFileProviderTrashContainerItemIdentifier`."
  - **`suggestedPageSize` and `suggestedBatchSize` are `@optional`** protocol properties, and
    "the system enforces a maximum of 100 times the suggested size"
    (`NSFileProviderEnumerating.h`). An observer may not supply one.
  - Availability: `.trashContainer`, `enumeratorForMaterializedItems` and
    `materializedItemsDidChange` are all `API_AVAILABLE(macos(11.0))`. `symlinkTargetPath`
    exists on `NSFileProviderItemProtocol`.
- **Containers.** `.rootContainer`, a Drive folder id, `.workingSet`, `.trashContainer`. The
  working set **must contain all materialized items**, because remote updates must reach local
  materialized copies (`openai-gpt56.md` §1.4). Signal the changed parent plus the working set
  when affected — the system tracks a folder only while it has an active enumerator, but always
  tracks the working set (`openai-gpt56.md` §1.3).
- **Polling, not push.** Drive push needs a publicly reachable HTTPS endpoint with a CA-issued
  certificate; a Mac has none (`SYNTHESIS.md`; `claude-local.md` §5.2). List calls cost 100
  quota units against 325,000 units/min/user (`claude-local.md` §5.3, primary). <INFERENCE
  from="325,000 ÷ 100 = ~3,250 List calls/min/user"> polling at 15–60s is quota-trivial per
  user</INFERENCE> — the source tags this as inference, not a documented figure
  (`claude-local.md` §5.2). Interval is user-owned, default 30s
  (`design/mocks/html/settings-sync.html`).
- **Memory.** No documented macOS limit exists for File Provider extensions, and no basis for
  asserting its absence either — the 20 MB figure is developer-reported and iOS-scoped
  (`claude-local.md` §6.3, CONFLICTING_EVIDENCE). Design as though one exists, and profile
  resident pages (`footprint`), not Instruments' allocation view.
- **Identity.** Identifiers derive from the stable Drive file id, never a path or name
  (`openai-gpt56.md` §1.5; `SYNTHESIS.md`).
- **Version split.** The two strongest backends disagree on the mapping and the disagreement is
  load-bearing. `openai-gpt56.md` §1.5 puts Drive's `version` in **both** components;
  `claude-local.md` §5.4 puts `headRevisionId`/`md5Checksum` in `contentVersion` and `version`
  in `metadataVersion` alone. Drive's `version` "captures every server-side change" including
  renames and moves, so gpt-5.6's mapping makes a rename invalidate `contentVersion` and force
  the system to discard and re-fetch bytes. Clause 5 takes `claude-local`'s mapping for that
  reason. Workspace-native files have no `md5Checksum`, no `sha256Checksum` and no
  `headRevisionId` (`claude-local.md` §2.4; `SYNTHESIS.md`), so neither component of the blob
  mapping is available for them. Their `contentVersion` is **not** settled here: SCR-0011
  clause 10 owns it and derives it "only from the stub-bearing fields … It must not incorporate
  `modifiedTime` or Drive `version`". Clause 5 defers to that.

## Requirements

**Containers and identity**

1. The extension implements four enumerator kinds: root (`.rootContainer`), folder (a Drive
   folder identifier), working set (`.workingSet`) and trash (`.trashContainer`).
2. Root enumeration returns "My Drive", one container per shared drive the account can see,
   and Trash, as distinct child containers. No blob file is emitted at root. This is the layout
   SCR-0004 settles in its A1 — "Shared Drives are enumerated as containers beneath the
   account's `.rootContainer`" — which adopts `openai-gpt56.md` §1.4's container table
   (`.rootContainer` is a "Synthetic account root" returning "My Drive," Shared Drives and
   optionally Trash). SCR-0004 records it as a product decision and does not list root layout
   among its open questions, so this clause is not blocked. If SCR-0004's A1 is ever reversed,
   this clause changes with it.
3. Item identifiers are formed as `gdrive:<domainUUID>:<driveId-or-myDrive>:<googleFileId>`
   and are stable for the life of the file (`openai-gpt56.md` §1.5).
4. Rename, move, trash and untrash change item metadata but never the item identifier.
5. For files with binary content, `contentVersion` derives from `md5Checksum` where Drive
   supplies one, else `headRevisionId` (`claude-local.md` §5.4). Drive's `version` does not
   appear in `contentVersion`: it increments on every server-side change including renames, and
   including it would make each rename invalidate the local copy. Workspace-native files have
   neither component; their `contentVersion` is defined by SCR-0011 clause 10 (derived from the
   stub-bearing fields alone, explicitly not from `modifiedTime` or Drive `version`) and this
   feature emits whatever that clause specifies rather than defining a second mapping.
   `metadataVersion` derives from `version + name + parents + trashed` plus the capabilities
   subset (`openai-gpt56.md` §1.5). For Workspace-native items SCR-0011 clause 11 states a
   narrower derivation ("Drive `version` plus `modifiedTime`"); the two agree on the outcome
   that matters here — Drive's `version` increments on rename and move, so a rename changes
   `metadataVersion` under either — but they are not the same expression, and which one the
   enumerator emits is SCR-0011's to settle, not this feature's.
6. Siblings differing only by case are emitted with deterministically disambiguated
   filenames — File Provider compares names case-insensitively even on case-sensitive
   volumes, and Drive permits both (`claude-local.md` §5.5). The scheme is fixed here because
   it is user-visible and cannot be changed later without renaming files under people: within a
   parent, order the colliding siblings by ascending Drive `fileId` (byte-wise); the first keeps
   its name unchanged and each subsequent one becomes `<stem> (2)<ext>`, `<stem> (3)<ext>`, …
   The ordering key is the `fileId`, never `createdTime` or enumeration order, so the emitted
   name for a given file is identical on every run and every machine.
7. A file with multiple parents is emitted under one canonical parent — the lowest-sorting
   parent id, byte-wise — and the other parents are not emitted here. The research recommends
   canonical parent **plus symlinks for the remainder** (`claude-local.md` §5.4); the symlink
   half is deliberately not taken in this feature, so a legacy multi-parent file is reachable
   from exactly one place. Separately, Drive `shortcut` items map to `symlinkTargetPath` where
   the target is in-domain (`claude-local.md` §2.4).

**Pagination**

8. `enumerateItems(for:startingAt:)` returns at most one page per call, with a non-nil
   `NSFileProviderPage` whenever more items remain; the page wraps Drive's `nextPageToken`.
   The serialised page must be **≤ 500 bytes** — a larger page silently interrupts the
   enumeration (SDK, above). The page therefore carries the Drive token and nothing that can
   grow unboundedly; where the composed page would exceed the cap, the extension stores the
   continuation state in the shared store and puts an opaque fixed-width key in the page.
9. Folder enumeration requests `files.list` with `pageSize` taken from the observer's
   `suggestedPageSize`/`suggestedBatchSize`, clamped to Drive's maximum of 1,000. Both
   properties are `@optional`; when absent or reported as `0` the extension uses **200**, and
   the value it actually used is recorded in the shared store so a test can read it.
10. A page token the extension can no longer honour is reported as
    `NSFileProviderError.pageExpired`, not as a partial or empty page. Note that
    `.pageExpired` and `.syncAnchorExpired` are the **same raw value** (`-1002`); the two
    clauses differ by call site, not by code.
11. A page is written to the shared store and released before the next is requested. No
    enumerator accumulates a full container in memory.

**Sync anchor and the delta loop**

12. `currentSyncAnchor` returns `nil` before any token is obtained. Once tokens exist it returns the
    **fixed-width shared-store generation key** of clause 18 — never a concatenation of the N page
    tokens, which would breach the 500-byte cap and be treated as a permanently expired anchor.
    OQ3 is settled toward the per-drive form (see Decisions), so this is the form that ships and the
    single-serialised-token alternative is withdrawn.
13. First run calls `changes.getStartPageToken` **once per change log** — once with no `driveId` for
    the user log, and once per shared drive with that drive's `driveId` — and persists each token
    transactionally before any enumeration result is reported.
14. The delta loop runs **one `changes.list` per change log**: the user log with no `driveId`, and one
    per shared drive passing that `driveId`. Each call uses `(pageToken, pageSize ≤ 1000,
    supportsAllDrives: true, includeItemsFromAllDrives: true, includeRemoved: true)` → apply each
    change to the store → follow `nextPageToken` → persist that log's `newStartPageToken` atomically
    when it appears. A log's failure is isolated: one shared drive returning `5xx` does not stop the
    others and does not touch their tokens.

    **This is the per-drive form, and OQ3 is settled toward it from Google's own documentation**
    rather than from the corpus (see Decisions). `includeItemsFromAllDrives: true` is still passed —
    it governs which *items* a response may contain, not which log is read — but it does not make the
    user log a superset, because a file moved into a shared drive stops being logged in the user log
    altogether.
15. `enumerateChanges(for:from:)` reports intermediate pages with `moreComing: true` and the
    final page with `moreComing: false`, carrying the anchor built from `newStartPageToken`.
16. Permanent removals report through `didDeleteItems(withIdentifiers:)`. A **trash** is not a
    delete: the SDK defines it as the item's `parentItemIdentifier` becoming
    `.trashContainer`, so it reports through `didUpdate(_:)` with the new parent, and untrash
    likewise. All other changes report through `didUpdate(_:)`, which the SDK also documents as
    the insertion path for new items.
17. A token Drive **rejects** causes
    `finishEnumeratingWithError(NSFileProviderError.syncAnchorExpired)`, discards the stored
    token and re-obtains one. Item rows survive and are reconciled by the re-enumeration; the
    system, however, drops its own cache and re-enumerates from nil (SDK, above), so this path
    is expensive and must not fire on a transient fault. Rejection is **only** an HTTP `400`
    or `404` whose error body names the page token as invalid; the discriminator is the body,
    not the status, because no source in the corpus documents which status Drive returns for a
    stale `changes.list` page token. `401`, `403`, `408`, `429`, every `5xx`, a `400` or `404`
    whose body does not name the token, and every transport-level failure are transient: they
    retry under clause 23 and leave the stored token untouched.
18. Page tokens are stored in the shared SQLite (SCR-0001), never in process memory alone, **one
    row per change log, keyed `(domain, driveId)`** with a sentinel `driveId` for the user log. The
    anchor handed to the system is a fixed-width generation key resolving to that row set, never the
    tokens themselves: ten shared drives' tokens serialised together would exceed 500 bytes, and an
    oversized anchor is treated as permanently expired with no error reported. AC13 guards it.

**Signalling**

19. After a delta batch, `signalEnumerator(for:)` is called **once, with
    `NSFileProviderWorkingSetContainerItemIdentifier`, and with nothing else.**

    **Per-parent-container signalling does not work on this extension type and an earlier draft of
    this clause required it.** Verbatim from `NSFileProviderManager.h`: *"When using
    `NSFileProviderReplicatedExtension`, only call this method with
    `NSFileProviderWorkingSetContainerItemIdentifier`. Other container identifiers are ignored. The
    system will automatically propagate working set changes to the UI, without explicitly signaling
    the containers currently being viewed in the UI."* SCR-0004 clause 1 requires a replicated
    extension, so every per-folder call the old clause specified would have been silently discarded —
    and its acceptance criterion asserted that those exact calls were made, so the suite would have
    gone green over calls the system ignores.

    **The consequence is that working-set membership is the delivery mechanism, not bookkeeping.**
    A change reaches the folder the user is looking at only because the affected item is in the
    working set and the system propagates from there. That makes clause 20's membership rules
    load-bearing for correctness rather than for tidiness, and it means a change to an item that is
    in no working set reaches the UI only when that folder is next enumerated.
20. The working set contains every materialized item; membership carries a reason so an item is
    removed only when no reason remains (`openai-gpt56.md` §1.4). This feature writes and clears
    exactly one reason — `materialized` — because it is the only one it can produce: pinning is
    SCR-0015's, uploads are SCR-0007's and conflicts are SCR-0017's, all out of scope here. The
    reason column must accept the source's full vocabulary (`materialized`, `pinned`,
    `favorite`, `recent`, `pending_upload`, `conflict`) so those features can write theirs
    without a schema change, and the removal rule must be "remove when no reason remains"
    rather than "remove when not materialized". No feature in this release writes `favorite` or
    `recent`. *Schema note:* SCR-0001's table list (items, sync_anchors, transfers, pins,
    conflicts, errors, commands) has no working-set membership table; this clause needs one, and
    adding it is SCR-0001's change, not this feature's.
21. `materializedItemsDidChange` enumerates
    `NSFileProviderManager.enumeratorForMaterializedItems()` from its own saved anchor and
    updates working-set membership (`openai-gpt56.md` §1.4; `claude-local.md` §4.1).

**Polling and quota**

22. The delta loop runs on a user-configurable interval — 15s, 30s, 2min, 10min, default 30s
    (`design/mocks/html/settings-sync.html`) — read from the shared store each tick so a
    change applies without restarting the extension.
23. `403 userRateLimitExceeded` and `429` trigger truncated exponential backoff
    `min(((2^n) + random_ms), maximum_backoff)`, `random_ms ≤ 1000` recalculated per retry
    (`claude-local.md` §5.3). Google documents `maximum_backoff` as "typically 32 or 64
    seconds"; **64s is this feature's choice**, not a documented constant.
24. While backing off, the extension records a rate-limited state and next-attempt time in the
    shared store and reports no error to the system or the user — this is normal operation
    during a large first sync (`DESIGN.md`; `design/mocks/html/state-rate-limited.html`).
25. Network unreachability suspends the poll loop and resumes on reachability without
    invalidating the stored token.

**Progress and copy**

26. Initial enumeration publishes to the shared store, for the first-sync surface: the count of
    metadata records enumerated so far, and an estimated total. The estimate has no Drive
    endpoint behind it (A6), so it is defined here as the running count divided by the fraction
    of known containers already enumerated, and it is written alongside a flag marking it an
    estimate so the surface can say "about" (`design/mocks/html/onboarding-first-sync.html`).
    The counts are of metadata records, and the surface's copy says no file contents are
    downloading (`DESIGN.md`).
27. Counts are written to the shared store as plain integers with no formatting, thousands
    separators or units. How they are rendered — the mono stack and tabular figures required by
    `DESIGN.md` — belongs to SCR-0008/SCR-0009, which read these rows.

## Acceptance criteria

- **AC1** Root enumeration of an account with two shared drives yields exactly four children —
  My Drive, both shared drives, Trash — with four distinct identifiers, and emits no blob file
  at root. This gates clause 2, which SCR-0004's A1 settles; it is assertable now against a
  Drive API test double returning two `drives.list` entries.
- **AC2** A 5,000-child folder issues more than one `files.list`. Each request's `pageSize`
  equals the observer's suggested size when one is offered and 200 when none is, is never
  above 1,000, and the value used is readable from the shared store. Every child appears
  exactly once across the pages.
- **AC3** Renaming a file remotely leaves its identifier unchanged. Moving it leaves its
  identifier, `filename`, `contentVersion` and `documentSize` unchanged and changes
  `parentItemIdentifier` to the new parent; `metadataVersion` also changes, because clause 5
  derives it from `parents`. No other item field the enumerator emits differs.
- **AC4** With the interval at the default 30s and a Drive API test double whose `changes.list`
  begins returning a change at a controlled instant T, the extension's store reflects that
  change by T+45s and `signalEnumerator` has been called for the affected container by T+45s,
  over 20 consecutive runs with no run exceeding the bound. The clock starts at T because that
  is the only instant a test can control: Drive's own web-UI-to-`changes.list` propagation is
  outside the extension and is not gated here, and neither is Finder's redraw, which the
  extension cannot observe. A live-Drive pass — edit in the Drive web UI, observe the change on
  the mounted domain within 60s — is a release soak check recorded with its measurements, not
  an automated gate.
- **AC5** With a token forced invalid by a `400` naming the page token, `enumerateChanges`
  completes with error code `-1002` in the `NSFileProviderErrorDomain`, a fresh token is
  obtained, and the container re-enumerates to the same item set with no duplicate or orphaned
  rows. The assertion is on the code's value and the call site: `.pageExpired` and
  `.syncAnchorExpired` are the same value and cannot be told apart by name.
- **AC6** *(no absolute target exists — OQ5. **Rewritten 2026-08-15**; the original is kept below
  because why it was unmeetable is the useful part.)* In one run over a synthetic corpus, with peak
  extension resident memory (`phys_footprint`) sampled during a 10,000-item and a 100,000-item
  enumeration, and against a control enumerator that retains every page:

  1. **The enumeration does not accumulate per item.** The 100k measurement is **≤ 2% of the
     control's** at the same item count. Measured on first execution: 557 KB against 65.7 MB, or
     0.85%. The control is what makes this discriminating — it holds 6.9 MB at 10k and 65.7 MB at
     100k, so an implementation that started retaining pages would fail by an order of magnitude
     rather than by a few percent.
  2. **The growth is not linear in item count.** The 100k measurement exceeds the 10k measurement
     by **no more than 32 VM pages (512 KB)**. Measured: 557,056 − 278,528 = 278,528 bytes, exactly
     17 pages. Ten times the items for 17 pages is roughly **3 bytes of marginal footprint per
     item**, which is the property "flat curve" was reaching for.

  Both halves pass or fail on first execution and need no pre-existing baseline. The 100k trace is
  committed when first recorded and later runs additionally assert against it.

  > **Why the original could not pass, whatever the code did.** It required the 100k footprint to
  > be within **15%** of the 10k one. `phys_footprint` on Apple silicon quantizes to **16 KB VM
  > pages** — the two measurements are 17 and 34 pages exactly — so 15% of 278 KB is 42 KB, under
  > three pages. The bound was finer than the instrument's resolution, so any genuine difference of
  > one or two pages failed it. The measured 2.00× ratio was read as a defect twice, including by
  > me, before an out-of-family review (grok-4.6, 2026-08-15) identified the quantization and
  > overturned both explanations — including my claim that the residual was SQLite's page cache at
  > a 2 MB default, which was wrong on this machine. A criterion must be expressible in the units
  > its instrument reports.
- **AC7** After a delta batch, `signalEnumerator(for:)` is called **exactly once**, with
  `NSFileProviderWorkingSetContainerItemIdentifier`, and with **no other container identifier** —
  asserted as a positive check on the one call *and* a negative check that no per-folder identifier
  was passed. The earlier form asserted one call per affected parent container plus the working set,
  which would have passed over calls the system documents as ignored. Working-set membership is
  asserted separately (clause 20): an affected item that is a member is in the set when the signal
  fires, and one that is not a member does not become one.
- **AC8** A materialized item's remote content change is delivered through the working-set
  enumerator with no enumerator created for, and no `files.list` issued against, the containing
  folder.
- **AC9** Drive siblings `Report.pdf` and `report.pdf` both enumerate, with distinct filenames
  and identifiers and no `filenameCollision` raised. Re-running the enumeration, and running it
  on a second machine against the same account, produces the identical name-to-`fileId`
  assignment — clause 6's determinism is the part that must be asserted, not just distinctness.
- **AC10** An injected `429` produces retries whose nth gap falls in `[2^n, 2^n + 1]` seconds
  until capped at 64s, with the sub-second component differing between retries; no user-visible
  error state is produced, and next-attempt time is readable from the shared store.
- **AC11** Killing the extension mid-delta and relaunching resumes from the last persisted
  token and converges on the identical item set that an uninterrupted run of the same change
  sequence produces.
- **AC12** A remotely trashed file reports through `didUpdate(_:)` with `parentItemIdentifier`
  equal to `.trashContainer`, disappears from its former parent's enumeration and appears in
  the trash enumeration. A permanently deleted file reports through
  `didDeleteItems(withIdentifiers:)`.
- **AC13** A serialised sync anchor and a serialised page are each ≤ 500 bytes for an account
  with 10 shared drives and a maximum-length Drive page token, asserted directly on the bytes
  handed to `finishEnumeratingChanges(upTo:)` and `finishEnumerating(upTo:)`. Guards the silent
  failure in which an oversized anchor is treated as expired forever.
- **AC14** Each of `401`, `403`, `429`, `500`, a `400` whose body does not name the page token,
  a `404` whose body does not name the page token, and a dropped connection during
  `changes.list` leaves the stored page token byte-identical and produces no
  `syncAnchorExpired`. A `400` naming the token and a `404` naming the token each discard it;
  those two are the only inputs that do (clause 17). Guards the anchor-loss cascade named in
  Risks.
- **AC15** Dropping the network mid-poll suspends the loop, restoring it resumes polling within
  one interval, and the stored token is byte-identical across the outage.
- **AC16** Changing the interval setting while the extension is running changes the next poll
  gap without the extension being restarted.
- **AC17** A file with two parents enumerates under the lowest-sorting parent id, and repeated
  enumerations — including after an extension relaunch — place it under the same parent every
  time. Guards the multi-parent oscillation named in Risks.
- **AC18** For a file with binary content, a remote rename changes `metadataVersion` and leaves
  `contentVersion` byte-identical, asserted on the `NSData` the enumerator emits before and
  after the delta. Guards clause 5's divergence from `openai-gpt56.md`'s mapping. The
  consequence — that the system does not re-fetch bytes — is deliberately not asserted here:
  `fetchContents` is SCR-0006's entry point and this feature moves metadata only, so no test in
  this scope can observe a fetch that did not happen.

## Out of scope

Content fetch, thumbnails and exports (SCR-0006, SCR-0011, SCR-0012); local writes, uploads and
write-side conflicts (SCR-0007, SCR-0017); pinning, recursive offline and eviction (SCR-0015,
SCR-0016); domain registration (SCR-0004) and OAuth (SCR-0002); the shared SQLite schema and its
concurrency discipline (SCR-0001) — this feature names the rows it needs but does not settle
WAL-vs-XPC; Spotlight (SCR-0013); menu-bar and Finder presentation of enumeration state
(SCR-0008, SCR-0009) — this feature writes the rows those surfaces read and does not format
them. Restore and permanent-delete from trash (A3). Symlink representation of a multi-parent
file's non-canonical parents (clause 7). Working-set membership reasons other than
`materialized` — `pinned` (SCR-0015), `pending_upload` (SCR-0007) and `conflict` (SCR-0017) are
written by those features, not this one (clause 20). Workspace-native `contentVersion` and stub
representation (SCR-0011). No server-side webhook relay: polling is the shipped mechanism.

**One exception, agreed with SCR-0013 and recorded here so it is owned rather than disclaimed by
both specs.** SCR-0013 R16 writes `items` rows from its search path. Search is out of scope above,
which — with SCR-0013's own out-of-scope line disclaiming changes to enumeration — left an
extension-role write to this feature's table belonging to neither document. The exception is narrow,
and it is these four properties:

- **Insert-if-absent only, in one statement.** A search hit on a row that already exists writes
  nothing. There is no update path on the writer, so "never overwrite an enumerated row" is a
  structural fact rather than a discipline anybody has to remember, and the insert is a single
  `INSERT … ON CONFLICT DO NOTHING` (`ExtensionStoring.insertItemsIfAbsent`) rather than a read
  followed by a write — a check-then-upsert has a window in which an enumeration commits the row,
  and the search write would then replace its disambiguated name (clause 6) with the raw one. An
  upsert would also null that row's checksums and its derived `contentVersion`, after which
  SCR-0006 would fetch against a version clause 5 would never have emitted.
- **Through this feature's mapper.** The insert goes through `ItemMapping.item(from:…)` and clause
  3's identifier, so the column set, the identifier form and the version derivation are this
  feature's by construction rather than by agreement.
- **The shared field mask.** Search sends `DriveFieldMask.filesList`, not a mask of its own. A mask
  correct for *resolving* an item is short for *persisting* one.
- **Never `signalEnumerator`.** A search result is not a change anybody is behind on: the system was
  handed the item by the search enumerator itself.

## Assumptions

- **A1** Shared drives are folders inside the account domain, not separate domains — implied by
  the brief's root acceptance. SCR-0004 settles this in its own A1 ("containers beneath the
  account's `.rootContainer`, not as separate domains") and puts "Shared Drives as separate
  domains" out of scope; it is recorded there as a product decision on a corpus that is not
  unanimous, so a reversal is possible but is not an open question. If it did reverse,
  clause 2 changes. Clause 18 does not: OQ3 is settled toward per-drive change logs from Google's
  own documentation, so the per-drive token rows stand regardless of how the domain layout resolves.
- **A2** "Shared with me" is not enumerated here. `openai-gpt56.md` §1.4 lists it as a policy
  choice, and the brief names only My Drive, shared drives and trash.
- **A3** Trash is read-only here: it enumerates; restore and permanent-delete are not built.
  The brief names trash only as a root child; the `.trashContainer` enumerator and AC12 are this
  spec's addition, on the grounds that a child container that cannot be enumerated is inert.
- **A4** Clause 7's canonical parent is the lowest-sorting parent id, serving legacy data only.
  Google's current `files.update` reference states multiple parents are no longer supported,
  but `openai-gpt56.md` records this as CONFLICTING_EVIDENCE — the "Files and folders overview"
  still describes a My Drive file in multiple folders, and the recommendation is single-parent
  plus shortcuts *while retaining tests for legacy data* (`openai-gpt56.md`, Evidence Table and
  Knowledge Gaps). This is not settled in Google's own docs.
- **A5** `docs/CODING_PRACTICES.md` and `docs/NEW_PROJECT_BEST_PRACTICES.md` are TypeScript and
  web-stack specs; the rules binding here are behavioural — no invented APIs, explicit boundary
  types, no silent rule skips. Swift conventions follow `apps/macos/`.
- **A6** No Drive endpoint returns a total item count, so clause 26's estimate is derived and
  is marked as an estimate wherever it is written.
- **A7** Case disambiguation (clause 6) is not in the brief. It is included because enumeration
  is what emits filenames, and the framework raises `filenameCollision` if it is skipped; the
  scheme is pinned in clause 6 rather than deferred because it is irreversible once shipped.

## Decisions and remaining open questions

Three of the five were settled on 2026-08-15 against **Google's own reference and guides**, which
outrank the research corpus as first-party. The corpus had them as inference or as a split between
backends; the docs answer two outright and leave one genuinely open.

**Settled — OQ3: shared drives have separate change logs. The per-drive form ships.**
`about-changelogs`: *"After a file is moved to a shared drive, that shared drive change log continues
logging changes for that file, **not the user change log**."* and *"You should then query the shared
drive change log to detect new changes to that item."* and, in the other direction, *"changes to those
items are tracked in the user change log, not the shared drive change log."* `changes.getStartPageToken`
accepts a `driveId` — *"The ID of the shared drive for which the starting pageToken for listing future
changes from that shared drive will be returned"* — and `changes.list`'s `driveId` says *"If specified
the change IDs will be reflective of the shared drive; use the combined drive ID and change ID as an
identifier."* Two distinct logs with two distinct id spaces. `includeItemsFromAllDrives` does not make
the user log a superset: it governs which *items* a response may contain, not which log is read.
Clauses 12, 13, 14 and 18 are rewritten to the per-drive form and the single-log alternative is
withdrawn. AC13 stops being defensive and becomes load-bearing, because ten drives' tokens really
would exceed the 500-byte anchor cap.

**Settled — a `startPageToken` does not expire.** `changes.getStartPageToken`'s response documents
that the returned page token *"doesn't expire."* This is the first-party confirmation of what
`perplexity.md` asserted and `SYNTHESIS.md` recorded as unsupported from the weakest backend. Clause
17 stays exactly as written — a token can still be *rejected* for reasons other than expiry, and the
clause is the guard against discarding one on a transient fault — but expiry is not a steady-state
event to tune a retry cadence around. Note the precise scope: the guarantee is stated for the token
`getStartPageToken` returns, not for every `nextPageToken` mid-pagination.

**Still open — `changes.list` history retention.** Not documented on `manage-changes`,
`about-changelogs`, or either REST reference; all four were read. If a stored token can age past a
retention window, a long-offline Mac needs a full re-enumeration path with a visible duration rather
than a silent one. Clause 17 already routes a rejected token to `syncAnchorExpired` and re-obtains,
so the behaviour is correct either way; what is unknown is how often it fires and whether it warrants
telling the user "this is going to take a while" rather than re-syncing quietly. **Not blocking:**
build clause 17 as specified and measure.

**Settled — OQ4** was downgraded to confirmation on 2026-08-15 and is not reopened: the mock's pane
is a folder inside the domain, not the domain root. If SCR-0004's A1 is ever reversed, clause 2 and
AC1 change with it.

**Still open — OQ5: enumeration throughput at 100k+ items.** No published macOS File Provider
benchmark exists, so AC6 asserts a flat curve (100k within 15% of 10k) rather than an absolute
ceiling. An absolute target is unanswerable until a first measurement exists, and AC6 produces that
measurement.

## Risks

- **Oversized anchor is a silent permanent failure.** An anchor over 500 bytes is treated
  exactly as an expired one, so a per-drive token design that serialises N tokens into the
  anchor re-enumerates the whole domain on every pass and never reports an error. AC13 is the
  guard; clause 18's generation-key indirection is the mitigation.
- **Memory attribution.** An extension OOM surfaces as an unexplained relaunch attributable to
  nothing. Clauses 8–11 and resident-page profiling mitigate it, but with no documented limit
  the ceiling is discovered rather than designed to (`claude-local.md` §6.3).
- **Anchor loss cascades.** Discarding the token on a transient error turns every network blip
  into a full re-enumeration of a 100k-item Drive — and the system drops its own cache too, so
  the cost is larger than the extension's own work. Clause 17 names the discriminator; AC14 is
  the guard.
- **Over-signalling.** Signalling more containers than changed makes Finder re-enumerate
  aggressively and multiplies `files.list` calls. AC7 is the only regression guard.
- **Multi-parent oscillation.** A non-deterministic canonical parent makes items move between
  folders on successive enumerations (`claude-local.md` §5.4). AC17 is the guard.
- **Poll interval versus project quota.** Per-user quota is ample, but the 1,000,000 units/min
  project ceiling caps roughly 10,000 concurrent one-minute pollers (`claude-local.md` §5.2,
  INFERENCE); at 15s that arrives four times sooner. Installed-base risk, not per-user.
- **Case disambiguation is user-visible.** Whatever clause 6 emits becomes the filename people
  and their tools reference; changing the scheme later renames files under them. Pinning the
  scheme now and asserting its determinism (AC9) is the mitigation.
- **Version-mapping divergence.** Clause 5 departs from `openai-gpt56.md` §1.5 on the strength
  of `claude-local.md` §5.4 and Drive's own definition of `version`. If that reading is wrong,
  content changes could go undetected rather than over-detected — the worse direction. AC18
  tests the rename case for blob files; a content-change case belongs to SCR-0006's fetch path,
  and the Workspace-native case is SCR-0011's (its own acceptance criteria assert it).

## Progress — built 2026-08-15

**Status:** In Review · branch `feat/SCR-0005-enumeration` · gate green
(`pnpm install --frozen-lockfile` + `turbo run typecheck build --force`; `swift build` +
`swift test` → **Executed 373 tests, with 16 tests skipped and 0 failures**, against a `main`
baseline of 298 / 15 / 0 — no existing test was removed or weakened).

### Where it lives

| Layer            | Files                                                                                                                                                                           |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Drive boundary   | `apps/macos/Sources/AppCore/Drive/` — `DriveFile`, `DriveListing`, `DriveClient`, `DriveError`, `DriveBackoff`                                                                  |
| Pure enumeration | `apps/macos/Sources/AppCore/Enumeration/` — `DriveItemIdentifier`, `NameDisambiguator`, `ItemMapping`, `ChangeApplication`, `EnumerationAnchor`, `DeltaLoop`                    |
| Enumerators      | `apps/macos/Sources/AppCore/Enumeration/Enumerators/` — `DriveEnumerator`, `RootEnumerator`, `FolderEnumerator`, `TrashEnumerator`, `WorkingSetEnumerator`, `EnumeratorFactory` |
| Schema           | `apps/macos/Sources/SyncStore/Migrations.swift`, `EnumerationModels.swift`, and the read/write members on `StoreReading` / `ExtensionStoring`                                   |
| Extension        | `apps/macos/Sources/FileProviderExtension/FileProviderExtension.swift` — `enumerator(for:request:)` only                                                                        |

The enumerators live in `AppCore` rather than in `Sources/FileProviderExtension/Enumerators/` as
the plan sketched, so `swift test` drives the real `NSFileProviderEnumerator` implementations
against a recording Drive client and a temp store. The Xcode extension target already links
`AppCore`, so nothing moved outside the signed build.

### Acceptance criteria

| AC                               | State       | Where                                                                                                                                                                                                                                                      |
| -------------------------------- | ----------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| AC1 root layout                  | met         | `EnumeratorTests.testRootYieldsMyDriveBothSharedDrivesAndTrashAndNoBlobFile`                                                                                                                                                                               |
| AC2 paging + page size           | met         | `EnumeratorTests` — 5,000 children, plus the no-suggestion and over-maximum cases                                                                                                                                                                          |
| AC3 rename/move field stability  | met         | `EnumeratorTests` (two tests, on the emitted item)                                                                                                                                                                                                         |
| AC4 change reflected + signalled | **partial** | the repeatable half runs 20×: `DeltaLoopTests.testEveryRunPicksUpAChangeWithinTheTickItAppearsIn`. The wall-clock bound is not asserted — the loop's sleep is injected so no elapsed time exists to exceed — and the live-Drive soak stays a release check |
| AC5 rejected token → `-1002`     | met         | `EnumeratorTests` + `DeltaLoopTests`                                                                                                                                                                                                                       |
| AC6 memory curve                 | **partial** | measured, bound not met, numbers and reason in `MemoryCurveTests` and `docs/TESTING.md`                                                                                                                                                                    |
| AC7 one signal, working set only | met         | `DeltaLoopTests` — positive, plus a structural negative over `SyncSignalling`'s surface                                                                                                                                                                    |
| AC8 working-set delivery         | met         | `EnumeratorTests`                                                                                                                                                                                                                                          |
| AC9 case disambiguation          | met         | `EnumeratorTests` (second machine) + `EnumerationValueTests`                                                                                                                                                                                               |
| AC10 backoff                     | met         | `DeltaLoopTests.testRateLimitingBacksOffOnGooglesFormulaAndReportsNoFault`                                                                                                                                                                                 |
| AC11 kill and resume             | met         | `DeltaLoopTests`                                                                                                                                                                                                                                           |
| AC12 trash vs delete             | met         | `DeltaLoopTests` (rows) + `EnumeratorTests` (observer callbacks)                                                                                                                                                                                           |
| AC13 ≤ 500 bytes                 | met         | `EnumerationValueTests` + `EnumeratorTests` on the bytes handed to the observer                                                                                                                                                                            |
| AC14 discriminator table         | met         | `DeltaLoopTests.testOnlyABodyNamingThePageTokenDiscardsIt` (9 cases)                                                                                                                                                                                       |
| AC15 offline                     | met         | `DeltaLoopTests`                                                                                                                                                                                                                                           |
| AC16 interval                    | met         | `DeltaLoopTests`                                                                                                                                                                                                                                           |
| AC17 canonical parent            | met         | `EnumeratorTests` (3 fresh stores)                                                                                                                                                                                                                         |
| AC18 rename version split        | met         | `EnumeratorTests`                                                                                                                                                                                                                                          |

### Decisions taken during the build

- **Google's backoff formula, not SCR-0002's.** Clause 23 pins `min(2^n + random_ms, 64)`; the
  OAuth path uses full jitter, where a delay may legally go _down_. Reusing `Backoff` would have
  failed AC10 on its first sample, so `DriveBackoff` is separate and says why.
- **`enumerateChanges` needs stored history.** The anchor is a generation key, so "what changed
  since G" cannot be answered from `items` — a permanently deleted file leaves no row. Hence
  `change_journal`, and the uniform expiry rule `anchor.generation < oldestRetainedGeneration`,
  which covers a pruned journal and clause 17's discarded token with one comparison.
- **An enumeration-sourced batch does not journal and does not advance the generation.** Those rows
  are being handed to the system by the very call that writes them, so nothing is behind on them.
  Journaling a first sync would double its write volume and hand the system a fresh anchor per
  page; measured, it also halved what a 100,000-item enumeration holds.
- **Root children are rows.** My Drive and each shared drive are `items` rows under a root
  sentinel, so a shared drive appearing or disappearing travels the same path as a file. Trash is
  appended by the enumerator because it always exists and never changes.
- **The poll interval is written by the extension role.** `HostStoring` declares `enqueue` and
  `purgeDomain` and nothing else, and AC9 of SCR-0001 holds it there. The half this feature owns —
  that the loop **re-reads** the row every tick — is what clause 22 requires; the host-facing write
  path belongs to the settings surface.
