# SCR-0016 — Reclaiming disk, honestly

**Status:** Ready for Plan
**Surface:** macOS (`apps/macos` — File Provider extension + host) · **Pipeline:** native / device-gated · **Priority:** P1
**Brief:** `docs/features-to-triage/consumed/SCR-eviction-free-up-space.md`
**Mocks:** `design/mocks/html/state-partial-eviction.html`, `state-disk-full.html`, `menubar-storage.html`, `settings-offline.html`
**Depends on:** SCR-0001 (durable shared store), SCR-0004 (domain), SCR-0008 (menu bar + XPC control plane + storage panel), SCR-0010 (context-menu declaration and predicates), SCR-0015 (pin set and content policy)

## Summary

The eviction engine and everything it has to admit. `evictItem` on a directory recurses natively, but it
**stops at the first child it cannot evict and may already have evicted others** — so the unit of work is a
run that produces a count and a named blocker list, never a boolean. This spec owns: the run engine and its
re-drive loop, the six-way failure taxonomy and its user-facing wording, the two entry points (Finder custom
action, menu-bar storage panel), the honest `isUploaded` contract that keeps macOS's purgeable-space
accounting correct, the explanation shown when macOS evicts on its own, and the optional cache ceiling.

## Context & evidence

- **Recursive and partial, both from Apple.** `evictItem(identifier:)` on a directory "recursively evicts the
  directory's content"; and "If the system encounters a nonevictable child, eviction stops immediately… The
  system may have evicted other materialized items, based on the traversal order" — `claude-local.md` §2.3,
  quoting the `NSFileProviderManager.evictItem` reference. Same section: "Your 'Free Up Space' UI must report
  partial success, not a boolean."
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
  for ordinary cloud-only content). SCR-0015 owns setting it; this spec depends on it.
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
   domain. The host requests runs over the XPC control plane (SCR-0008). At most one run per domain shall be in
   flight; a request whose targets overlap a running run coalesces into it rather than starting a second.
3. A run shall produce an `EvictionRun` record — `targets`, `bytesConsidered`, `bytesFreed`, `itemsEvicted`,
   `blockers[]`, `startedAt`, `completedAt`, `terminationReason` — persisted to the shared store (SCR-0001). No
   API in this feature returns a success/failure boolean to any caller or surface.
4. Each blocker shall carry `itemIdentifier`, the item's Finder display name, a `reason` drawn from the closed
   taxonomy in clause 5, and `isRetryable`. Blockers are identified per item; a `nonEvictableChildren` failure
   shall be unwrapped via its `underlyingErrors` and recorded as one blocker per offending descendant, never as
   a single blocker naming the parent.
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
   immediately without presenting UI. On completion it shall write the `EvictionRun` to the shared store and
   post a Darwin notification; the host presents it. (SCR-0010 owns the action's `Info.plist` declaration and
   activation predicate; this spec owns the handler.)
10. The menu-bar storage panel's "Free up space…" shall invoke the same engine with the domain root as target
    and present the same result surface. No second implementation of eviction may exist in the host.
11. Invoking Free Up Space on an item that is in the pin set shall first clear the pin for that subtree via
    SCR-0015's pin API, then evict — because leaving the pin in place makes every descendant a `nonEvictable`
    blocker and the report meaningless. The result surface shall state that the folder is no longer kept offline.
12. No pinned item shall be a target of automatic or proactive eviction. Pinned items carry
    `.downloadEagerlyAndKeepDownloaded` (SCR-0015); the cache-ceiling loop (clause 16) shall exclude them by
    construction, not by filtering after the fact.
13. `isUploaded` shall be reported truthfully on every item: `false` whenever local changes exist that have not
    been accepted by Drive. No code path may report `isUploaded = true` to make an item eligible for eviction or
    to enlarge reported purgeable space.
14. When the materialized set shrinks without an attributable local run — the system evicting under disk
    pressure — the host shall present the automatic-eviction explanation: bytes freed, that macOS did it because
    the Mac was low on space, that the files are still in Drive and download again on open, and that kept-offline
    folders were not touched. It shall be presented as normal operation: not an error, not a badge (SCR-0009),
    and not an entry in the attention list (SCR-0018).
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
- **AC2** — Unit: a table over all six taxonomy rows plus one unrecognised error asserts a distinct reason code,
  distinct wording and the correct `isRetryable` for each, and that `unknown` preserves the raw error domain/code.
- **AC3** — Unit: given an evictor that blocks on one new item per pass, the run terminates at the configured
  pass cap with `terminationReason == .capped`, and every item evicted before the cap is counted.
- **AC4** — Unit: `bytesFreed` equals the summed recorded size of confirmed-evicted items and is unaffected when
  the test harness perturbs reported free disk space. `bytesConsidered` is fixed at run start.
- **AC5** — Unit: no public entry point in the eviction module has a `Bool` return or a `Result<Void, Error>`
  completion; every one yields an `EvictionRun`. Assertable as a signature test over the module's API surface.
- **AC6** — Unit: a second run request overlapping an in-flight run returns the in-flight run's handle and the
  fake evictor records exactly one traversal.
- **AC7** — Unit: with a ceiling set and a fixture where pinned bytes exceed it, the enforcement pass issues zero
  `evictItem` calls and emits the pinned-exceeds-ceiling state. With pinned bytes under it, the pass evicts in
  ascending last-access order and stops on the first pass that brings totals under the ceiling.
- **AC8** — Unit: with the ceiling at its default, no enforcement pass issues any `evictItem` call regardless of
  materialized bytes.
- **AC9** — Source-level: a grep gate over `apps/macos` asserts no `FileManager.removeItem`, `unlink` or
  `truncate` call targets a path under the domain storage location (guards clause 1).
- **AC10** — Integration on a live domain: materialize a folder containing one file open in another process and
  one file with unsaved local edits, invoke Free Up Space from the Finder menu, and assert the host presents a
  partial result naming exactly those two items with `openElsewhere` and `notUploaded`, that the remaining
  descendants report `isDownloaded == false`, and that Finder was not relaunched.
- **AC11** — Integration: pin a folder, then invoke Free Up Space on it; the pin is cleared, the subtree evicts,
  and the result states the folder is no longer kept offline.
- **AC12** — Integration: fill the boot volume to trigger system eviction, and assert the automatic-eviction
  explanation appears, pinned roots remain `isDownloaded == true`, and no error badge or attention entry is
  created.

## Out of scope

- Declaring the context-menu actions, their identifiers and their activation predicates (SCR-0010).
- The pin set, `contentPolicy` assignment and recursive download (SCR-0015).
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

## Open questions

- **Q1** — `settings-offline.html`'s hint reads "macOS removes the least recently used first", which implies the
  OS enforces the cap. It does not — macOS evicts only under urgent disk need. The copy needs correcting to say
  Scrim enforces the ceiling, or the control needs removing. Settle before the Settings surface ships.
- **Q2** — Does the system emit any observable signal when it evicts automatically, or must clause 14 infer it
  from a polled materialized-set delta? The corpus documents the behaviour but no notification. Measure; if
  inference is the only route, define the poll cadence and the attribution window in planning.
- **Q3** — Does `evictItem` on a directory whose descendants include unsynced edits fail with
  `nonEvictableChildren`, or with `unsyncedEdits` at the parent? Clause 4's unwrapping assumes the former.
- **Q4** — Do the Finder pre-flight alerts (`claude-local.md` §3.3, WWDC21) fire on eviction, and should Free Up
  Space on a large pinned tree carry one given clause 11 silently removes a pin? Measure alongside SCR-0015.
- **Q5** — Is there a selection-count cap on custom actions comparable to the 10-item cap Apple's own pinning
  shows (`claude-local.md` §2.2)? Affects multi-select Free Up Space.

## Risks

- **R1** — The re-drive loop (clause 7) is the only reason a run can report *several* blockers and still free
  most of the tree. If measurement shows re-driving is expensive at scale, the fallback is to report the first
  blocker and the true partial byte count — worse UX, but never a false boolean. The cap in clause 7 exists so
  a pathological tree degrades instead of hanging.
- **R2** — Clause 11 removes a pin as a side effect of a menu item. That is the only coherent reading of the
  context-menu mock, but it is destructive to a user commitment. Q4 should settle whether it needs a pre-flight
  alert before this ships.
- **R3** — Dishonest `isUploaded` is a silent, cross-cutting failure: purgeable-space accounting drifts and
  unsynced bytes can be discarded by the system. Clause 13 is enforced nowhere but at the item-construction site
  owned by SCR-0005/SCR-0007, so a regression there breaks this feature invisibly.
- **R4** — Proactive ceiling enforcement (clauses 15–17) fights the OS's own policy if it runs too eagerly. The
  default-off posture in clause 15 and the 5-minute floor in clause 16 are the guards; shipping it on by default
  would be the wrong call.
- **R5** — Automatic eviction presented as an error would generate support load for a system working correctly —
  the exact failure `DESIGN.md` names. AC12 is the guard, and it needs a real disk-pressure fixture, which is
  awkward to automate.
- **R6** — Blocker names come from item display names; a `nonEvictableChildren` unwrap that yields identifiers
  for items no longer in our store would surface a raw identifier to the user. Clause 4 needs a fallback the
  planner should define.
