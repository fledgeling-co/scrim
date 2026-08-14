# SCR-0016 — Reclaiming disk, honestly

**Status:** In Review — built 2026-08-15 (`docs/plans/plan-SCR-0016.md`)
**Surface:** macOS (`apps/macos` — File Provider extension + host) · **Pipeline:** native / device-gated · **Priority:** P1
**Brief:** `docs/features-to-triage/consumed/SCR-eviction-free-up-space.md`
**Mocks:** `design/mocks/html/state-partial-eviction.html`, `state-disk-full.html`, `menubar-storage.html`, `settings-offline.html`
**Depends on:** SCR-0001 (durable shared store), SCR-0004 (domain), SCR-0008 (menu bar + XPC control plane + storage panel), SCR-0010 (context-menu declaration and predicates), **SCR-0019 (the pin set and content policy)** — *not* SCR-0015, which is a measurement spike whose clause 22 states its code is not promoted into the shipping feature; that mis-attribution is why nothing owned the pin set until SCR-0019 was allocated on 2026-08-15

> **Review lane (2026-08-15).** The in-workflow review agent for this spec died on gateway exhaustion, so the
> adversarial pass ran **out-of-family** via grok-4.6 (`docs/reviews/review-SCR-0016.md`) rather than the
> fleet's designated codex `gpt-5.6-sol` lane, which is rate-limited until 2026-08-20. Recorded as a
> substitution. Findings were worked through and are reflected in clauses 9, 13, 14 and AC2, AC5, AC9, AC10,
> AC12; two findings were refuted rather than applied.

## Summary

The eviction engine and everything it has to admit. `evictItem` on a directory recurses natively, but it
**stops at the first child it cannot evict and may already have evicted others** — so the unit of work is a
run that produces a count and a named blocker list, never a boolean. This spec owns: the run engine and its
re-drive loop, the failure taxonomy and its user-facing wording, the two entry points (Finder custom
action, menu-bar storage panel), the explanation shown when macOS evicts on its own, and the optional cache
ceiling. It **depends on** — and does not implement — the honest `isUploaded` reporting that keeps macOS's
purgeable-space accounting correct; that lives at the item-construction site (clause 13, R3).

## Context & evidence

- **Recursive and partial, both from Apple.** `evictItem(identifier:)` on a directory "recursively evicts the
  directory's content"; and "If the system encounters a nonevictable child, eviction stops immediately… The
  system may have evicted other materialized items, based on the traversal order" — `claude-local.md` §2.3,
  quoting the `NSFileProviderManager.evictItem` reference. The conclusion drawn from it — "Your 'Free Up
  Space' UI must report partial success, not a boolean" — is `claude-local.md`'s own recommendation in that
  section, **not** Apple's wording. Clauses 3 and 5 rest on Apple's partial-failure semantics quoted above;
  the corpus sentence is corroboration, not the citation.
- **The taxonomy is documented, not invented.** `claude-local.md` §2.3 gives the table verbatim:
  `NSFileWriteNoPermissionError` (item has local changes), `unsyncedEdits` (non-uploaded changes),
  `nonEvictable` (user marked item non-evictable), `nonEvictableChildren` (descendant blocked it; **offenders
  listed in `underlyingErrors`**), `EBUSY` (open file descriptors), `EMLINK` (too many hardlinks).
- **Never delete from the storage path.** `openai-gpt56.md`: "Evict through `NSFileProviderManager.evictItem(identifier:)`,
  never by deleting files from the File Provider storage path… the system also avoids converting materialized
  items to dataless state if they have pending unsynchronized changes."
- **Automatic eviction is not ours.** `claude-local.md` §2.3, quoting WWDC21 10182: "The system will evict local
  files automatically and without involving your file provider extension when there is an urgent need for disk
  space… The system will evict the minimum set of least recently used files necessary." And the governing rule:
  **"The system will only evict a file that you report as uploaded so that it can be downloaded again."**
  Reporting `isUploaded` dishonestly silently breaks purgeable-space accounting.
- **Pinned means non-evictable.** `.downloadEagerlyAndKeepDownloaded` (macOS 13+) is the per-item content policy
  (`claude-local.md` §2.2 primitives table; `openai-gpt56.md` recommends it for pinned items and `downloadLazily`
  for ordinary cloud-only content). **SCR-0019** owns setting it; this spec depends on it. (An earlier draft said SCR-0015, which is a spike and ships nothing.)
- **A custom action cannot show a result.** `claude-local.md` §3.3: `NSFileProviderCustomAction.performAction`
  is the fire-and-forget lane — "your extension performs the action without presenting any additional UI
  elements". So the run's outcome has to reach the host to be shown at all.
- **`SYNTHESIS.md`** ("Asymmetry worth building the product around"): eviction is natively recursive, download is
  not; the system can empty a tree in one call and cannot fill one. `DESIGN.md` turns that into a UI rule —
  Free Up Space and Keep Offline "are not siblings and must never be styled as a pair."
- **`DESIGN.md` writing rules bind the copy here directly:** "Three of the four failure classes are not faults.
  Rate limiting, automatic eviction and offline are normal operation." Automatic eviction is explained, never
  alarmed. Copy is about Drive and this Mac, never the sync engine.
- **The cache ceiling has no OS equivalent.** macOS evicts only under *urgent* disk need (WWDC21, above); there
  is no system knob for "keep this domain under 10 GB". `settings-offline.html` ships that control, so it can
  only be enforced by us. This resolves the brief's open question — see clauses 15–17 and Q1.

## Requirements

1. All space reclamation shall go through `NSFileProviderManager.evictItem(identifier:completionHandler:)`. No
   code path may unlink, truncate or otherwise modify a file under the domain's storage location to free space.
2. The eviction engine shall live in the File Provider extension and be the single owner of eviction for a
   domain. The host requests runs by enqueueing a `commands` row (SCR-0001), which is the host→extension
   mechanism SCR-0008 already owns — **there is no XPC control plane and this spec must not assume one**.
   SCR-0008's `NSFileProviderServicing` pair runs caller→extension, and SCR-0010 clause 21 records that the
   host has no other channel into the extension; an earlier draft here named an XPC plane that no spec
   defines and no merged code provides. At most one run per domain shall be in
   flight; a request whose targets overlap a running run coalesces into it rather than starting a second.
3. A run shall produce an `EvictionRun` record — `targets`, `bytesConsidered`, `bytesFreed`, `itemsEvicted`,
   `blockers[]`, `startedAt`, `completedAt`, `terminationReason` — persisted to the shared store (SCR-0001). No
   API in this feature returns a success/failure boolean to any caller or surface.
4. Each blocker shall carry `itemIdentifier`, the item's Finder display name, a `reason` drawn from the closed
   taxonomy in clause 5, and `isRetryable`. Blockers are identified per item; a `nonEvictableChildren` failure
   shall be unwrapped via its `underlyingErrors` and recorded as one blocker per offending descendant, never as
   a single blocker naming the parent.

   **Two properties of `underlyingErrors` shape the implementation and were missing here.** First, each
   underlying error identifies its offender by **`NSURLErrorKey` — a URL, not an item identifier** — so
   unwrapping requires a translation step through `NSFileProviderManager`'s
   `getIdentifierForUserVisibleFile(at:)`, and R6's fallback belongs at that step: a URL that will not
   translate still yields a blocker, named by its last path component. Second, the list is documented as
   **capped to an implementation-defined number**, so it is a sample of the offenders and not the set of them.
   That is why clause 7's re-drive is not merely an optimisation — it is the only way a blocker past the cap is
   ever seen, and a report that treated one unwrap as complete would state a blocker count it cannot know.
5. The taxonomy shall map exactly as follows, each to distinct user-facing wording:

   | Error | Reason code | Wording | Retryable |
   |---|---|---|---|
   | `unsyncedEdits` | `notUploaded` | "not uploaded yet" | yes |
   | `NSFileWriteNoPermissionError` | `localChanges` | "has changes not saved to Drive" | yes |
   | `nonEvictable` | `keptOffline` | "kept offline" | no (needs unpin) |
   | `EBUSY` | `openElsewhere` | "open in another app" | yes |
   | `EMLINK` | `hardLinked` | "linked from elsewhere on this Mac" | no |
   | any other | `unknown` | "could not be removed" | yes |

   `nonEvictableChildren` is not a reason code — it is unwrapped per clause 4.
6. An unrecognised error code shall map to `unknown`, still name the item, and record the raw domain and code in
   the diagnostics record (clause 20). It shall never be dropped or collapsed into another reason.
7. Because a single `evictItem` call stops at the first blocker, a run shall re-drive: on a blocking failure it
   collects the offending identifiers, then re-issues eviction across the remaining materialized descendants of
   the targets excluding those offenders' subtrees, repeating until a pass evicts nothing further or a bounded
   cap is reached. The cap shall be configurable with defaults of 8 passes and 50,000 items examined, and
   hitting it shall set `terminationReason = .capped` rather than reporting completion.
8. `bytesConsidered` shall be the materialized byte total under the targets at run start;
   `bytesFreed` shall be the sum of recorded materialized sizes of the items the system confirmed evicted.
   Neither may be derived from a free-disk-space delta, which moves for unrelated reasons.
9. The extension's `performAction` handler for the Free Up Space action identifier shall start a run and return
   immediately without presenting UI. Its protocol-mandated `(Error?)` completion reports only whether the run
   was *started* — it shall never encode the run's outcome, which reaches the user by another route: on
   completion the handler writes the `EvictionRun` to the shared store and posts a Darwin notification, and the
   host presents it. (SCR-0010 owns the action's `Info.plist` declaration and activation predicate; this spec
   owns the handler.)
10. The menu-bar storage panel's "Free up space…" shall invoke the same engine with the domain root as target
    and present the same result surface. No second implementation of eviction may exist in the host.
11. Invoking Free Up Space on an item that is in the pin set shall first clear the pin for that subtree via
    SCR-0015's pin API, then evict — because leaving the pin in place makes every descendant a `nonEvictable`
    blocker and the report meaningless. The result surface shall state that the folder is no longer kept offline.
12. No pinned item shall be a target of automatic or proactive eviction. Pinned items carry
    `.downloadEagerlyAndKeepDownloaded` (SCR-0015); the cache-ceiling loop (clause 16) shall exclude them by
    construction, not by filtering after the fact.
13. This feature depends on `isUploaded` being reported truthfully on every item — `false` whenever local
    changes exist that have not been accepted by Drive — because the system evicts only what is reported as
    uploaded. The property is set at the item-construction site, which this spec does not own (SCR-0005
    enumeration items, SCR-0007 write path); no code path in *this* feature may report, override or infer
    `isUploaded = true` to make an item eligible for eviction or to enlarge reported purgeable space. The
    requirement that the owning specs report it honestly is escalated to them, not asserted here (R3).
14. When the materialized set shrinks and the shrink is attributable to neither a local eviction run (clauses
    2–10, 16) nor to the sync engine — a remote delete, trash or move applied by SCR-0005's delta loop, or a
    local user delete through SCR-0007 — the shrink shall be attributed to the system evicting under disk
    pressure, and the host shall present the automatic-eviction explanation: bytes freed, that macOS did it
    because the Mac was low on space, that the files are still in Drive and download again on open, and that
    kept-offline folders were not touched. Attribution requires that the sync engine's own removals are
    excluded first; a shrink that cannot be excluded and cannot be attributed shall be recorded in diagnostics
    (clause 20) and not presented. It shall be presented as normal operation: not an error, and the eviction
    path shall emit no error-classification record (SCR-0018) and no decoration change (SCR-0009).
15. The cache ceiling shall default to "Let macOS manage it", under which Scrim performs no proactive eviction
    whatsoever.
16. When a ceiling is set, an enforcement pass shall evict least-recently-used non-pinned materialized items
    through the clause 1–8 engine until local materialized bytes are under the ceiling. Recency comes from the
    access/materialization timestamps Scrim records in its own store (SCR-0001) — the system exposes no LRU
    ordering. The pass shall run no more often than every 5 minutes and shall never target an item with
    unuploaded changes.
17. If pinned bytes alone exceed the ceiling, the pass shall evict nothing and shall report that state to the
    user, rather than evicting cached items pointlessly or failing silently.
18. The partial-result surface shall follow `state-partial-eviction.html`: a headline of bytes freed against
    bytes considered, a subhead counting the items left alone, one row per blocker with its name and its
    mono-styled state string, and one explanatory line about what would be lost and when to retry.
19. All copy in this feature shall follow `DESIGN.md`: about the user's Drive and this Mac rather than our sync
    engine; blockers described as things the system protected, not as user faults; buttons naming the outcome.
20. Every run shall append a diagnostics record — targets, pass count, items evicted, bytes freed, per-blocker
    reason codes, termination reason — to the diagnostics log surfaced by `menubar-diagnostics.html`.

## Acceptance criteria

- **AC1** — Unit, over a fake evictor: given a tree where the evictor fails on item C with `nonEvictableChildren`
  carrying `underlyingErrors` for C1 and C2, the run reports exactly two blockers (C1, C2), not one for C, and
  `itemsEvicted` includes every sibling the fake evicted before failing.
- **AC2** — Unit: a table over the five named error codes in clause 5, plus one error code outside that set,
  asserts a distinct reason code, distinct wording and the correct `isRetryable` for each of the six cases, and
  that the out-of-set case maps to `unknown` while preserving the raw error domain/code. A seventh case feeds
  `nonEvictableChildren` directly and asserts it never appears as a `reason` on any blocker (it is unwrapped
  per clause 4, covered by AC1).
- **AC3** — Unit: given an evictor that blocks on one new item per pass, the run terminates at the configured
  pass cap with `terminationReason == .capped`, and every item evicted before the cap is counted.
- **AC4** — Unit: `bytesFreed` equals the summed recorded size of confirmed-evicted items and is unaffected when
  the test harness perturbs reported free disk space. `bytesConsidered` is fixed at run start.
- **AC5** — Unit, over the eviction module's own API surface (the run engine and the XPC control-plane methods
  it exposes; not the `NSFileProviderCustomAction.performAction` conformance, whose signature Apple fixes): no
  public entry point has a `Bool` return or a `Result<Void, Error>` completion, and every one yields an
  `EvictionRun`. Assertable as a signature test. Separately, the `performAction` handler is asserted to pass its
  `(Error?)` completion only a start failure or `nil` — never a value derived from the run's blockers, counts or
  termination reason (clause 9).
- **AC6** — Unit: a second run request overlapping an in-flight run returns the in-flight run's handle and the
  fake evictor records exactly one traversal.
- **AC7** — Unit: with a ceiling set and a fixture where pinned bytes exceed it, the enforcement pass issues zero
  `evictItem` calls and emits the pinned-exceeds-ceiling state. With pinned bytes under it, the pass evicts in
  ascending last-access order and stops on the first pass that brings totals under the ceiling.
- **AC8** — Unit: with the ceiling at its default, no enforcement pass issues any `evictItem` call regardless of
  materialized bytes.
- **AC9** — Two gates for clause 1, neither of which asks a grep to resolve a path argument. (a) Unit: the run
  engine is driven against a filesystem shim that fails the test if `removeItem`, `unlink`, `truncate` or
  `ftruncate` is invoked at all during a run, on any path; the only reclamation call the engine may make is
  `evictItem`. (b) Source-level: a grep gate over the eviction module's own source files asserts those four
  symbols do not appear in them. The gate is deliberately scoped to that module — those APIs stay legitimate
  elsewhere in `apps/macos` for user-initiated delete, temporary files and domain teardown.
- **AC10** — Integration on a live domain: materialize a folder containing one file held open by another process
  and one file modified locally whose upload has not been accepted by Drive, invoke Free Up Space from the Finder
  menu, and assert the host presents a partial result naming exactly those two items and no others — which the
  re-drive loop (clause 7) is what makes possible from a single invoke. The open file's blocker reason is
  `openElsewhere`. The modified file's blocker reason is whichever of `notUploaded` / `localChanges` clause 5
  maps the error the system actually raised to (`unsyncedEdits` / `NSFileWriteNoPermissionError`); the assertion
  is that the mapping held, since Q3 is open on which one a modified descendant produces. Also assert the
  remaining descendants are **not materialized** — read from `enumeratorForMaterializedItems`, never from
  `isDownloaded`, which a replicated extension ignores and which therefore reports the same value whether the
  eviction worked or not — and that Finder was not relaunched.
- **AC11** — Integration: pin a folder, then invoke Free Up Space on it; the pin is cleared, the subtree evicts,
  and the result states the folder is no longer kept offline.
- **AC12** — Two parts, because filling the boot volume does not deterministically evict *this* domain (macOS
  reclaims the minimum LRU set across every purgeable source, which may be none of ours). (a) Automated, host
  test over a synthesized shrink: present the observer with a materialized-set shrink that is attributable to
  no eviction run and to no sync-engine removal, and assert the automatic-eviction explanation is produced with
  the bytes freed and the four required statements (clause 14); that the same observer, fed a shrink caused by a
  remote delete and one caused by a local delete, produces no explanation; that pinned roots are excluded from
  the freed set; and that the run emits no error-classification record and no decoration change. (b) Manual,
  recorded once against a real low-disk Mac: pinned roots are **still materialized** after a system
  eviction — established from `enumeratorForMaterializedItems`, not from `isDownloaded`, which is ignored on a
  replicated extension and would report the same value whether the pin held or not — and the surface the user
  sees is the explanation, not an error. (b) is a measured check with a
  written result, not an automated gate — R5.

## Out of scope

- Declaring the context-menu actions, their identifiers and their activation predicates (SCR-0010).
- The pin set, `contentPolicy` assignment and recursive download (**SCR-0019**; SCR-0015 only measures which arm to build).
- The storage panel's own layout and the Drive-quota half of it (SCR-0008).
- The Settings → Offline controls as UI; this spec owns only the ceiling's enforcement semantics.
- Error classification, `signalErrorResolved` and the attention list (SCR-0018) — eviction blockers are
  deliberately not routed there.
- Badges (SCR-0009). No decoration is added or changed by this feature.
- Anything depending on `NSFileProviderNamespacePolicy`, which does not exist in the shipping SDK.

## Assumptions

- **A1** — Google Workspace items (Docs/Sheets/Slides) hold no evictable local bytes; they are excluded from
  `bytesConsidered` and are never blockers. If their shortcut representation (SCR-0011) does materialize bytes,
  they are treated as ordinary small files with no other change.
- **A2** — `nonEvictable` in our domain arises only from our own pin policy, since we are the only writer of
  `contentPolicy`. Clause 5's "kept offline" wording depends on that.
- **A3** — Enumerating materialized items to compute `bytesConsidered` and to drive re-passes is affordable at
  the sizes involved, via `enumeratorForMaterializedItems` plus our own store. Enumeration throughput at 100k+
  items is a known corpus gap (`SYNTHESIS.md`, "What nobody knows").
- **A4** — Darwin notification + shared store (SCR-0008's fan-out) is a sufficient channel for handing a run
  result from extension to host; no new IPC mechanism is introduced here.
- **A5** — The host may be quit when a Finder-initiated run completes. The run record persists, and the result
  surface is shown at next launch if it is still the most recent run.
- **A6** — `evictItem` reports success per call, not per descendant; confirmed-evicted items are determined by
  re-reading materialization state after each pass rather than from the call's own return.

## Decisions (formerly open questions)

Settled 2026-08-15 (`docs/reviews/decisions-SCR-0016.md`). Two were framed wrongly and are answered
as asked *and* as meant.

- **The `settings-offline.html` hint.** Do not block planning on it; clauses 15–17 stand. The hint is
  a lie **if** it implies macOS enforces the cap, and the rewrite belongs to the Settings surface's
  own spec when that is written — not here. Recorded so it is not lost: a claim that the OS enforces
  something it does not is the class of copy `DESIGN.md` exists to prevent.
- **System signal or polled delta?** The question is a false either/or. **The system posts a signal;
  this feature then enumerates the materialized-set delta from its last saved anchor and attributes
  by exclusion.** Do not poll as the primary path, and do not wait on a measurement to choose —
  there is nothing to choose between.
- **How do a directory's eviction failures surface?** The header answers it: a directory fails with
  `nonEvictableChildren`, and the descendants' individual reasons arrive in `underlyingErrors`.
  Clause 4's unwrap stands unchanged. This is what makes "partial success with the specific blockers
  named" implementable rather than aspirational — the blockers are in the error, not something we
  have to go and compute.
- **Do Finder's own interaction alerts fire on eviction?** **No.** `NSFileProviderUserInteractions`'
  action set is closed and does not include an evict action, so nothing of Apple's will warn the user
  — which means the warning is entirely ours to present, and its absence would be silent.
- **Is there a selection-count cap on custom actions?** **No such cap exists in the shipping SDK or
  Apple's current documentation, so do not invent a 10-item one.** Accept the identifier array Finder
  sends. The only bound this feature owns is clause 7's examination cap (50,000 items / 8 levels),
  which is ours and is stated.

## Risks

- **R1** — The re-drive loop (clause 7) is the only reason a run can report *several* blockers and still free
  most of the tree. If measurement shows re-driving is expensive at scale, the fallback is to report the first
  blocker and the true partial byte count — worse UX, but never a false boolean. The cap in clause 7 exists so
  a pathological tree degrades instead of hanging.
- **R2** — Clause 11 removes a pin as a side effect of a menu item. That is the only coherent reading of the
  context-menu mock, but it is destructive to a user commitment. Q4 should settle whether it needs a pre-flight
  alert before this ships.
- **R3** — Dishonest `isUploaded` is a silent, cross-cutting failure: purgeable-space accounting drifts and
  unsynced bytes can be discarded by the system. Clause 13 states the dependency but cannot enforce it — the
  property is set at the item-construction site owned by SCR-0005/SCR-0007, and **neither of those specs
  currently mentions `isUploaded` at all**. Escalated: the honest-reporting requirement and its test belong in
  SCR-0005 (enumeration item construction) with SCR-0007 covering the write path. Until that lands, a regression
  there breaks this feature invisibly and nothing in this spec would catch it.
- **R4** — Proactive ceiling enforcement (clauses 15–17) fights the OS's own policy if it runs too eagerly. The
  default-off posture in clause 15 and the 5-minute floor in clause 16 are the guards; shipping it on by default
  would be the wrong call.
- **R5** — Automatic eviction presented as an error would generate support load for a system working correctly —
  the exact failure `DESIGN.md` names. AC12(a) is the automated guard and needs no disk-pressure fixture; AC12(b)
  is a one-off measured check, because filling a boot volume does not deterministically evict this domain.
- **R6** — Blocker names come from item display names; a `nonEvictableChildren` unwrap that yields identifiers
  for items no longer in our store would surface a raw identifier to the user. Clause 4 needs a fallback the
  planner should define.

## Progress — built 2026-08-15

### Before this merges: the migration number

This branch's migration is **`registerV8`**. It was authored against v7, which SCR-0019 took while
this was in flight — the fifth item in this fleet to write "the next migration" against a number
that was free when it started. If anything else lands first, this becomes v9: renumber
`registerV8`, `SchemaVersion.head`, the three frozen vocabularies below it and
`MigrationTests`' head-schema table list, together. Two migrations sharing an identifier is a
corrupt sequence, not a merge nuisance.

Its vocabularies (`v8EvictionReasons`, `v8EvictionTerminationReasons`, `v8EvictionTriggers`) are
**frozen literals**, never `EvictionReason.allCases`. `EvictionVocabularyTests` asserts each list
still agrees with its enum, so a seventh reason needs either a v9 or a failing test — which is the
difference between a frozen literal and a stale one.

Two existing tests were corrected rather than weakened by this change.
`DomainPurgeTests.seed` now writes an eviction run and a blocker, because its own precondition is
that every domain-scoped table carries a row before the purge runs and this added two.
`PinMembershipStateTests` now migrates **up to v7 exactly** instead of to head and no longer
asserts `version == SchemaVersion.head`: head moves as later features land, and that test is about
what v7 does.

### Where it lives

| Layer | Files |
|---|---|
| Schema and row types | `SyncStore/Migrations.swift` (`registerV8`), `SyncStore/EvictionModels.swift`, `SyncStore/EvictionStore.swift`, `CommandName.freeUpSpace` |
| Engine | `AppCore/Eviction/` — `EvictionErrorMapper`, `EvictionSeams`, `EvictionEngine`, `CeilingEnforcer`, `AutomaticEvictionAttributor`, `EvictionEntryPoints`, `FileProviderEvictionSeams` |
| Surfaces | `AppUI/Eviction/EvictionCopy.swift`, `AppUI/Eviction/EvictionResultView.swift`, the storage panel's one control in `AppUI/MenuBar/StorageSection.swift` |
| Wiring | `FileProviderExtension.handlers(for:domain:)` — the `freeUpSpace` case now reaches the engine |

`EvictionReason` lives in `SyncStore` rather than in `AppCore/Eviction` as the plan's file table
had it, for the reason `PinMembershipState` does: the value round-trips through SQLite and is read
by both processes, and an enum declared above the store would need a second spelling in a column
vocabulary that could then disagree with it. The taxonomy carries a *wording key*; the words are in
`AppUI`, so no user-facing English lives in the engine.

### Acceptance criteria

| Criterion | State | Where |
|---|---|---|
| AC1 directory failure names its descendants | met | `EvictionErrorMapperTests` (the unwrap) and `EvictionEngineTests` (siblings counted from the closing enumeration, not the call log) |
| AC2 the six-case table, distinct | met | `EvictionErrorMapperTests` — six cases plus pairwise distinctness over reason codes and wording keys; raw domain/code preserved |
| AC3 the pass cap | met | `EvictionEngineTests` — a nested chain revealing one new blocker per pass caps at 4; the control with nothing blocking completes in fewer. The item cap has its own test and control |
| AC4 bytes from the diff | met | `EvictionEngineTests` — free disk space perturbed mid-run, and `bytesConsidered` fixed at start |
| AC5 no boolean surface | met | `EvictionSurfaceShapeTests` (signatures, and no stored verdict on the record) and `EvictionEntryPointTests` (the `(Error?)` completion carries `nil` over a run that produced a blocker and a shortfall) |
| AC6 overlapping requests coalesce | met | `EvictionEngineTests` — same run id, one traversal, one row |
| AC7 the ceiling both ways | met | `CeilingEnforcerTests` — pinned-over ⇒ zero calls off a recorder that does record; pinned-under ⇒ LRU order, stopping under the ceiling |
| AC8 the default evicts nothing | met | `CeilingEnforcerTests` — with the positive control that the same double records when a ceiling is set |
| AC9 nothing but `evictItem` | met, **strengthened** | `EvictionSafetyGateTests` — a real-file survival test in place of the shim (a shim only catches calls that go through it), plus the module-scoped source scan matching the four APIs as *calls* |
| AC10 a Finder invoke names exactly two blockers | **[device] unrun** | `EvictionDeviceLaneTests` — and its `isDownloaded == false` clause is replaced by `enumeratorForMaterializedItems`, which is the only signal a replicated extension has |
| AC11 pinned target: clear then evict | **[device] unrun** | `EvictionDeviceLaneTests`; the ordering itself is asserted off one shared log in `EvictionEngineTests` |
| AC12(a) attribution by exclusion | met | `AutomaticEvictionAttributorTests` — the report, **and the two zeros**, and no error row (with a control that the error table does record) |
| AC12(b) pinned roots survive a system eviction | **[device] unrun** | `EvictionDeviceLaneTests` — a measured check with a written result, not a gate (R5) |

### Where the build diverges from the spec or the plan, and why

- **AC9(a) is a survival test, not the shim the criterion describes.** A shim catches only calls
  routed through it; an engine reaching `FileManager.default` directly would satisfy it while
  deleting a user's files. The engine is run against a directory of real files and every file and
  byte length is asserted present afterwards, which fails on a removal by any route. The source
  scan is the second gate.
- **AC9(b) matches calls, not substrings.** The substring form failed on the engine's own
  `scopeTruncated` flag. A rule that has to be exempted stops being read, so the pattern names the
  call shape — which is what clause 1 forbids. The residual gap (a function reference taken without
  calling it) is what the survival test closes.
- **Clause 7 gained a third way to report `.capped`.** A scope the item cap cut short is capped
  *before a pass runs*: a run that reported completion over a tree it never finished enumerating
  would be stating a `bytesConsidered` it cannot support.
- **The Finder action does not wire a pin clearer.** Assembling SCR-0019's `PinEngine` needs the
  Drive client and the pre-flight sizing, and the handler runs on a selection that may not be
  pinned at all. A pinned target reached from Finder therefore reports its descendants as
  `keptOffline` blockers — the honest report rather than a silent unpin. Clause 11's ordering is
  implemented and tested in the engine (`PinClearing`); what is not yet wired is the composition,
  and AC11 is the device criterion that would catch it.
- **The engine reconciles `items.is_materialized` after a run.** Those columns cache state macOS
  owns (SCR-0001 R5) and this run just moved it; leaving them would make the storage panel's byte
  figures and the next run's `bytesConsidered` read off rows this run invalidated.
- **`items` gained `last_access_at` and `last_materialized_at`, and neither is on the `Item`
  model.** Clause 16's LRU had nothing to sort on. They are written by `setLocalState` (on the
  transition *into* materialized) and by a narrow `recordItemAccess`; keeping them off the model
  means an ordinary `upsertItems` cannot clobber them and the fixture stays a fixture.

### What a reviewer should not read as covered

A green suite here is not evidence that the marketed row is true. Every assertion above runs
against fakes: which error macOS raises for a locally modified descendant, whether the offender
URLs translate through `getIdentifierForUserVisibleFileAtURL:`, how many offenders one error names,
and whether `waitForStabilization` settles the system without the testing-mode entitlement are all
unmeasured. R3 is also still open and this feature cannot close it — clause 13's honest `isUploaded`
is set in SCR-0005 and SCR-0007, and the source scan here proves only that *we* never write it.
