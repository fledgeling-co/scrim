# spec-SCR-0005 — Listing Drive and tracking changes

**Status:** Triaged — ready to plan
**Surface:** macos · **Pipeline:** native / logic-only · **Priority:** P0
**Brief:** `docs/features-to-triage/consumed/SCR-enumeration-and-sync-anchor.md`
**Depends on:** SCR-0001 (shared store), SCR-0002 (OAuth/token), SCR-0004 (domain lifecycle)

## Summary

The enumeration layer of the File Provider extension: a root enumerator, a per-folder
enumerator, a working-set enumerator and a trash enumerator, all paginated; plus the delta
loop that drives them — Drive's `changes.list` polled on an interval, applied to the shared
store, followed by `signalEnumerator` on exactly the containers that changed. Drive's
`startPageToken` **is** the File Provider `syncAnchor`, serialised. Nothing here downloads
file bytes; this feature moves metadata only.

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
- **Containers.** `.rootContainer`, a Drive folder id, `.workingSet`, `.trashContainer`. The
  working set **must contain all materialized items**, because remote updates must reach local
  materialized copies. Signal the changed parent plus the working set when affected — the
  system tracks a folder only while it has an active enumerator, but always tracks the working
  set (`openai-gpt56.md` §1.4).
- **Polling, not push.** Drive push needs a publicly reachable HTTPS endpoint with a CA-issued
  certificate; a Mac has none (`SYNTHESIS.md`; `claude-local.md` §5.2). At 100 quota units per
  List call against 325,000 units/min/user, polling at 15–60s is quota-trivial per user
  (`claude-local.md` §5.2, §5.3). Interval is user-owned, default 30s
  (`design/mocks/html/settings-sync.html`).
- **Memory.** No documented macOS limit exists for File Provider extensions, and no basis for
  asserting its absence either — the 20 MB figure is developer-reported and iOS-scoped
  (`claude-local.md` §6.3, CONFLICTING_EVIDENCE). Design as though one exists, and profile
  resident pages (`footprint`), not Instruments' allocation view.
- **Identity.** Identifiers derive from the stable Drive file id, never a path or name
  (`openai-gpt56.md` §1.5; `SYNTHESIS.md`).

## Requirements

**Containers and identity**

1. The extension implements four enumerator kinds: root (`.rootContainer`), folder (a Drive
   folder identifier), working set (`.workingSet`) and trash (`.trashContainer`).
2. Root enumeration returns "My Drive", one container per shared drive the account can see,
   and Trash, as distinct child containers. No blob file is emitted at root.
3. Item identifiers are formed as `gdrive:<domainUUID>:<driveId-or-myDrive>:<googleFileId>`
   and are stable for the life of the file (`openai-gpt56.md` §1.5).
4. Rename, move, trash and untrash change item metadata but never the item identifier.
5. `contentVersion` derives from `fileId + version` plus `md5Checksum` where Drive supplies
   one; `metadataVersion` from `fileId + version + name + parents + trashed` plus the
   capabilities subset (`openai-gpt56.md` §1.5). `md5Checksum` is absent for Workspace-native
   files and must not be required.
6. Siblings differing only by case are emitted with deterministically disambiguated
   filenames — File Provider compares names case-insensitively even on case-sensitive
   volumes, and Drive permits both (`claude-local.md` §5.5).
7. A file with multiple parents is emitted under one canonical parent (lowest-sorting parent
   id); the others are not emitted here. Drive `shortcut` items map to `symlinkTargetPath`
   where the target is in-domain (`claude-local.md` §2.4, §5.5; `openai-gpt56.md` §3).

**Pagination**

8. `enumerateItems(for:startingAt:)` returns at most one page per call, with a non-nil
   `NSFileProviderPage` whenever more items remain; the page wraps Drive's `nextPageToken`.
9. Folder enumeration requests `files.list` with `pageSize` matched to the observer's
   `suggestedPageSize`/`suggestedBatchSize`, clamped to Drive's maximum of 1,000.
10. A page token the extension can no longer honour produces
    `NSFileProviderError.pageExpired`, not a partial or empty page.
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
    (`openai-gpt56.md` §1.11; `claude-local.md` §5.2).
15. `enumerateChanges(for:from:)` reports intermediate pages with `moreComing: true` and the
    final page with `moreComing: false`, carrying the anchor built from `newStartPageToken`.
16. Removed and trashed changes report through `didDeleteItems(withIdentifiers:)`; all others
    through `didUpdate(_:)`.
17. A token Drive rejects causes
    `finishEnumeratingWithError(NSFileProviderError.syncAnchorExpired)`, discards the stored
    token and re-obtains one. Item rows survive and are reconciled by the re-enumeration.
18. Page tokens are scoped per `(domain, drive)` and stored in the shared SQLite (SCR-0001),
    never in process memory alone.

**Signalling**

19. After a delta batch, `signalEnumerator(for:)` is called once per distinct affected parent
    container, then once for `.workingSet` when an affected item is a member. Unaffected
    containers are never signalled.
20. The working set contains every materialized item; membership carries a reason
    (`materialized`, `pinned`, `pending_upload`, `conflict`) so an item is removed only when
    no reason remains (`openai-gpt56.md` §1.4).
21. `materializedItemsDidChange` enumerates
    `NSFileProviderManager.enumeratorForMaterializedItems()` from its own saved anchor and
    updates working-set membership (`openai-gpt56.md` §1.4; `claude-local.md` §4.1).

**Polling and quota**

22. The delta loop runs on a user-configurable interval — 15s, 30s, 2min, 10min, default 30s
    (`design/mocks/html/settings-sync.html`) — read from the shared store each tick so a
    change applies without restarting the extension.
23. `403 userRateLimitExceeded` and `429` trigger truncated exponential backoff
    `min(((2^n) + random_ms), maximum_backoff)`, `random_ms ≤ 1000` recalculated per retry,
    `maximum_backoff` 64s (`claude-local.md` §5.3).
24. While backing off, the extension records a rate-limited state and next-attempt time in the
    shared store and reports no error to the system or the user — this is normal operation
    during a large first sync (`DESIGN.md`; `design/mocks/html/state-rate-limited.html`).
25. Network unreachability suspends the poll loop and resumes on reachability without
    invalidating the stored token.

**Progress and copy**

26. Initial enumeration publishes enumerated/estimated item counts to the shared store for the
    first-sync surface; the counts are of metadata records and the copy says no file contents
    are downloading (`design/mocks/html/onboarding-first-sync.html`; `DESIGN.md`).
27. Item counts render in the mono stack with tabular figures wherever shown (`DESIGN.md`).

## Acceptance criteria

- **AC1** Root enumeration of an account with two shared drives yields exactly four children:
  My Drive, both shared drives, Trash.
- **AC2** A 5,000-child folder issues more than one `files.list`, each with `pageSize` ≤ the
  suggested size and ≤ 1,000, and returns every child exactly once across pages.
- **AC3** Renaming a file remotely leaves its identifier unchanged; moving it changes only
  `parentItemIdentifier`.
- **AC4** A remote change is visible in Finder within one poll interval plus one delta round
  trip, at the default 30s setting.
- **AC5** With a token forced invalid, `enumerateChanges` completes with `syncAnchorExpired`,
  a fresh token is obtained, and the container re-enumerates to the same item set with no
  duplicate or orphaned rows.
- **AC6** A synthetic 100,000-item enumeration holds extension resident memory (`footprint`)
  within a fixed band — the test asserts a ceiling and the absence of a rising trend.
- **AC7** After a delta batch touching two folders, `signalEnumerator` is called for exactly
  those two identifiers plus `.workingSet`, and no others.
- **AC8** A materialized item's remote content change is delivered through the working-set
  enumerator without the containing folder being browsed.
- **AC9** Drive siblings `Report.pdf` and `report.pdf` both enumerate with distinct filenames
  and identifiers, and no `filenameCollision` is raised.
- **AC10** An injected `429` produces retries at the documented backoff shape and no
  user-visible error state; next-attempt time is readable from the shared store.
- **AC11** Killing the extension mid-delta and relaunching resumes from the last persisted
  token with no change applied twice and none skipped.
- **AC12** A remotely trashed file reports via `didDeleteItems(withIdentifiers:)` in its parent
  and appears under Trash.

## Out of scope

Content fetch, thumbnails and exports (SCR-0006, SCR-0011, SCR-0012); local writes, uploads and
write-side conflicts (SCR-0007, SCR-0017); pinning, recursive offline and eviction (SCR-0015,
SCR-0016); domain registration (SCR-0004) and OAuth (SCR-0002); the shared SQLite schema and its
concurrency discipline (SCR-0001) — this feature names the rows it needs but does not settle
WAL-vs-XPC; Spotlight (SCR-0013); menu-bar and Finder presentation of enumeration state
(SCR-0008, SCR-0009) — this feature writes the rows those surfaces read. No server-side webhook
relay: polling is the shipped mechanism.

## Assumptions

- **A1** Shared drives are folders inside the account domain, not separate domains — implied by
  the brief's root acceptance. SCR-0004 lists this as open; if it resolves the other way,
  clause 2 changes and clause 18 does not.
- **A2** "Shared with me" is not enumerated here. `openai-gpt56.md` §1.4 lists it as a policy
  choice, and the brief names only My Drive, shared drives and trash.
- **A3** Trash is read-only here: it enumerates; restore and permanent-delete are not built.
- **A4** Clause 7's canonical parent is the lowest-sorting parent id. Google's current
  `files.update` reference states multiple parents are no longer supported, so this path serves
  legacy data only (`openai-gpt56.md` §3).
- **A5** `docs/CODING_PRACTICES.md` and `docs/NEW_PROJECT_BEST_PRACTICES.md` are TypeScript and
  web-stack specs; the rules binding here are behavioural — no invented APIs, explicit boundary
  types, no silent rule skips. Swift conventions follow `apps/macos/`.
- **A6** First-sync progress totals come from records enumerated so far plus Drive's page
  structure; the cited research exposes no total-item-count endpoint.

## Open questions

- Does a `startPageToken` ever expire? Undocumented; `perplexity.md` asserts it does not,
  which `SYNTHESIS.md` records as unsupported. Clause 17 exists regardless, but the retry
  cadence after an expiry cannot be tuned without an answer.
- What is `changes.list` history retention? If a token can age past it, a long-offline Mac
  needs a full re-enumeration path with a visible duration, not a silent one (`SYNTHESIS.md`).
- Are shared-drive change logs separate from the user change log under
  `includeItemsFromAllDrives: true`? This decides whether clause 18 stores one token or N.
- Is A1's root layout the shipped one? `design/mocks/html/finder-sidebar-location.html` shows
  folders at the top level of the domain, reading as My Drive being the root rather than a
  child. Settle with SCR-0004 before the root enumerator is built.
- What enumeration throughput is achievable at 100k+ items? No published macOS File Provider
  benchmark exists (`claude-local.md` §6.3, MISSING_DATA), so AC6's ceiling is set from a
  first measurement rather than a target.

## Risks

- **Memory attribution.** An extension OOM surfaces as an unexplained relaunch attributable to
  nothing. Clauses 8–11 and resident-page profiling mitigate it, but with no documented limit
  the ceiling is discovered rather than designed to (`claude-local.md` §6.3).
- **Anchor loss cascades.** Discarding the token on a transient error turns every network blip
  into a full re-enumeration of a 100k-item Drive. Clause 17 must distinguish rejection from
  failure.
- **Over-signalling.** Signalling more containers than changed makes Finder re-enumerate
  aggressively and multiplies `files.list` calls. AC7 is the only regression guard.
- **Multi-parent oscillation.** A non-deterministic canonical parent makes items move between
  folders on successive enumerations (`claude-local.md` §5.5).
- **Poll interval versus project quota.** Per-user quota is ample, but the 1,000,000 units/min
  project ceiling caps roughly 10,000 concurrent one-minute pollers (`claude-local.md` §5.2,
  INFERENCE); at 15s that arrives four times sooner. Installed-base risk, not per-user.
- **Case disambiguation is user-visible.** Whatever clause 6 emits becomes the filename people
  and their tools reference; changing the scheme later renames files under them.
