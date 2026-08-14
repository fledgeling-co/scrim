# plan-SCR-0015 — Settle how recursive offline actually works

**Spec:** `docs/specs/spec-SCR-0015.md` · **Decisions:** `docs/reviews/decisions-SCR-0015.md` (Q1–Q6,
authoritative over earlier spec wording) · **Surface:** macos · **Mocks:** none — nothing ships
**Depends on:** SCR-0001 (`StoreConfiguration`, the App Group container), SCR-0002 (the Debug/Release
entitlement split and the test that parses it), SCR-0004 (`DomainManaging` — add and remove the
spike's own domain), SCR-0005 (the enumerators the extension already vends)
**Sibling:** SCR-0019 ships. This measures. Nothing here is promoted (R22).

## Shape

This is an experiment, so the deliverable is a **protocol plus a verdict function**, not a feature.
Three things decide whether it is worth running at all.

**1. The pre-state is the experiment.** Gate zero asks whether marking an *already-enumerated*
subtree eager fills it. A run that reaches gate zero with a subtree the system has forgotten
measures nothing, and it produces exactly the null result Q1 predicts — which is how a broken
experiment reads as a confirmed finding. `NSFileProviderReplicatedExtension.h` (L909–911): "The
system may drop items whose parent isn't materialized." `evictItem` on the root makes every
directory dataless, so the literal reading of R5/AC2 ("zero materialized descendants") can leave
nothing for the policy to act on.

So the reset is two-phase and AC2's assertion is refined: evict the root, then re-establish the
**folder skeleton** by calling `requestDownloadForItem` on each folder — which
`NSFileProviderManager.h` (L568–571) documents as triggering "a materialization of the directory one
level down only. All the children of the directory will remain dataless." The start state a run
asserts is therefore *materialized folder count == the manifest's folder count* and *materialized
blob count == 0*, not zero materialized items. Both arms start from it and both start their clock
after it, so the wall-clock figures compare blob materialization and nothing else. Skeleton time is
recorded separately and is not part of either arm's number.

**2. The witness must not be Scrim's store, and A7 is wrong about where to get it.** A7 names the
File Provider metrics export. In the shipping SDK that string appears once, in
`NSFileProviderDomain.h` (L307–308), and it is CloudKit-console telemetry retrieved by developers
after the fact — there is no runtime call that returns materialized or dataless counts. The
in-process system-owned witness is `NSFileProviderManager.enumeratorForMaterializedItems`
(macOS 11+), with `NSFileProviderMaterializedSetDidChange` (macOS 11.3+) driving the increments.
The harness runs it **host-side**, so it survives the R12 `SIGKILL` of the extension and cannot be
written by the code under test. Descendant membership is resolved against the corpus manifest, not
against Scrim's rows, so nothing the extension writes can move the count.

**3. The validity gate is a pure function of three independent inputs.** *B* comes from the
committed manifest and from nowhere else; the materialized blob count comes from the system; the
quota tally comes from the HTTP layer. A run is valid only when all three agree. The failure this
guards is the one the out-of-family review found: a floor computed as `count × 200` from the run's
own item count is the run marking its own homework.

Everything else follows: run parameters are values in a record rather than constants at call sites,
because a record has to be able to say what produced it two macOS versions from now.

## Files

**Add — `apps/macos/Sources/PinSpike/`** — a new SPM library target, UI-free, wrapped
`#if SCRIM_PIN_SPIKE`. Not a dependency of `AppCore`, `AppUI` or `AppMain`. This is the deliberate
divergence from R17: R17 wants the logic in `AppCore` for `swift test`, R1 forbids spike code in the
shipping app; `AppCore` ships. A separate target keeps both — `swift test` compiles it, Release
compiles it to nothing. Every type is spike-prefixed because SCR-0016 owns eviction and SCR-0019
owns the pin engine.

| File | Holds |
|---|---|
| `SpikeCorpusManifest.swift` | decode-only. *B*, folder count, per-file byte sizes, max depth, the tree's parent map, the file's own sha256. **The only source of *B* in the harness** |
| `SpikeRunPlan.swift` | the run as data — arm, index, A2/A3/A4 values, manifest digest. Parameters travel with the record that reports them |
| `SpikeStore.swift` | the spike's own SQLite, its own file under the spike domain's container, its own tables. Opens through SCR-0001's `StoreConfiguration.makeConfiguration(label:)` and adds **no** migration to the shipping schema |
| `SpikeItemState.swift` | the closed state set and its legal transitions, as a type |
| `SpikeArmA.swift` | answers `.downloadEagerlyAndKeepDownloaded` for the pin root and `.inherited` for everything else, from `SpikeStore`. Owns no recursion and issues no request — that is the arm |
| `SpikeArmB.swift` | two separately bounded durable queues; `requestDownloadForItem` per blob; enqueue and persist in one transaction |
| `SpikeMaterializationWitness.swift` | host-side count over `enumeratorForMaterializedItems` + the change notification, scoped to the manifest's blob ids. Owns the A8 completion and stability-window logic |
| `SpikeFootprintSampler.swift` | in-extension `phys_footprint` at ≥1 Hz, appended durably. Sampled in-process because the extension is the process under measurement and the sampler dies with it — see Tests |
| `SpikeQuotaLedger.swift` | HTTP calls by method × Drive's published unit table; every 403/429 with its reason string. A metric, never a verdict |
| `SpikeTransferLog.swift` | append-only, `O_APPEND` + fsync per record, in the App Group container. The only record that survives `SIGKILL`, so R12's duplicate count is computable at all |
| `SpikeRunRecord.swift` | the A5 JSON and its schema version |
| `SpikeRunValidity.swift` | complete / incomplete / invalid, from manifest + witness + ledger. The single place AC1–AC8 are decided |
| `SpikeSeams.swift` | the three framework seams the repo does not have yet — download-requesting, eviction, materialized-set — spike-named so SCR-0016 and SCR-0019 declare the shipping ones |

**Add — `apps/macos/Sources/ScrimPinCorpus/`** — executable. Generates the corpus once and writes
the manifest from Drive's own create responses. Imports Foundation only: no `AppCore`, no `SyncStore`,
no `PinSpike`. Independence is the point of the target, and a source scan asserts it. Takes its
access token from the environment (throwaway account, 1Password rule — no credential in repo).

**Change:**

| File | Change |
|---|---|
| `Package.swift` | the two targets, `.define("SCRIM_PIN_SPIKE")` on `PinSpike` and its tests so SPM always compiles them |
| `project.yml` | `SCRIM_PIN_SPIKE` in `SWIFT_ACTIVE_COMPILATION_CONDITIONS` under `configs: Debug` only, for both Xcode targets; `PinSpike` linked by `ScrimFileProvider`. Release defines nothing, so the sources compile empty |
| `Sources/FileProviderExtension/` | one `#if SCRIM_PIN_SPIKE` branch: for the spike domain only, vend the spike's `contentPolicy` answer and run the arm |
| `Sources/AppMain/` | one guarded line that starts the host-side driver |
| `docs/TESTING.md` | a harness-map row for the spike lane and what it cannot assert |
| `docs/ARCHITECTURE.md` | R19's pointer to the decision document |

**Add — docs:** `docs/decisions/recursive-offline.md` (A6, creates the directory);
`docs/deep-research/measurements/SCR-0015/corpus-manifest.json` and one record per run (A5).

**Add — scripts:** `apps/macos/scripts/run-pin-spike.sh` (reset → skeleton → arm → kill → collect,
mirroring `run-wal-spike.sh`) and `apps/macos/scripts/check-release-excludes-spike.sh` (AC14's
built-product half: `codesign -d --entitlements` shows no testing-mode key and `nm` shows no
`PinSpike` symbol in the Release extension binary).

## Order

1. `SpikeCorpusManifest` and `SpikeRunValidity` — **first, before anything that produces a number.**
   The verdict function written after the arms is a verdict function written to fit them.
2. `ScrimPinCorpus` and the manifest, then generate the corpus once and leave it (Risks: a build
   immediately before a run pollutes the 403/429 count).
3. `SpikeStore`, `SpikeItemState`, `SpikeTransferLog`.
4. `SpikeMaterializationWitness` — before either arm, because it defines "materialized" and an arm
   built first will define it from its own success.
5. `SpikeFootprintSampler`, `SpikeQuotaLedger`.
6. The reset and skeleton sequence, and the start-state assertion.
7. Arm A: the policy answer, then gate zero. If gate zero is null, stop — R6, and it is a recorded
   outcome, not a shortfall (R13, AC4).
8. Arm B.
9. The runs, the records, the decision document, the `ARCHITECTURE.md` pointer.

## Tests (`Tests/PinSpikeTests/`)

What makes a run valid — and, first, what would let an invalid run report as valid. Each of these
is a defect that produces a clean-looking number:

- **A self-computed floor.** `SpikeRunValidity` takes *B* only as `SpikeCorpusManifest`, a type
  constructible only from the parsed committed file. The test hands it a run claiming 50 blobs
  against a manifest of 10,000 and asserts the verdict is invalid. A version that read *B* from the
  run passes AC6 on a tree it never touched.
- **A forgotten subtree read as a null gate zero.** The start-state assertion requires materialized
  folders == the manifest's folder count. Test: a witness reporting zero materialized folders makes
  the run refuse to start rather than proceed to a 30-minute null.
- **A store-witnessed reset.** The verdict never reads `SpikeStore` for materialization. Asserted by
  driving a run whose store claims everything materialized and whose system witness claims nothing:
  the verdict is incomplete. This is the review's AC2 defect written as a test.
- **A partially-evicted reset passing as clean.** `evictItem` stops at the first non-evictable child
  and "the materialization state of the remaining items may be either materialized or evicted"
  (`NSFileProviderManager.h` L470–476). Any `evictItem` error, `nonEvictableChildren` included,
  aborts the run — asserted against the seam, with a positive control that a clean evict proceeds.
- **A back-filled RSS series.** AC13 asks for ≥1 sample/second for the run's duration, and the
  in-process sampler dies with the `SIGKILL` by construction. The gap is recorded as a gap: the test
  asserts the sampler emits a discontinuity marker across a simulated restart and that
  `SpikeRunValidity` reports the kill run's RSS coverage as two segments, never as one interpolated
  series. A sampler that smooths the gap reports a peak that was never measured.
- **A duplicate count that cannot see duplicates.** `SpikeTransferLog` is asserted durable: records
  written, process torn down without a clean close, log re-read, every record present. If the log
  buffers, R12's answer is always zero.
- **Atomic enqueue (AC11).** A store failing between enqueue and persist leaves neither a lost nor a
  duplicated item.
- **Streaming (AC12).** A 64 MB fixture through Arm B's path with peak resident growth below 8 MB,
  plus the source scan for `Data(contentsOf:)` / `readDataToEndOfFile()` outside a `.mappedIfSafe`
  read — with a positive control that the scan matched this feature's files. The scan is a
  regression guard, not proof; the 64 MB measurement is the evidence. Arm A has no in-process
  download path and its memory evidence is the RSS series.
- **Pin-set size without a walk (AC9).** `SUM(byte_size)` over the membership table returns a value
  while an injected filesystem probe records **zero** calls.
- **Workspace-native rows (AC10).** A listing with one Google Doc: state is skipped, not errored,
  and the recording transport saw no `export` request.
- **The spike cannot ship.** `project.yml` carries `SCRIM_PIN_SPIKE` under `Debug` and never under
  `Release` or `base`, for both targets; every file under `Sources/PinSpike/` opens `#if
  SCRIM_PIN_SPIKE`; `ScrimPinCorpus` imports none of the code under test. Same evidence shape as
  SCR-0002's entitlement test, which already asserts AC14's file half — this adds the source half,
  and `check-release-excludes-spike.sh` adds the built-product half in the signing lane.

Nothing above asserts a threshold on wall-clock, RSS or 403/429. Those are recorded. A 403 or 429 is
normal operation (`DESIGN.md`; Q3) and no test may fail on one.

## Boundaries stubbed, and why

| Boundary | Seam | Unverified until |
|---|---|---|
| `requestDownloadForItem(withIdentifier:requestedRange:)` | `SpikeSeams` download-requesting | a registered domain on a device |
| `evictItem(identifier:)` and its `nonEvictableChildren` unwrap | `SpikeSeams` eviction | device. SCR-0016 owns the shipping version |
| `enumeratorForMaterializedItems` / `NSFileProviderMaterializedSetDidChange` | `SpikeSeams` materialized-set | device — **and whether the notification is posted in the host process at all.** If it is not, the witness degrades to periodic full enumeration of a 10,000-item set and A8's ≥1 Hz sampling becomes ~10 s. A lossy notification undercounts, so a run reads incomplete rather than falsely complete; that direction is deliberate |
| Whether the system fills an eager already-enumerated subtree | — | this spike. That is gate zero |
| Whether a folder skeleton survives as "known" between reset and run | — | device. If the system drops it anyway, gate zero is unmeasurable on this OS and that is the R20 finding, stated as such |
| Per-item `isDownloading` / `isDownloaded` visibility (R14) | — | device. Whether any URL resource value or `NSMetadataQuery` reports these for a File Provider domain is itself the R14 finding |
| Drive quota units actually charged | — | never. Drive reports no spend; the ledger is our call count × the published table, and the record says so |

## Carried decisions

**R17 is diverged from deliberately, in one direction.** Its intent — UI-free, exercisable under
`swift test`, the extension a thin shell — is met by `PinSpike`. Its letter — "in `AppCore`" — is
not, because `AppCore` ships and R1 forbids that. R17 also asks for things `swift test` cannot hold:
extension RSS, `SIGKILL`, `evictItem` and system-driven materialization are device work, and the
plan puts them in the script lane rather than claiming a unit test covers them.

**A7 is superseded on its mechanism, not its intent.** The intent — witness materialization from the
system rather than from our own store — is what `enumeratorForMaterializedItems` gives. The metrics
export is a post-hoc developer-console artifact and is recorded in the decision document as
unavailable to a run rather than quietly dropped.

**AC2 is refined, and the refinement narrows what the spike measures.** The start state is a
materialized folder skeleton with zero materialized blobs, not zero materialized items. Both arms
therefore measure blob materialization over a tree the system already knows, which is the question
Q1 asks — and neither arm's wall-clock includes discovery. Arm B's real-world cost includes a
discovery pass this comparison excludes; the decision document states that, because reading Arm B's
figure as its shipping cost would understate it.

**Small files (A2), one host, one macOS build.** Stated as limitations on the decision, not
measured. The committed records exist so the question can be re-answered rather than re-argued.

**The likely outcome is a null gate zero, and that is the finding.** Q1 settled it for planning; R6,
R20 and this plan's start-state work exist so that a null result means "the system does not fill an
already-enumerated subtree" rather than "the harness gave it nothing to fill".
