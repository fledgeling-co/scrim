# spec-SCR-0005 — Listing Drive and tracking changes

**Status:** Triaged — ready to plan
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
store, followed by `signalEnumerator` on exactly the containers that changed. Under clause 14's
single-change-log form, Drive's `startPageToken` **is** the File Provider `syncAnchor`,
serialised; under the per-drive form the anchor is a fixed-width shared-store generation key
that resolves to the N tokens, because N serialised tokens would breach the 500-byte cap
(clauses 12 and 18). Nothing here downloads file bytes; this feature moves metadata only.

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
   subset (`openai-gpt56.md` §1.5) for every item, Workspace-native included.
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

12. `currentSyncAnchor` returns the persisted page token for that domain serialised to
    `Data`, or `nil` before any token is obtained.
13. First run calls `changes.getStartPageToken` and persists it transactionally before any
    enumeration result is reported.
14. The delta loop is `changes.list(pageToken, pageSize ≤ 1000, supportsAllDrives: true,
    includeItemsFromAllDrives: true, includeRemoved: true)` → apply each change to the store
    → follow `nextPageToken` → persist `newStartPageToken` atomically when it appears
    (`openai-gpt56.md` §1.11; `claude-local.md` §5.2). This is the **single-change-log** form
    and it presumes OQ3 resolves that way. If shared drives carry separate change logs, this
    becomes one `changes.list` per `driveId` and clause 18 stores N tokens; the two forms are
    alternatives, not both.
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
    or `404` whose error body names the page token as invalid. `401`, `403`, `408`, `429`,
    every `5xx`, and every transport-level failure are transient: they retry under clause 23
    and leave the stored token untouched.
18. Page tokens are stored in the shared SQLite (SCR-0001), never in process memory alone, one
    row per change log — `(domain)` under clause 14's single-log form, `(domain, drive)` under
    the per-drive form. Whichever holds, the anchor handed to the system must stay ≤ 500 bytes,
    so an N-token design serialises a shared-store generation key into the anchor rather than
    the tokens themselves.

**Signalling**

19. After a delta batch, `signalEnumerator(for:)` is called once per distinct affected parent
    container, then once for `.workingSet` when an affected item is a member. Unaffected
    containers are never signalled.
20. The working set contains every materialized item; membership carries a reason so an item is
    removed only when no reason remains (`openai-gpt56.md` §1.4). This feature emits
    `materialized`, `pinned`, `pending_upload` and `conflict`; the source's vocabulary also
    includes `favorite` and `recent`, which are deliberately not populated here because no
    feature in this release writes them — the column accepts them so SCR-0015 can.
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

- **AC1** *(blocked on A1/OQ4)* Root enumeration of an account with two shared drives yields
  exactly four children: My Drive, both shared drives, Trash. Not assertable until SCR-0004
  settles the root layout; until then this is a statement of intent, not a gate.
- **AC2** A 5,000-child folder issues more than one `files.list`. Each request's `pageSize`
  equals the observer's suggested size when one is offered and 200 when none is, is never
  above 1,000, and the value used is readable from the shared store. Every child appears
  exactly once across the pages.
- **AC3** Renaming a file remotely leaves its identifier unchanged; moving it changes only
  `parentItemIdentifier`.
- **AC4** With the interval at the default 30s and the delta round trip completing normally, a
  change made in the Drive web UI is observable in the extension's store within **45s** and in
  Finder within **60s**, measured over 20 trials with no trial exceeding the bound. The
  wall-clock numbers are the gate; "one poll interval plus a round trip" is not assertable on
  its own because the round trip has no budget.
- **AC5** With a token forced invalid by a `400` naming the page token, `enumerateChanges`
  completes with error code `-1002` in the `NSFileProviderErrorDomain`, a fresh token is
  obtained, and the container re-enumerates to the same item set with no duplicate or orphaned
  rows. The assertion is on the code's value and the call site: `.pageExpired` and
  `.syncAnchorExpired` are the same value and cannot be told apart by name.
- **AC6** *(two-phase; no absolute target exists — OQ5)* Phase one records extension resident
  memory (`footprint`) across a synthetic 100,000-item enumeration and commits the trace as the
  baseline. Phase two is the standing gate: resident memory at 100k items is within 15% of the
  recorded baseline, and within 15% of the same measurement at 10k items, so the curve is flat
  in item count rather than merely bounded. Until phase one runs, AC6 cannot pass or fail.
- **AC7** After a delta batch touching two folders, `signalEnumerator` is called for exactly
  those two identifiers plus `.workingSet`, and no others.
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
- **AC14** Each of `401`, `403`, `429`, `500` and a dropped connection during `changes.list`
  leaves the stored page token byte-identical and produces no `syncAnchorExpired`; only a `400`
  naming the token discards it. Guards the anchor-loss cascade named in Risks.
- **AC15** Dropping the network mid-poll suspends the loop, restoring it resumes polling within
  one interval, and the stored token is byte-identical across the outage.
- **AC16** Changing the interval setting while the extension is running changes the next poll
  gap without the extension being restarted.
- **AC17** A file with two parents enumerates under the lowest-sorting parent id, and repeated
  enumerations — including after an extension relaunch — place it under the same parent every
  time. Guards the multi-parent oscillation named in Risks.
- **AC18** Renaming a file remotely changes `metadataVersion` and leaves `contentVersion`
  byte-identical, and the system does not re-fetch the file's contents. Guards clause 5's
  divergence from `openai-gpt56.md`'s mapping.

## Out of scope

Content fetch, thumbnails and exports (SCR-0006, SCR-0011, SCR-0012); local writes, uploads and
write-side conflicts (SCR-0007, SCR-0017); pinning, recursive offline and eviction (SCR-0015,
SCR-0016); domain registration (SCR-0004) and OAuth (SCR-0002); the shared SQLite schema and its
concurrency discipline (SCR-0001) — this feature names the rows it needs but does not settle
WAL-vs-XPC; Spotlight (SCR-0013); menu-bar and Finder presentation of enumeration state
(SCR-0008, SCR-0009) — this feature writes the rows those surfaces read and does not format
them. Restore and permanent-delete from trash (A3). Symlink representation of a multi-parent
file's non-canonical parents (clause 7). No server-side webhook relay: polling is the shipped
mechanism.

## Assumptions

- **A1** Shared drives are folders inside the account domain, not separate domains — implied by
  the brief's root acceptance. SCR-0004 lists this as open; if it resolves the other way,
  clause 2 changes, and clause 18 changes only if OQ3 also resolves toward per-drive logs.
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

## Open questions

- Does a `startPageToken` ever expire? Undocumented; `perplexity.md` asserts it does not,
  which `SYNTHESIS.md` records as unsupported and from the weakest backend in the panel.
  Clause 17 exists regardless, but the retry cadence after an expiry cannot be tuned without
  an answer.
- What is `changes.list` history retention? If a token can age past it, a long-offline Mac
  needs a full re-enumeration path with a visible duration, not a silent one (`SYNTHESIS.md`).
- **OQ3** Are shared-drive change logs separate from the user change log under
  `includeItemsFromAllDrives: true`? Clauses 14 and 18 are written as a matched pair per
  outcome and cannot both be built; this question picks one. `openai-gpt56.md` §1.11 says only
  to "retain a page-token scope per user or shared-drive change log", which does not settle it.
- **OQ4** Is A1's root layout the shipped one? `design/mocks/html/finder-sidebar-location.html`
  shows folders *and a blob file* at the top level of the domain, which contradicts clause 2's
  "no blob file is emitted at root" and reads as My Drive being the root rather than a child.
  AC1 is blocked on this. Settle with SCR-0004 before the root enumerator is built.
- **OQ5** What enumeration throughput is achievable at 100k+ items? No published macOS File
  Provider benchmark exists (`claude-local.md` §6.3, MISSING_DATA), so AC6's baseline is set
  from a first measurement rather than a target, and AC6 is inert until that run happens.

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
