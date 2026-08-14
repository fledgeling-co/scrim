# Recursive offline — how "Keep Offline" actually works

**Spec:** `docs/specs/spec-SCR-0015.md` · **Plan:** `docs/plans/plan-SCR-0015.md` ·
**Decisions:** `docs/reviews/decisions-SCR-0015.md` · **Ships in:** SCR-0019, not here
**Status: NO ARM NAMED — the measurement has not been performed.** Updated 2026-08-15.

> **What SCR-0019 built while this stayed unmeasured.** Both halves, per its D1: the declarative
> policy for retention (the only mechanism that prevents eviction, so it ships whatever a run
> concludes) *and* its own durable fill. The bet is not symmetric — betting on the policy alone and
> being wrong ships a marketed row that does nothing, while betting the other way costs redundant
> work that is idempotent, because SCR-0019 clause 13 takes materialization from the system's own
> materialized set and an item already materialized is never requested. A surprising yes to gate
> zero therefore makes the fill redundant; it does not make it wrong, and it does not remove it.
> The arms' *speed* comparison is still unmeasured and still device-gated.

## The state, first

This document exists so that the answer, when it arrives, has somewhere to live that is not a
transcript. Right now it records that **no run has happened**, and that is a fact about the
environment rather than about the arms.

Six runs across a ≥10,000-item tree need, simultaneously: a signed build carrying a real Developer
Team ID (never committed — `apps/macos/project.yml`), the
`com.apple.developer.fileprovider.testing-mode` entitlement, a File Provider domain the system will
actually mount, a dedicated throwaway Google account holding a corpus generated in a previous
session, and roughly three hours of wall clock. None of that is present in a checkout.

`apps/macos/scripts/run-pin-spike.sh` **refuses** rather than emitting a record when any of it is
missing. A JSON file under `docs/deep-research/measurements/SCR-0015/` is read later as evidence,
and one produced by a harness that measured nothing is worse than no file: it is the shape of a
result with none of the substance, and the spec names that as this spike's own most likely failure.

What *has* been built and gated is the protocol and the verdict function — the parts whose defects
would make a real run's numbers untrustworthy. Those are covered by `swift test` and listed below.

## What the two arms are

**Arm A (declarative).** Mark the pinned root `.downloadEagerlyAndKeepDownloaded`, leave every
descendant `.inherited`, keep the authoritative pin set in Scrim's own store, own no recursion,
issue no request. `claude-local.md` §2.2: "you never own a recursion, so you cannot starve a thread
pool or blow memory on a deep hierarchy."

**Arm B (imperative).** Two separately bounded durable queues — folder discovery and blob
materialization — issuing `requestDownloadForItem` per blob, with the enqueue, the item row and the
continuation token in one transaction. `openai-gpt56.md` §1.7: "the public API does not document a
recursive 'download this folder tree' primitive. Therefore, recursive offline support must be an
application-level durable scheduler."

`NSFileProviderNamespacePolicy.materializeEagerly` is not an option: it does not exist in the
shipping `MacOSX26.5` SDK (`SYNTHESIS.md` disagreement 2, verified by grepping the framework
headers). With it gone the choice is forced to these two.

## Gate zero — the question, and the prior

**The question.** Does setting an already-enumerated subtree's root to
`.downloadEagerlyAndKeepDownloaded` cause the system to materialize the descendants that are
already there?

**Result: not measured.** Recorded here as unmeasured rather than absent, because R20 makes the
verbatim result the most consequential finding this spike can produce, and "we did not run it" and
"it returned nothing" are different findings that would read identically if only one were written
down.

**The prior, from the header and nothing else.** `NSFileProviderItem.h` on the eager policy, read
2026-08-15 from `MacOSX26.5.sdk`:

> Download this item eagerly (i.e before it is read.)
> Keep downloading remote updates eagerly.
> Prevent eviction on low disk pressure and other triggers.
>
> When an item with the inherited policy is moved into a folder with
> this policy, the system will automatically schedule a download.

That is the whole automatic-schedule sentence. It names a **move-in**. It does not name a policy
change on a folder whose children are already enumerated. Q1 settled that as "no, for planning" on
2026-08-15, and SCR-0019 D1 already ships its own fill on that basis. A surprising yes does not
promote Arm A (R22) and does not remove SCR-0019's fill.

**What a run would have to get right for a null result to mean anything.** This is the part that
took the work, because the experiment has a failure mode that produces the expected answer for the
wrong reason:

`evictItem` on the root makes every directory dataless, and
`NSFileProviderReplicatedExtension.h` states the system "may drop items whose parent isn't
materialized, to avoid unnecessary disk usage." So a fully-evicted tree can leave the system with
no already-enumerated subtree at all — and Arm A then returns exactly the null result Q1 predicts,
because there was nothing to fill rather than because the policy does not fill.

The reset is therefore two-phase: clear the policy, evict the root, then re-establish the folder
skeleton with `requestDownloadForItem` per folder — documented as triggering "a materialization of
the directory one level down only. All the children of the directory will remain dataless." A run
asserts *materialized folders == the manifest's folder count* and *materialized blobs == 0* before
its clock starts, and refuses to start otherwise.

**The cost of that refinement, stated rather than hidden:** neither arm's wall clock then includes
discovery. Both measure blob materialization over a tree the system already knows. Arm B's real
shipping cost includes a discovery pass this comparison excludes, so its figure, when it exists,
**understates** it. Every run record carries that caveat.

## What each arm can supply, which does not need a run

R14 asks what progress signal each arm can feed. Some of that is answerable from the SDK.

| Signal | Arm A | Arm B |
|---|---|---|
| `globalProgress(for:)` advances | device-measured | device-measured |
| Per-root completion fraction | **No.** `globalProgress` is domain-wide and additive (Q2); the arm owns no per-item schedule | **Yes.** Items done over items known, from the store's own pin set — the shape `spec-SCR-0008` clause 17 and `spec-SCR-0019` R27 both name |
| Pre-flight byte total | **Yes**, from the pin set it persists before pinning (R7) | **Yes**, but only after discovery completes — later than Arm A's |
| Per-item `isDownloading` / `isDownloaded` | **Not recorded** | **Not recorded** |

The last row is a deliberate omission, not a gap. The header states those flags are ignored on a
replicated extension, "as they can be inferred from the result of calls to
`fetchContentsForItemWithIdentifier`" — so an arm measured through them reports the same non-signal
whatever it did. A measurement that cannot distinguish the arms is worse than none, because it looks
like data. `SpikeSourceScanTests` asserts no spike source reads either flag.

R21's consequence: if a run ever ranks the arms, Arm A's inability to supply a per-root fraction is
part of the comparison, not a footnote to a speed figure.

## A7 is superseded on its mechanism

A7 named "File Provider metrics export" as the independent witness. In the shipping SDK that string
appears once — `NSFileProviderDomain.h`, as CloudKit-console telemetry retrieved by developers after
the fact. **There is no runtime call returning materialized or dataless counts**, so the corpus
citation does not describe an API a harness can call.

The witness is `NSFileProviderManager.enumeratorForMaterializedItems` (macOS 11+) with
`NSNotification.Name.fileProviderMaterializedSetDidChange` (macOS 11.3+) driving the increments, run
**host-side**. That is better than availability alone: it is owned by the system and observed from a
process that survives the `SIGKILL` of the extension, which is exactly the moment a store the
harness writes cannot be trusted. Where the system's count and Scrim's store disagree, the system's
is the number reported and the disagreement is recorded.

Two spellings worth carrying forward, both established by type-checking rather than by reading:
`NSFileProviderMaterializedSetDidChange` reads fine in the header and is `obsoleted: 3` to the
compiler — the name that builds is `NSNotification.Name.fileProviderMaterializedSetDidChange`. And
the notification "starts to be posted only after `getDomainsWithCompletionHandler:` is called."

## The validity gate, and why it is shaped this way

An out-of-family review found AC6 gating on a figure the run computed from its own item count — a
floor of `itemsSeen × 200` passes cleanly on a tree the run never touched. The gate is now a pure
function of three independent inputs:

- ***B*** comes from `docs/deep-research/measurements/SCR-0015/corpus-manifest.json` and from
  nowhere else. `SpikeCorpusManifest` has no memberwise initialiser: `init(from:)` is the only route
  in, and `SpikeRunValidity.assess` takes a manifest rather than an integer, so there is no
  parameter through which a run can supply its own count.
- The **materialized blob count** comes from the system, host-side.
- The **quota tally** comes from the HTTP layer.

A run is valid only when all three agree. A completed run whose download spend is below
*B* × 200 units is **invalid**, not fast.

**Drive reports no quota spend.** Every unit figure is this harness's call count multiplied by
Drive's published per-method table (`files.list` 100, download 200, `files.get` 5, `files.update`
50). The call count is exact; the price is inherited. Every record says so.

**403 and 429 are recorded metrics and never a verdict.** Rate limiting is normal operation, Q3
settled it, and `DESIGN.md` is explicit that presenting it as an error generates support load for a
system working correctly. No assertion in the harness fails on one, and an arm that hits fewer is
not automatically correct if it is also slower.

## What is gated here, and what is not

Covered by `swift test` (`apps/macos/Tests/PinSpikeTests/`, 71 tests):

- A run claiming 50 blobs' worth of spend against a 10,000-blob manifest is **invalid**, with a
  positive control that a full spend over a full tree is **complete**.
- A witness reporting zero materialized folders makes a run **refuse to start** rather than proceed
  to a 30-minute null; a full skeleton with zero materialized blobs starts.
- A run whose *store* claims everything materialized and whose *system witness* claims nothing is
  **incomplete** — the verdict never reads the store for materialization.
- Any `evictItem` error, `nonEvictableChildren` included, aborts the run; the blockers survive into
  the record; a clean evict proceeds and the skeleton prices as enumeration, not download.
- The kill run's RSS coverage is **two segments, never one interpolated series**.
- The transfer log survives a real `SIGKILL` in a second process that never closes it. Mutation-
  checked: a buffering implementation fails this test, and did, until the probe stopped letting the
  log deinit before the kill.
- Atomic enqueue-and-persist (AC11); pin-set byte total by `SUM` with the corpus absent from disk,
  against a walking control that answers 0 (AC9); Workspace-native rows skipped, not errored, with
  no export attempted (AC10); a 64 MB fixture through Arm B's path under 8 MB of resident growth,
  with a positive control proving the instrument can see a 64 MB buffer (AC12).
- The spike cannot ship: every source `#if SCRIM_PIN_SPIKE`-gated, no shipping target imports or
  depends on `PinSpike`, the define is Debug-only in `project.yml`, Release entitlements carry no
  testing-mode key.

**Not covered, and not claimed:** extension RSS, `SIGKILL`-and-relaunch of a real extension,
`evictItem` against the real framework, system-driven materialization, whether the materialized-set
notification is posted in the host process at all, and whether a folder skeleton survives as "known"
between reset and run. If the system drops the skeleton anyway, gate zero is unmeasurable on this OS
— and that is itself the R20 finding, to be stated as such rather than reported as a null.

## One deliberate divergence from the plan

The plan wired `PinSpike` into the `ScrimFileProvider` Xcode target. This change does not, and
`SpikeSourceScanTests` asserts no shipping target references it.

The reason is that linking it would put a spike dependency on the shipping extension in **both**
configurations — Release would link an empty module rather than none — and trade a property that is
checkable today for a device hook nothing in this change can exercise. R1 forbids spike code in the
shipping app and R22 forbids promotion; an absent link is a stronger guarantee than a build
condition. The `SCRIM_PIN_SPIKE` condition stays in `project.yml` under Debug so the device lane has
its switch, and the test asserts it never appears under `base` or `Release`.

Wiring the extension branch is the first step of the device lane, not of this one.

## What would reverse a decision, once there is one

- **Small files (A2).** The corpus is 4–64 KB per blob so the measurement isolates scheduling and
  API behaviour rather than bandwidth. A winner may reverse under large blobs where transfer time
  dominates scheduling.
- **One host, one macOS build.** Nothing generalises to macOS 14 or 15 automatically. The committed
  run records exist so the question can be re-answered rather than re-argued.
- **The excluded discovery pass.** Arm B's wall clock excludes work it would really do.
- **A surprising gate-zero yes.** It would not promote Arm A (R22) and would not remove SCR-0019's
  fill, but it would change what SCR-0019's fill has to cover.

## Run records

`docs/deep-research/measurements/SCR-0015/` — one JSON file per run, schema version 1
(`SpikeRunRecord`). **Empty today.** See that directory's README for the schema and for what a file
appearing there is asserting.
