# plan-SCR-0016 — Reclaiming disk, honestly

**Spec:** `docs/specs/spec-SCR-0016.md` (five questions settled 2026-08-15, `docs/reviews/decisions-SCR-0016.md`;
out-of-family review `docs/reviews/review-SCR-0016.md` applied) · **Surface:** macos · **Pipeline:** native / device-gated
**Mocks:** `state-partial-eviction.html`, `state-disk-full.html`, `menubar-storage.html`, `settings-offline.html`
**Depends on:** SCR-0001 (store), SCR-0004 (domain), SCR-0005 (materialized-set loop, item rows),
SCR-0007 (local-delete record), SCR-0008 (menu bar, storage panel, the `commands` control plane),
SCR-0010 (the action declaration and its dispatch), SCR-0019 (`clearPin(root:)`, `contentPolicy`),
SCR-0018 (presents the automatic-eviction case)

## Shape

**The run has to report on work it cannot watch happen, and the two things it reports come from
different places in different currencies.** That sentence is the plan.

Read against the shipping headers rather than the corpus, `evictItem` gives us less than the spec's
prose assumes:

- A failure identifies its offenders **by URL**, not by item identifier — `NSFileProviderError.h` on
  `NonEvictableChildren`: "Each one has `NSURLErrorKey` set to identify the particular file or
  directory affected by this error." Clause 4 wants `itemIdentifier` and a Finder display name, so
  there is a translation step (`getIdentifierForUserVisibleFileAtURL:`) between the OS's report and
  ours, and R6's fallback lives at that translation, not in the view.
- That list is **"capped to an implementation-defined number"** (same header). So clause 7's re-drive
  is not only how we get past the *first* blocker; it is also the only way blockers past the cap are
  ever seen. An engine that trusted one error to be the complete blocker set would under-report on a
  tree with many offenders and look correct doing it.
- **The call cannot tell us what it evicted.** `isDownloaded` / `isDownloading` are ignored on a
  replicated extension — `NSFileProviderItem.h`: "downloaded and downloading are ignored, as they
  can be inferred from the result of calls to `fetchContentsForItemWithIdentifier`" — so
  materialization state comes only from `enumeratorForMaterializedItems` (A6 already says this;
  AC10's `isDownloaded == false` assertion is not implementable and is replaced below).

So the engine is a **pass structure, not a call-and-check loop**: enumerate the materialized set →
issue eviction → re-enumerate → diff. The error supplies the *reasons*; the enumeration supplies the
*counts*. `bytesFreed` is a diff of two enumerations (clause 8), never a return value and never a
free-disk delta. Building it the obvious way — one `evictItem`, read its error, believe it — produces
a plausible run record that is wrong in three directions at once.

The second shape decision is what this feature is *for*. It is the only code in the app that removes
a user's local bytes, and its one destructive side effect (clause 11's pin clear) is reached from a
menu item with no confirmation (Q4). Two guardrails carry that: nothing under the storage path is
ever touched by any call other than `evictItem` (clause 1, gated twice by AC9), and clause 11 runs
SCR-0019's ordered `clearPin` → `waitForStabilization` → `evictItem` rather than unpinning as a race
alongside the run. Unpinning does not free disk (SCR-0019 clause 29); this does. Conflating them is
how a repair button deletes someone's offline files.

## Prerequisites this plan does not own

Each is a schema or shared-enum change under SCR-0001's rules, reviewed there, not smuggled in from
the extension. **If any is unapplied when this item starts, apply it first.**

| Prerequisite | Why | Consumed by |
|---|---|---|
| An `eviction_runs` table (clause 3's fields, blockers as a child table or a JSON column) | the run record must survive the extension being torn down mid-run and the host being quit (A5) | clauses 3, 20, AC5, AC12(a) |
| A last-access / last-materialized timestamp on `items` | `items` today carries `is_materialized` and `local_bytes` and **no time at all**, so clause 16's LRU ordering has nothing to sort on and the system exposes none | clause 16, AC7 |
| `CommandName.freeUpSpace` | extends `CommandName` (owned by SCR-0001); the column is text, so this is enum-only | clause 10 |

The materialized-set enumeration seam is **SCR-0005 clause 21's** (`materializedItemsDidChange` +
`enumeratorForMaterializedItems`), already consumed by SCR-0019's reconciler. This feature consumes
the same one and declares no second observation path. If SCR-0005 has not named a protocol for it by
the time this starts, it is added *there*.

## Files

**Add — `Sources/AppCore/Eviction/`** (UI-free; compiled by SPM and by the extension's Xcode target,
the arrangement SCR-0019's `Pins/` uses)

| File | Holds |
|---|---|
| `EvictionReason.swift` | clause 5's closed taxonomy — `notUploaded`, `localChanges`, `keptOffline`, `openElsewhere`, `hardLinked`, `unknown` — each with its wording key and `isRetryable`. `nonEvictableChildren` is **not a case**, so clause 4's ban is structural rather than a rule someone remembers |
| `EvictionErrorMapper.swift` | `NSError → [EvictionBlocker]`. The `underlyingErrors` unwrap, the `NSURLErrorKey` → identifier translation and its fallback (R6), the empty-`underlyingErrors` case (one `unknown` blocker on the directory, Q3), and raw domain/code preservation for clause 6. **The only place an OS failure becomes a user-facing word** |
| `EvictionBlocker.swift` | `itemIdentifier`, `displayName`, `reason`, `isRetryable`. `displayName` is non-optional, so a blocker with nothing to show cannot be constructed and R6's fallback has to be resolved at the mapper |
| `EvictionRun.swift` | clause 3's record and `EvictionTerminationReason` (`completed` / `capped` / `cancelled`). No initializer, member or completion in this file or the next is `Bool`- or `Result<Void, _>`-shaped |
| `ItemEvicting.swift` | the one-line seam over `evictItem(identifier:completionHandler:)`, plus `RecordingEvictor` — ordered call log, per-identifier injectable failure, and a settable materialized set it mutates so a fake can evict siblings *before* it fails |
| `EvictionEngine.swift` | the pass loop: enumerate → issue → re-enumerate → diff; offender subtrees excluded from the next pass; the 8-pass / 50,000-item caps as injected parameters; per-domain single-flight with overlapping requests coalescing onto the in-flight run's handle (clause 2, AC6) |
| `EvictionRunStore.swift` | the run row's reader and writer. **Clause 3's record and clause 20's diagnostics record are one row**, not two writes that can disagree; `DiagnosticsReport` (SCR-0014) gains an eviction-runs section reading it |
| `CeilingEnforcer.swift` | clauses 15–17. `CacheCeiling` = `.systemManaged` (default) / `.bytes(Int64)`; the LRU candidate query **excludes pinned rows in its `WHERE`** (clause 12 — by construction, not by filtering afterwards); the 5-minute floor; the pinned-exceeds-ceiling state as a value, not a log line |
| `AutomaticEvictionAttributor.swift` | clause 14 as settled: wake on SCR-0005's materialized-set signal, 2 s coalesce, 30 s fallback tick, then subtract this feature's own `EvictionRun` identifiers, SCR-0005's applied remote deletes/trashes/moves and SCR-0007's local deletes. Emits `AutomaticEvictionEvent` (bytes freed, the four statements' facts, pinned roots untouched) or writes an unattributable shrink to diagnostics and presents nothing |

**Add — `Sources/FileProviderExtension/`:** the `freeUpSpace` case of SCR-0010's `performAction`
dispatch (this feature adds the case; SCR-0010 owns the switch and the plist), and the drain of
`CommandName.freeUpSpace` rows for the menu-bar entry point. Both call the same engine — clause 10's
"no second implementation" is enforced by there being one caller-facing type.

**Add — `Sources/AppUI/Eviction/`:** the partial-result surface from `state-partial-eviction.html`
(headline, subhead count, one row per blocker with its mono state string, the one explanatory line)
and the pinned-exceeds-ceiling state.

**Change:** `Package.swift` (`FileProviderExtension` gains an `AppCore` dependency if SCR-0019 has
not already added it — the SPM target has no dependencies today, so an extension file referencing
`AppCore` fails `swift build` before it fails anything else); `Sources/AppUI/MenuBar/StorageSection.swift`
(extends SCR-0008's panel — wire the existing "Free up space…" affordance to the engine, add nothing
else); `docs/TESTING.md` (AC9(b)'s module-scoped scan and its exemption rule);
`docs/MARKETING-FEATURES.md` row "Free up space, honestly" moves off `spec'd` on merge.

## Order

1. `EvictionReason` + `EvictionErrorMapper` and their tests — **first**, because this is the one
   place the system's report becomes ours, and every number produced later is assembled around its
   output. Building the loop first invites the loop to define the taxonomy from whatever errors it
   happened to see, and the URL→identifier translation would then land in a view.
2. `EvictionBlocker`, `EvictionRun` — the value types, so everything after is testable with no
   framework.
3. `ItemEvicting` + `RecordingEvictor`, then the single-target path: evict one file, produce one run.
4. `EvictionEngine`'s pass loop, caps and single-flight (AC1, AC3, AC4, AC6).
5. `EvictionRunStore` over the prerequisite table, including the diagnostics fields (clause 20).
6. The `performAction` case, then the command drain (clause 9, clause 10).
7. `CeilingEnforcer` (AC7, AC8).
8. `AutomaticEvictionAttributor` — **last, deliberately.** It is defined by subtracting the runs the
   engine records, so it cannot be built before there are runs to subtract; built first, it would
   define "system eviction" as "a shrink I did not explain", which is exactly the defect that
   attributes remote deletes to macOS.
9. The result surface, the storage-panel wiring, and AC9's two gates.

## Tests (`Tests/AppCoreTests/Eviction/`, `Tests/AppUITests/Eviction/`)

- **AC1 — the unwrap is the criterion.** A fake fails on directory C with `nonEvictableChildren`
  carrying `underlyingErrors` for C1 and C2, having already evicted two siblings. Assert exactly two
  blockers, that **no** blocker's identifier is C's, and that `itemsEvicted` covers both siblings —
  taken from the fake's materialized set after the pass, not from its call log. *Passes while
  broken:* any assertion of the form `blockers.count > 0`, which a single parent-named blocker
  satisfies.
- **AC2 — the table, and its distinctness.** Six cases (five named codes plus one out-of-set), each
  asserting reason code, wording and `isRetryable`; then a **pairwise inequality** sweep over all six
  wordings and all six reason codes, and raw domain/code preserved on the out-of-set case. A seventh
  feeds `nonEvictableChildren` directly and asserts it never appears as a `reason`. *Passes while
  broken:* a mapper returning `unknown` for everything satisfies six non-nil assertions.
- **R6 — a blocker with no row.** An `underlyingErrors` URL that resolves to no item in our store
  yields a blocker whose display name is the URL's last path component; the rendered row contains no
  `gdrive:` substring. Plus Q3's empty-array case: one `unknown` blocker on the directory, never zero.
- **AC3 — the cap.** An evictor blocking on one new item per pass terminates at the cap with
  `.capped` and counts every pre-cap eviction; the control fixture, which blocks on nothing,
  terminates `.completed` in fewer passes. *Passes while broken:* an engine that gives up after one
  pass also "terminates" — the pass count and the control are what separate them.
- **AC4 — bytes come from the diff.** `bytesFreed` equals the summed recorded size of items absent
  from the closing enumeration while the harness perturbs reported free disk space mid-run;
  `bytesConsidered` is unchanged by materialization that appears after the run started. *Passes while
  broken:* a free-space-delta implementation agrees in any fixture where nothing else moves, so the
  perturbation is the test.
- **AC5 — shapes, not behaviour.** A signature test over the engine and the control-plane entry
  points: no `Bool` return, no `Result<Void, Error>` completion, every one yields an `EvictionRun`;
  with a positive control that the scan found those entry points at all. Separately, the
  `performAction` case passes its `(Error?)` completion exactly `nil` or a start failure, asserted
  against a run whose blockers and `.capped` termination would be visible if anything leaked into it.
- **AC6 — coalescing, not dropping.** The second overlapping request returns the **same run
  identifier** and the recorder shows exactly one traversal. Asserting only the traversal count
  passes for an implementation that silently discards the second request.
- **AC7 / AC8 — the ceiling, in one test each way.** Pinned bytes over the ceiling ⇒ zero `evictItem`
  calls and the pinned-exceeds-ceiling state; pinned under ⇒ eviction in ascending last-access order,
  stopping on the first pass under the ceiling — off the same recorder, so the zero is a positive
  assertion rather than a fake that never records. AC8 drives the enforcer explicitly at the default
  with a materialized set far over any plausible ceiling.
- **Clause 12 — pinned excluded by construction.** A fixture where the pinned item **is** the LRU
  candidate: the candidate query must not return it. An implementation that filters after selecting
  passes a fixture where the pinned item is anywhere else in the order.
- **Clause 11 — ordering.** An ordered spy asserts `clearPin(root:)` completed before the first
  `evictItem`, and the result surface carries the no-longer-kept-offline sentence. A run on a pinned
  root that skipped `clearPin` is not constructible.
- **AC9 — two gates.** (a) the engine driven against a filesystem shim that fails the test if
  `removeItem`, `unlink`, `truncate` or `ftruncate` is called at all, on any path; (b) a source scan
  over `Sources/AppCore/Eviction/` and this feature's extension files for those four symbols, scoped
  to that module because they stay legitimate elsewhere, with the shared positive control the repo's
  other scans use (`docs/TESTING.md`) so an unread tree fails rather than passes.
- **Clause 13 — the negative we can actually assert.** A source scan finds no write to `isUploaded`
  in this feature's files. It cannot prove the property is reported honestly; that is R3's escalation.
- **AC12(a) — three fixtures, one test.** A synthesized shrink attributable to nothing produces the
  event with bytes freed and the four statements' facts; the same observer fed a remote-delete shrink
  and a local-delete shrink produces **zero** events; pinned roots are absent from the freed set; the
  path writes no error-classification row and no decoration change. The two zeros are the criterion —
  an attributor that explains everything passes the first third on its own.
- **Result surface** (`AppUITests`): the mock's four elements render from a run with two blockers, and
  a run with zero blockers renders the freed line **without** the "left alone" subhead. Copy asserted
  against `DESIGN.md`: no sync-engine vocabulary, no string pairing free-up-space with keep-offline
  (SCR-0008's `CopyLint` already carries that rule — extend its input, do not add a second lint).

## Boundaries stubbed, and why

| Boundary | Protocol | Unverified until |
|---|---|---|
| `evictItem(identifier:)` | `ItemEvicting` | a registered domain on a device |
| `enumeratorForMaterializedItems` / `materializedItemsDidChange` | SCR-0005 clause 21's loop (consumed, not redeclared) | device |
| `getIdentifierForUserVisibleFileAtURL:` | the URL→identifier resolver seam | device — a live `~/Library/CloudStorage` URL cannot be manufactured under `swift test`, and the path convention is not documented API (plan-SCR-0004's boundary note) |
| `clearPin(root:)` + `waitForStabilization` | SCR-0019's pin API | device; SCR-0019 A7 flags that stabilization may need the testing-mode entitlement, in which case its R30 falls back to signal + this feature's re-drive |
| The `underlyingErrors` cap | — | never, in the useful sense: the header calls it implementation-defined, so the re-drive loop is what makes an unknown cap survivable rather than something to measure |
| Which of `unsyncedEdits` / `NSFileWriteNoPermissionError` a modified descendant raises | — | AC10 on device. Both are mapped; the assertion is that the mapping held, not which one fired |
| Materialization state after a pass | — | device, and by enumeration there too: `isDownloaded` is ignored on a replicated extension, so there is no cheaper check on hardware than in a test |
| A real system eviction under disk pressure | — | AC12(b), one recorded manual run. Filling the boot volume does not deterministically evict *this* domain (R5) |

## Manual checklist (device, signed Debug build, testing-mode entitlement)

- **AC10** — one file held open by another process, one modified file whose upload Drive has not
  accepted, invoke Free Up Space from Finder, assert exactly those two blockers, the open file's
  reason is `openElsewhere`, the modified file's reason is whichever of `notUploaded` / `localChanges`
  clause 5 maps the raised error to, and Finder was not relaunched. **AC10's `isDownloaded == false`
  clause is replaced**: assert the remaining descendants are absent from
  `enumeratorForMaterializedItems`. Record which error code the modified descendant produced.
- **AC11** — pin a folder, Free Up Space on it, confirm the pin is cleared, the subtree evicts and
  the surface says the folder is no longer kept offline.
- **AC12(b)** — on a real low-disk Mac: pinned roots survive a system eviction and the surface the
  user sees is the explanation, not an error. Written result, not an automated gate.

## Carried decisions

**The control plane is the `commands` table, not XPC.** Clause 2 says the host requests runs "over
the XPC control plane (SCR-0008)"; the merged plan-SCR-0008 says "No XPC in either path" and routes
every host-issued intent through `HostStoring.enqueue`, and SCR-0010 clause 21 records that the
`NSFileProviderServicing` pair runs host→extension only, giving the extension no way to reach the
host at all. So: host enqueues `freeUpSpace`, the extension executes and writes the run row, and the
result reaches the host by the store plus the Darwin notification — A4's channel, and the only one
that exists. Recorded as a divergence from clause 2's wording, not from its intent.

**Detection is ours; presentation of the automatic case is SCR-0018's.** Its clause 13 and its
out-of-scope section already took that split and asked this spec to record it; the decisions doc's
clause-14 replacement is the wording to apply. Clause 14's "the host shall present" is satisfied by
SCR-0018's surface, which is in the host — this feature produces `AutomaticEvictionEvent` and
nothing else. No `Cause`, `FailureClassifier` or error row is declared or written here: automatic
eviction is `localDiskPressure` with `isFault == false` in SCR-0018's table, and a second classifier
would be the thing that badges normal operation.

**One row, not two.** Clause 3's run record and clause 20's diagnostics record are the same write.
Two writes over one event is how a diagnostics log ends up disagreeing with the surface the user saw.

No selection-count cap (Q5) — clause 7's 8 passes / 50,000 items is the only bound this feature owns,
and it is stated in the record as `.capped` rather than reported as completion. No pre-flight on
Free Up Space (Q4): `NSFileProviderUserInteractions`' action set is closed and names no evict action,
so nothing of Apple's warns the user and a confirm sheet would have to move the action onto
FileProviderUI and style it as Keep Offline's sibling, which `DESIGN.md` forbids.

`NSExtensionFileProviderAllowsUserControlledEviction` is deliberately **not** set. The header ties it
to the deprecated `AllowsEvicting` capability that `contentPolicy` replaced (SCR-0019's), and setting
it would suppress Finder's own remove-download affordance — a system behaviour this spec never asks
us to hide.

**R3 is still open and this plan cannot close it.** Clause 13's honest `isUploaded` is set at the
item-construction site in SCR-0005 and SCR-0007, and neither spec mentions the property. The source
scan above proves only that *we* do not lie about it. Check that escalation has landed before
starting; until it has, a regression there breaks this feature silently and nothing here sees it.
