# SCR-0015 — Settle how recursive offline actually works

**Status:** Triaged — ready to plan (Q1–Q6 settled in `docs/reviews/decisions-SCR-0015.md`) · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P0
**Brief:** `docs/features-to-triage/consumed/SCR-pin-offline-spike.md`

## Summary

A measured spike, not a feature. Build both candidate implementations of "Keep Offline" against
one real Drive account holding a ≥10,000-item, ≥8-deep tree, run each three times under identical
conditions, and record wall-clock, peak extension RSS, 403/429 counts, and duplicate transfers
after a forced kill. The output is a decision document naming the winner and the evidence behind
it, plus the instrumentation that produced the numbers left in the repo so the measurement can be
repeated on a later macOS.

**Arm A (declarative)** marks the pinned root `.downloadEagerlyAndKeepDownloaded`, leaves
descendants `.inherited`, keeps the authoritative pin set in Scrim's own store, and owns no
recursion. **Arm B (imperative)** runs two durable bounded queues — folder discovery and blob
materialization — issuing `requestDownloadForItem` per item.

Nothing user-facing ships from this spike. No Finder action, no menu-bar surface, no settings row.

## Context & evidence

**This is the panel's central disagreement.** `SYNTHESIS.md` §"The three disagreements that change
the build" (1) records it: `claude-local.md` §2.2 argues the declarative route — "mark the folder
`.downloadEagerlyAndKeepDownloaded`, mark descendants `.inherited`, persist the pin in your own
database, and let the system drive materialization at its own pace… you never own a recursion, so
you cannot starve a thread pool or blow memory on a deep hierarchy". `openai-gpt56.md` §1.7 argues
the opposite from the same primitive set: "the public API does not document a recursive 'download
this folder tree' primitive. Therefore, recursive offline support must be an application-level
durable scheduler." `gemini.md`, `perplexity.md` and `xai-grok` all side with the manual queue
(`SYNTHESIS.md`).

**The SDK favours the declarative reading but does not settle it.** `NSFileProviderContentPolicy`
is macOS 13.0+ with cases `.downloadEagerlyAndKeepDownloaded`, `.downloadLazily`,
`.downloadLazilyAndEvictOnRemoteUpdate` and `.inherited` (`claude-local.md` §2.2 table);
`.inherited` is documented as the default policy on every item other than the root, and the eager
policy states the system automatically schedules a download when an inherited item moves into such
a folder. What no source documents is how aggressively — or whether at all — the system
materializes an *already enumerated* subtree when its root's policy changes. That is the single
question this spike exists to answer, and R6 gates the whole of Arm A on it.

**`NSFileProviderNamespacePolicy` is not an option.** `openai-gpt56.md` cites
`materializeEagerly` as a beta answer; it does not exist in the shipping MacOSX26.5 SDK, verified
by grepping the framework headers (`SYNTHESIS.md` disagreement 2). With it gone the choice is
forced to these two arms.

**The asymmetry gives the spike a cheap reset.** `evictItem(identifier:)` on a directory
"recursively evicts the directory's content" and reports `nonEvictableChildren`
(`claude-local.md` §2.3 and line 22, quoting the `NSFileProviderManager.evictItem` reference);
there is no matching fill primitive. `DESIGN.md` builds the product on that asymmetry. The reset is
not quite one call, though: an eagerly-pinned root makes every descendant a `nonEvictable` blocker,
so the pin must be cleared first (SCR-0016 clause 11 states the same ordering for Free Up Space).
R5 carries that sequence.

**Drive economics set a floor the spike should confirm.** The per-user ceiling is 325,000 quota
units/min (`openai-gpt56.md` §quota table, citing Drive's usage-limits guide); the per-method costs
— `files.list` = 100 units, download = 200, `files.get` = 5, `files.update` = 50 — come from
`SYNTHESIS.md`, which lists all four; `claude-local.md` line 22 corroborates the list and download
figures. That per-method table is not in `openai-gpt56.md`'s quota table, which carries the ceilings
only. Pinning *B* blobs therefore costs
*B* × 200 download units; at the corpus floor of *B* = 10,000 blob files (R3) that is ≥2,000,000
units, so ≥~6.2 minutes of wall-clock at the per-user ceiling **before** transfer time. Folders cost
enumeration, not download, which is why the floor is stated per blob rather than per item.
Enumeration is cheap beside it — 100 units per `files.list` page, so ~1,000 units for a 10,000-item
tree if Drive's 1,000-row page maximum applies. The corpus documents that maximum for `changes.list`
(`openai-gpt56.md` line 28) and no source in it states `files.list`'s, so the enumeration number is
an estimate, not a floor. If either arm finishes materially faster than the download floor it has not
materialized the tree, and the run is invalid rather than fast.

**Memory has no documented ceiling.** `SYNTHESIS.md` "What nobody knows": no documented macOS
memory limit for extension processes; the widely-cited 20 MB is iOS-scoped and Apple's DTS declined
to confirm it. `openai-gpt56.md` returns `INSUFFICIENT_EVIDENCE` on any public numeric memory
limit, CPU quota or callback deadline. Peak RSS is therefore measured, not asserted against a
threshold.

**The pin set must stay ours.** `claude-local.md` §2.2 records that Apple's own pinning stores
state in a `com.apple.fileprovider.pinned` xattr and that, per Oakley, "keeping track of pinned
files and the space they occupy is currently not possible" without an exhaustive xattr scan. Both
arms must keep an authoritative, queryable pin set — this is the one requirement the spike does not
let either arm win by dropping.

**Design.** `DESIGN.md` — "Keep Offline is a tracked commitment: a pre-flight size warning,
progress, durable resume across a restart", and Free Up Space and Keep Offline "are not siblings
and must never be styled as a pair". `design/mocks/html/menubar-pinned-roots.html` shows per-root
completion and `settings-offline.html` shows the pin policy; both assume a queryable pin set and
per-root progress. The spike does not build either surface, but R14 measures whether each arm can
feed them, which is the brief's second open question.

## Requirements

1. A spike harness lives behind a dev-only build configuration of `apps/macos`; no spike code,
   entitlement or Info.plist key reaches the shipping app or extension target.
2. The harness uses `com.apple.developer.fileprovider.testing-mode` in that dev-only configuration
   only. Because testing mode is fixed at `add()` and changing it requires removing the domain
   (`SYNTHESIS.md`), the harness adds and removes its own domain rather than reusing a user domain.
3. The corpus is a single tree of ≥10,000 blob files at ≥8 levels of depth in a dedicated Google
   account, generated once by a repo-committed script and left in place between runs (A1, A2). The
   script emits a committed manifest recording the blob count *B*, the folder count, the per-file
   byte sizes and the maximum depth; every downstream expectation is read from that manifest rather
   than recomputed from a run's own output.
4. Both arms run against the same corpus, the same account, the same host, and the same macOS
   build, with no other Scrim domain registered.
5. Each run begins from a fully evicted tree. The reset clears the root's `contentPolicy` back to
   `.downloadLazily` first — an eagerly-pinned root makes every descendant a `nonEvictable` blocker
   and `evictItem` fails `nonEvictableChildren` (`claude-local.md` §2.3; SCR-0016 clause 11) — then
   calls `evictItem` on the root, then **re-establishes the folder skeleton** with
   `requestDownloadForItem` per folder, then confirms zero materialized *blobs* with the folder count
   intact (AC2). The confirmation reads
   the system's own materialization state (`enumeratorForMaterializedItems`, A7), not only Scrim's store,
   because a store the harness writes cannot witness a failed evict. A reset that reports a non-zero
   materialized blob count, a short folder count, or an `evictItem` failure of any kind, aborts the
   run rather than starting it.
6. **Gate zero for Arm A:** the harness first establishes whether setting the root's
   `contentPolicy` to `.downloadEagerlyAndKeepDownloaded` with descendants `.inherited` causes the
   system to materialize an already-enumerated subtree at all. If, after the observation window
   (A3), materialized descendants remain at zero, Arm A is recorded as failing gate zero and the
   decision is forced to Arm B without running the remaining measurements.
7. Arm A persists the pin set (root identifier, item count, byte total, per-item terminal state) in
   Scrim's own store and never relies on an xattr scan to answer "what is pinned and how large".
8. Arm B implements two separately bounded durable queues — folder discovery and blob
   materialization — persisted so state survives process death, issuing
   `requestDownloadForItem(withIdentifier:requestedRange:)` per blob (initial caps in A4).
9. Arm B persists per-item state and its enumeration continuation token inside the same transaction
   that enqueues work, so a kill between enqueue and persist cannot lose or duplicate an item.
10. Both arms skip Workspace-native items (no `md5Checksum`, no `sha256Checksum`, no
    `headRevisionId`; `files.export` capped at 10 MB — `SYNTHESIS.md`) and record them as a
    separate "not materializable" count rather than as failures.
11. The harness records, per run: wall-clock from action acceptance to run completion as A8 defines
    it; peak extension-process RSS sampled at ≥1 Hz; every HTTP 403 and 429 with
    its Drive reason string; total Drive quota units spent by operation type; and counts of items
    materialized, skipped and errored.
12. The harness kills the extension process with `SIGKILL` at 40–60% completion in one run per arm
    that reaches the measurement phase, lets the system relaunch it, and counts duplicate transfers —
    defined as any byte transfer for a
    `fileId` + content version already recorded terminal before the kill.
13. Each arm that reaches the measurement phase runs three times to completion on the identical
    corpus; results are reported as median
    and range, not a single figure. An arm recorded as failing gate zero (R6) never reaches the
    measurement phase and produces no completion runs; that is a recorded outcome, not a shortfall.
14. For each arm the harness records what progress signal is observable to the host app: whether a
    retained `globalProgress(for:)` advances, and whether a per-root completion fraction and
    pre-flight byte total can be computed — the inputs `menubar-pinned-roots.html` and SCR-0008 need.

    **Per-item `isDownloading` / `isDownloaded` transitions are not among them and are not recorded.**
    The header states they are ignored on a replicated extension, "as they can be inferred from the
    result of calls to `fetchContentsForItemWithIdentifier`", so an arm measured through them would
    report the same non-signal whatever it did — a measurement that cannot distinguish the arms is
    worse than none, because it looks like data.
15. The harness verifies after every run that the pin set is queryable for total byte size in both
    arms without an exhaustive filesystem scan.
16. No measurement path buffers a file body in memory: content streams to disk, every enumeration
    is paginated, and local reads are memory-mapped (`SYNTHESIS.md` "design as though a memory limit
    exists").
17. All scheduling, queueing, state-machine and metric-collection logic lives in the UI-free
    `AppCore` SPM target so it is exercisable under `swift test` (`docs/TESTING.md` harness map);
    the extension is a thin shell over it.
18. Raw per-run output is written as machine-readable records committed to the repo (A5), so a
    later re-run on a newer macOS is comparable rather than anecdotal.
19. A decision document is written naming the winning arm, the numbers behind the call, and the
    conditions that would reverse it (A6), and `docs/ARCHITECTURE.md` gains a pointer to it in the
    same change.
20. The decision document records Arm A's gate-zero result verbatim, including the observation
    window used, because a null result there is the most consequential finding available.
21. Where an arm cannot supply a signal `DESIGN.md` requires of Keep Offline — pre-flight size,
    progress, durable resume — the decision document states so explicitly rather than scoring the
    arm on speed alone.
22. Neither arm's code is promoted into the shipping feature by this spike; the winner is
    implemented properly under its own spec.

## Acceptance criteria

- **AC1** — The corpus script produces a tree whose blob-file count is ≥10,000 and whose maximum depth
  is ≥8, asserted by an enumeration count and a depth walk before any run, and writes the manifest
  (R3) whose blob count, folder count and byte total match that enumeration.
- **AC2** — A run's start state asserts **materialized folders equal the manifest's folder count and
  materialized blobs equal zero** under the pinned root, read from the system's materialized set (A7),
  and asserts the reset's `evictItem` returned no error.

  **The start state is two-phase, and the literal "zero materialized descendants" it used to require
  makes gate zero unmeasurable.** `evictItem` on the root makes every directory dataless, and
  `NSFileProviderReplicatedExtension.h` states the system may drop items whose parent is not
  materialized — so a fully-evicted tree can leave the system with no already-enumerated subtree at
  all, and Arm A then returns the null result Q1 predicts **for the wrong reason**: nothing to fill
  rather than a policy that does not fill. The reset therefore evicts and then re-establishes a folder
  skeleton with `requestDownloadForItem` per folder, which materializes one level down and leaves
  children dataless. The cost is stated rather than hidden: neither arm's wall clock then includes
  discovery, which understates Arm B's real shipping cost.
- **AC3** — Arm A's gate-zero result is recorded as a boolean plus the materialized-descendant count
  over time; the decision document contains it.
- **AC4** — Both arms produce three completed runs each, or Arm A is recorded as failing gate zero
  and Arm B produces three.
- **AC5** — Each completed run reports a wall-clock figure, a peak RSS figure, a 403 count, a 429
  count and a quota-unit total, all non-null.
- **AC6** — Each arm's total download quota spend for a completed run is ≥ *B* × 200 units, where *B*
  is the blob count read from the committed corpus manifest (R3) and not from the run's own tally,
  confirming the tree was actually materialized rather than short-circuited.
- **AC7** — For the kill run in each arm that reached the measurement phase, the duplicate-transfer
  count is reported; the target is zero and any non-zero value is itemized by `fileId`.
- **AC8** — After the kill run, every item terminal before the kill is still terminal afterwards —
  no item regresses to pending.
- **AC9** — A query for the pin set's total byte size returns a value in both arms and completes
  without walking the filesystem, asserted by a test over `AppCore`.
- **AC10** — A test asserts Workspace-native rows are counted as skipped, not errored, and that no
  export is attempted.
- **AC11** — A unit test asserts Arm B's enqueue-and-persist is atomic: a simulated failure between
  the two leaves the queue with neither a lost nor a duplicated item.
- **AC12** — Arm B's materialization path streams: a test over `AppCore` downloads a 64 MB fixture
  through it and asserts peak resident growth stays below 8 MB, and a repo check asserts neither arm's
  sources call `Data(contentsOf:)` or `FileHandle.readDataToEndOfFile()` outside a `.mappedIfSafe`
  read. Arm A has no in-process download path, so its memory evidence is the peak-RSS series in R11
  rather than this test.
- **AC13** — Peak RSS sampling produced ≥1 sample/second for the duration of each run, asserted from
  the sample count against the run duration.
- **AC14** — Building and running the shipping (non-spike) configuration succeeds with no
  `com.apple.developer.fileprovider.testing-mode` entitlement present, asserted by inspecting the
  built product's entitlements.
- **AC15** — The decision document exists, names a winner, cites the run records by identifier, and
  is linked from `docs/ARCHITECTURE.md`.

## Out of scope

- Shipping "Keep Offline" as a user-facing action, Finder custom action, or settings row — that is
  the follow-on feature spec that consumes this decision.
- Any menu-bar or progress UI (SCR-0008), badges (SCR-0009), or the context menu (SCR-0010).
- Free Up Space / eviction behaviour beyond using `evictItem` as the run reset (SCR-0016).
- Upload, conflict, and Workspace-doc export paths (SCR-0007, SCR-0011, SCR-0017).
- Tuning the winning arm's concurrency caps for production; A4 values are run parameters, not
  product defaults.
- Byte-heavy corpora, mixed file-size distributions, and bandwidth-bound measurement.
- Multi-account or multi-domain concurrency.
- Any comparison against `NSFileProviderNamespacePolicy` — it does not exist in the shipping SDK.

## Assumptions

- **A1** — The corpus is synthetic and generated into a dedicated throwaway Google account rather
  than measured against a real user's Drive. The brief leaves this open; synthetic wins because the
  tree must be identical across six runs and because a real Drive's Workspace-native share would
  change the blob count between arms. A real-corpus audit of Workspace-file prevalence is a separate
  question `SYNTHESIS.md` raises and this spike does not answer.
- **A2** — Corpus files are small (nominally 4–64 KB) so the measurement isolates scheduling and API
  behaviour rather than bandwidth. This is a deliberate limitation, restated in the decision
  document and in Risks.
- **A3** — Arm A's gate-zero observation window is 30 minutes with the host awake, on AC power, and
  the Finder window for the pinned root closed. Tunable run parameter.
- **A4** — Arm B's initial caps are `openai-gpt56.md`'s stated engineering starting points: 2
  concurrent folder enumerations, 2–4 concurrent blob downloads, 100–500 queued records resident.
  That report labels them `CONFIDENCE:LOW` configuration defaults, not empirical claims; they are
  run parameters here and are not tuned mid-comparison.
- **A5** — Run records are committed as JSON under `docs/deep-research/measurements/SCR-0015/`,
  one file per run.
- **A6** — The decision document is `docs/decisions/recursive-offline.md`; the repo has no
  `docs/decisions/` directory yet and this spike creates it.
- **A7** — **The independent witness is host-side `enumeratorForMaterializedItems` plus
  `NSFileProviderMaterializedSetDidChange`**, not a metrics export. "File Provider metrics export"
  appears once in the shipping SDK — `NSFileProviderDomain.h`, as CloudKit-console telemetry
  retrieved after the fact — and there is no runtime call returning materialized/dataless counts, so
  the corpus citation (`openai-gpt56.md` §metrics) does not describe an API this harness can call.
  The materialized-set enumeration is the right witness for a stronger reason than availability: it
  is owned by the system and observed from the **host** process, so it survives the `SIGKILL` of the
  extension that R12's kill test performs — which is exactly the moment a store the harness writes
  cannot be trusted. Where the system's count and Scrim's own store disagree, the system's is the
  number reported and the disagreement is recorded.
- **A8** — Arm A has no completion callback for a policy-driven materialization, so completion is
  observed rather than reported. A run is **complete** when the materialized-descendant count equals
  the manifest blob count *B* and has held that value across a 10-minute stability window sampled at
  the same ≥1 Hz as RSS. `t_end` for R11's wall-clock is the timestamp of the last observed increment
  in that count, not the end of the stability window. A run whose count stalls below *B* for a full
  stability window is recorded as **incomplete** at its observed count — it is not a completion run
  for R13 or AC4, and its quota spend is reported but not measured against AC6. Arm B uses the same
  definitions so the two arms' wall-clock figures are comparable.

## Decisions (formerly open questions)

Settled 2026-08-15 in `docs/reviews/decisions-SCR-0015.md`. Nothing below blocks planning. This
spike still runs its measurements. It does not choose what ships — that is SCR-0019. Where a
decision and earlier wording disagree, the decision wins.

- **Q1 — already-enumerated eager fill.** No, for planning. The header documents automatic download
  only on move-in of an `.inherited` item, not on a policy change of an existing subtree. Gate zero
  (R6) still runs and is recorded (R20). A surprising yes does not promote Arm A (R22) and does not
  remove SCR-0019's fill.
- **Q2 — Arm A progress vs SCR-0008.** No per-root signal. `globalProgress` is domain-wide and
  additive. Per-root completion is SCR-0019's store counters, rendered by SCR-0008 clause 17. R14
  records; it does not split the winner.
- **Q3 — Arm A vs the 325,000 units/min ceiling.** Do not block. 403/429 is a recorded metric (R11),
  not a pass/fail. Both valid arms spend ≥ *B* × 200 download units against the same ceiling. Rate
  limiting is normal operation, and `DESIGN.md` is explicit that presenting it as an error generates
  support load for a system working correctly.
- **Q4 — `.inherited` across a `changes.list` refresh.** Wrong question. `contentPolicy` is a
  readonly answer, not a setter, and `.inherited` is the default we re-answer on every item we
  return. No re-assertion pass (R7).
- **Q5 — disk-pressure eviction of an eager pin.** No. The eager policy prevents eviction on low
  disk pressure and other triggers — that is what the policy is for. R12's duplicate-transfer
  definition stays kill-scoped. A surprising eviction is SCR-0019 R14's re-drive.
- **Q6 — Finder window as a confounder.** No variant run. A3 closes the window, and that control
  *is* the experiment: opening Finder is user access and cannot be told apart from policy.

## Risks

- **A null gate-zero result is the likely outcome and must not be smoothed over.** If Arm A does
  nothing to an existing subtree, the SDK's documented eager-policy language only covers items
  *moving into* such a folder, and the whole declarative reading collapses. R6 and R20 exist so this
  is recorded as the finding rather than as a failed run.
- **A false Arm A win on speed.** An arm that materializes only part of the tree finishes fast.
  AC6's quota-floor check is what separates fast from incomplete; weakening it invalidates the
  comparison.
- **Small-file bias (A2).** The winner may reverse under large blobs where transfer time dominates
  scheduling. Stated as a limitation on the decision, not measured here.
- **Quota exhaustion during corpus build.** Creating 10,000 items spends units against the same
  per-user ceiling the runs need; a build immediately before a run pollutes the 403/429 count. The
  corpus is built once and left in place (R3) for this reason.
- **Rate limiting is normal operation, not a fault** (`DESIGN.md`). A run that hits 403/429 is a
  data point, and an arm that hits fewer is not automatically correct if it is also slower.
- **Testing-mode entitlement leaking to a shipping build.** It is dev-only and must be stripped
  before TestFlight/MAS (`SYNTHESIS.md`); R1, R2 and AC14 guard it.
- **Six runs across a ≥10,000-item tree is hours of wall-clock**, with a ≥6.2-minute quota floor per
  run before transfer time. The spike is P0 but it is not fast, and a compressed schedule will show
  up as fewer runs and a weaker decision.
- **Measurement on one host and one macOS build.** Nothing here generalizes to macOS 14 or 15
  automatically; the committed run records (R18) exist so the question can be re-answered rather
  than re-argued.
