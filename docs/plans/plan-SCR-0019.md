# plan-SCR-0019 — Keep Offline, for real: the shipping pin set

**Spec:** `docs/specs/spec-SCR-0019.md` · **Surface:** macos · **Mocks:** `menubar-pinned-roots.html`,
`finder-preflight-alert.html`, `settings-offline.html` (kept-offline list only)
**Depends on:** SCR-0001 (`pins` / `pin_membership`, plus the schema change R11 names), SCR-0004
(domain), SCR-0005 (enumeration, working-set membership reasons, the materialized-set loop),
SCR-0006 (`fetchContents`), SCR-0008 (menu-bar surfaces, `NSFileProviderServicing`), SCR-0010
(the action and its pre-flight), SCR-0015 (the spike that turns A4/A5 into evidenced numbers)

## Shape

The tension is that this feature is the one that actually keeps a promise — "this folder is offline"
— and it can only keep it by treating almost everything it does as *unreliable*. Three of its rules
are the same rule seen from different sides:

- **A transfer we believe succeeded is a belief** (R13). `materialized` is written only from the
  system's own materialized set, never from a download's reported success.
- **The system may evict under us at any time** (R14), silently and correctly, so the loop that
  writes `materialized` must also be able to take it away and re-request.
- **We may not ask for what the system does not know** (R18). Discovery therefore goes *through*
  `requestDownloadForItem` on a folder and comes back to us through our own enumerator, rather than
  from a Drive walk we control.

So the deliverable is **not a download queue with a progress bar**. It is a reconciliation loop over
durable rows whose terminal state is owned by the framework, with requests issued as the loop's side
effect. Building it as a queue is the obvious mistake: a queue's natural terminal state is "the
transfer returned success", and every one of the three rules above says that is the wrong authority.

The second shape decision is that the fill has **one representation, not two** (R11). Non-terminal
`pin_membership` rows *are* the queue; resume is a query. A separate queue table would be a second
thing that can disagree with the first, and disagreement here means either a pinned file that never
downloads or a "Complete" that isn't.

**Overlapping pins are independent** (R9), keyed `(domain_id, pin_root_id, file_id)`. Folding a
child pin into a covering ancestor loses the user's separate choice the moment the ancestor is
unpinned — SCR-0009 AC8 requires the un-folded shape.

## Prerequisite this plan does not own

R11 adds per-item state, byte size and a last-transition timestamp to `pin_membership`, which today
carries membership only. **That is a forward-only migration owned by SCR-0001 (R14), already merged**,
so the first commit of this item is a migration added to `SyncStore` under SCR-0001's rules and
reviewed as a schema change, not as part of the engine. Adding the columns by side effect from the
extension is how two writers end up disagreeing about a table with one owner.

Similarly, R3 clarifies that the FileProviderUI extension holds a **host-role** store handle —
SCR-0001 R4 named the split when the host app was the only host-role process. That clarification is
a one-line change in SCR-0001's own documentation of the role, not a new mechanism here.

## Files

**Add — `Sources/AppCore/Pins/`** (UI-free, compiled by both SPM and the extension target)

| File | Holds |
|---|---|
| `PinEngine.swift` | the single writer of `pins` / `pin_membership` for a domain. Executes `pinRoot` / `unpinRoot` from SCR-0001's `commands` table via the existing `CommandDispatcher` seam — it consumes that type, it does not declare one |
| `PinMembershipState.swift` | the closed set from R11 — `pendingEnumeration`, `pendingDownload`, `requested`, `materialized`, `skippedWorkspaceDoc`, `failed` — and the legal transitions between them, as a type rather than as strings compared at call sites |
| `ContentPolicyResolver.swift` | R5, as one pure function: domain root → `.downloadLazily`, pin root → `.downloadEagerlyAndKeepDownloaded`, everything else → `.inherited`. Descendants are never written individually |
| `FillRun.swift` | the loop: pick non-terminal rows, respect the bounds, issue `requestDownloadForItem`, record the transition in the same transaction as the work (R12). Owns `pausedInsufficientSpace` (R21) and cancel-is-not-unpin (R31) |
| `MaterializationReconciler.swift` | R13/R14 — the bidirectional half. Consumes SCR-0005 clause 21's `materializedItemsDidChange` + `enumeratorForMaterializedItems` loop; writes `materialized`, and returns an evicted item to `pendingDownload` with **no** error record |
| `PinnableSize.swift` | R23/R24 — bytes, item count, Workspace-doc count, `isExact`. Store-only where SCR-0005's coverage records say the subtree is complete; otherwise a listing pass bounded by A6, returning a **floor** |
| `PinFillBounds.swift` | A4/A5/A6 as named constants in one place, documented as run parameters rather than product promises |

**Add — `Sources/FileProviderExtension/`**: the engine's wiring into the extension's lifecycle, and
`contentPolicy` answered on every item the enumerators return (consumes SCR-0005's enumerators).

**Add — FileProviderUI side**: `PinPreflightClient.swift` — obtains `pinnableSize` through the
extension's vended service (`getService(named:for:)` / `NSFileProviderServicing`, SCR-0008's
mechanism, which runs caller→extension, the direction this needs). Unreachable service ⇒ the
store-only figure with `isExact == false`, never a network call from a second process (R26).

**Change:** `docs/MARKETING-FEATURES.md` row 3 in the same commit as the merge (R35) — its status
names SCR-0019 and its proof column names the durable fill alongside the content policy, because
the policy alone does not fill a subtree and that row is read as public copy.

## Order

1. **The SCR-0001 migration** (R11's columns) — first, because every state below is a column that
   has to exist, and it is reviewed under SCR-0001's schema rules rather than smuggled in.
2. `PinMembershipState` and its transition table, with the illegal transitions unrepresentable.
3. `ContentPolicyResolver` — pure, three cases, and the one thing that makes retention work at all.
4. `PinEngine` command execution: the single transaction of R6 — `pins` row, membership row,
   `pinned` working-set reason — then `signalEnumerator(.workingSet)`, in that order (R7).
5. `MaterializationReconciler` — **before** `FillRun`, deliberately. It is what defines `materialized`,
   and building the fill first invites the fill to define it from its own success.
6. `FillRun`, including bounds, the reserve pause and cancel.
7. `PinnableSize` and the FPUI client.
8. `unpinRoot` and `clearPin(root:)` with its `waitForStabilization` ordering (R30).

## Tests (`Tests/AppCoreTests/Pins/`)

- **`contentPolicy` answers three cases and only three.** Positive control: the domain root and a
  non-root descendant of a pin root return *different* values in the same test, so a resolver that
  returned one constant fails.
- **The pin transaction is atomic and ordered.** A fake store that fails on the third write leaves no
  `pins` row; a recorded signal seam asserts the working-set signal is emitted **after** the
  membership write (R7) and that **no other container identifier is ever signalled** (R6). The
  negative half matters: the header says other identifiers are ignored, so a spec that signals them
  looks correct while doing nothing, and only asserting the absence catches it.
- **`materialized` is unreachable from a transfer's success.** Drive a fill to completion with every
  download reporting success and an empty system materialized set: no row reaches `materialized`.
  This is the criterion that would pass trivially if written the obvious way round, so it is written
  as the negative.
- **Eviction round-trips.** An item reported evicted while its pin stands returns to
  `pendingDownload`, is re-requested, and produces **zero** error rows — asserted against the error
  table with a positive control that the table does record a genuine failure in the same test.
- **Overlap.** Two roots covering one item hold two membership rows; unpinning one leaves the item
  pinned; unpinning both clears it. A single-row implementation passes the first assertion and fails
  the second, which is why both are in one test.
- **Workspace docs leave both sides of the fraction.** A subtree with one Google Doc reaches 100%
  complete and reports the doc separately. Positive control: the same subtree with the doc replaced
  by a blob has a denominator one larger.
- **No identifier is requested before the system knows it** (R18). The fake records every
  `requestDownloadForItem` identifier; each must have been returned by an enumeration first.
- **Resume is a query.** Kill mid-fill, rebuild the engine from the store alone, and the same
  non-terminal rows are picked up — with no in-memory state carried across, asserted by constructing
  the second engine from a fresh store handle.
- **The pre-flight floor is a floor.** Exceeding A6's page or clock bound returns `isExact == false`
  and figures **at or below** the manifest's true totals (A2's independently-recorded manifest), and
  the presentation string says at-least. No test computes an expected total with the code under test.

## Boundaries stubbed, and why

| Boundary | Protocol | Unverified until |
|---|---|---|
| `requestDownloadForItem(withIdentifier:requestedRange:)` | a request-issuing seam | a registered domain on a device |
| `materializedItemsDidChange` / `enumeratorForMaterializedItems` | SCR-0005 clause 21's loop | device |
| `waitForStabilization` | the domain-management seam | device — and A7 flags that if it turns out to need the testing-mode entitlement, R30 falls back to signal + SCR-0016's re-drive |
| `NSFileProviderServicing` | the pre-flight client's transport | a signed build with both extensions installed |
| Whether the system fills an eager subtree by itself | — | SCR-0015's gate zero. Either answer is safe here: D1's fill is idempotent because clause 13 takes materialization from the system, so an already-materialized item is never requested |

## Carried decisions

D1 is the bet worth restating: ship the policy *and* our own fill. The policy is the only thing that
prevents eviction, and the header documents automatic download only for items **moved into** an eager
folder — never for an already-enumerated subtree whose root's policy changed. If the spike comes back
positive the fill is redundant but harmless; betting the other way and being wrong ships a marketed
row that does nothing. The costs are not symmetric.

No per-account cap on pinned roots (R34). `MARKETING-FEATURES.md` says its tier column is "a working
hypothesis for internal planning" with no evidence behind it, and a licence gate built to an
unevidenced hypothesis is harder to remove than to add.
