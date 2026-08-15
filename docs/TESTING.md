# Scrim — Testing Strategy

BP §15 posture: bias toward end-to-end coverage over unit tests; type checking IS a test (tsgo in the gate); tests are part of the feature, never a later sweep. Assert real **data**, not just "it rendered" — a screen full of placeholders passes a naive load test while hiding a broken pipeline.

## Harness map

| Surface | Harness | Run | Covers |
|---|---|---|---|
| `apps/web` | Vitest (`lib/**/*.test.ts`) | `pnpm test` / `pnpm gate` | pure `lib/` logic. Today: `lib/site.ts`'s two honesty rules — artifact mode needs the flag **and** a URL, and the compatibility line is withheld in holding mode whatever is configured (R19/R20) |
| `apps/web` | Playwright (`e2e/`) | `pnpm --filter web test:e2e` | golden-path flows; build suites with the acceptance-e2e skill. **Not reached by `pnpm test`** — see below |
| `apps/macos` | XCTest over SPM `AppCore` | `cd apps/macos && swift test` | UI-free app logic (keep AppMain a thin shell) |
| `apps/macos` | XCTest over SPM `AppUI` | `cd apps/macos && swift test` | SwiftUI screens and their copy. Views live in the `AppUI` SPM target, not `AppMain`, so `swift build` compiles them — a view written into `AppMain` is only ever built by Xcode and ships outside the gate |
| `apps/macos` shared store | XCTest over SPM `SyncStore` | `cd apps/macos && swift test` | schema, migrations, the transfer queue, role discipline, WAL bounds, credential audit, domain purge, the durable account record ([SPM] lane only — see below) |
| `apps/macos` composition | XCTest over SPM `AppComposition` | `cd apps/macos && swift test` | SCR-0020's two roots. The host graph is built for real over a temp directory — the root takes a locator precisely so it is constructible with no signing, no App Group and no registered domain — and the extension's assembly is driven through the designated initialiser `init(domain:)` delegates to. The reachability gate lives here: it discovers the composed types from the sources' `- Composition:` markers and asserts them against an inventory taken from the **objects the roots construct**, with a deliberately unreferenced fixture as the negative control. A grep for `Type(` is what found the defect and is defeated by the first factory |
| `apps/macos` File Provider extension | `swift build` type-checks it; XCTest asserts its target wiring | `cd apps/macos && swift build`, then `swift test` | The extension's principal class is an SPM target *as well as* an Xcode target (`Sources/FileProviderExtension`) so the gate compiles it — the Xcode target builds the same sources and does not link the SPM product, so nothing is built twice into one binary. Whether the domain actually mounts is device work |
| `apps/macos` FileProviderUI extension | same arrangement | `cd apps/macos && swift build`, then `swift test` | SCR-0010's third process (`Sources/FileProviderUIExtension`, `ScrimFileProviderUI`). `FileProviderUI` resolves on the bare toolchain, so the class that decides what each Finder sheet does — and how the request terminates — is compiled by the gate. Its *decisions* live in `AppCore`'s `UIActionCoordinator`, which the suite drives directly; the system instantiating an `FPUIActionExtensionViewController` needs a registered domain and is device work |

### The web suite is not in the repo-wide `test` target, deliberately and visibly

`pnpm -r --if-present test` does **not** run Playwright. `apps/web`'s `test` script is a placeholder
that echoes a TODO, so a repo-wide `pnpm test` is green whether or not the marketing site works.

That is the right default — the suite builds the app and starts a server, which is far too slow for
a target run on every change — but it is exactly the shape of gap that lets a green run mean less
than it looks. It is written down here so the reader knows the boundary rather than inferring the
wrong one:

- **`pnpm test` (= `turbo run test`) covers:** `apps/web`'s vitest lane. It does **not** run the
  Swift suites — those are `cd apps/macos && swift test`, and no JS task shells out to them.
- **`pnpm --filter web test:e2e` covers:** the marketing page's rendered behaviour, accessibility
  and theme assertions. Run it before merging anything that touches `apps/web`, and after a batch
  of unrelated merges — it was run on 2026-08-15 at 33 passed / 2 skipped with eight items merged
  since the last time apps/web itself changed.
- **Nothing covers** all three together, because nothing needs them together.

**The unit lane this note used to wish for now exists** (2026-08-15). The section previously said
*"if a fast unit lane ever exists for `lib/`, it belongs in `test`"* — and until then `apps/web`'s
`test` script was `echo 'unit tests: add vitest for pure lib/ logic (BP §15)'`, so
`pnpm -r --if-present test` exited 0 having run nothing. The goal harness's `tests` gate accepted
that, and its other clause (">=1 test file exists") was satisfied by the Playwright specs, so the
whole gate was green end to end without executing an assertion.

Two things had to change, and the second is the one that is easy to miss: the script became
`vitest run`, **and** `test` was added to the pre-push hook and to `pnpm gate`, which ran only
lint/typecheck/build. `turbo.json` had declared a `test` task all along and nothing invoked it. A
test script, a task and a gate that does not call it is three things that each look present while
the composition does nothing.

The vitest config includes `lib/` only. `e2e/` uses the same `.spec.ts` suffix, so a default glob
would load `@playwright/test` outside a Playwright runner and fail in a way that reads as a product
defect. `server-only` is aliased to an empty module for the unit run alone — it throws by design
outside a server component — and the real guard is untouched everywhere else.

## Finder custom actions: what the gate can and cannot see (SCR-0010)

The Finder context menu is decided by strings in two `Info.plist`s the compiler never opens, and
**every way one of those strings can be wrong is silence** — a missing predicate hides the action, a
malformed one hides the action, a `userInfo` key nobody published makes the comparison nil and hides
the action, and the wrong plist nesting hides all seven at once. So the arrangement is the
`packages/design-tokens` drift-check applied to a plist:

- `Sources/AppCore/Actions/ActionCatalog.swift` is the **one** list of actions, and
  `ActionDeclarationTests` asserts set-equality against both committed plists in *both* directions,
  plus rule-for-rule and name-for-name equality. It refuses to run on a bundle that yielded zero
  actions, because a parser looking at the wrong key reports a clean tree.
- **Rules are built from `ActivationRule`, which cannot express `== NO`.** An unpublished `userInfo`
  key is nil and `nil == NO` is false, so that spelling hides Keep Offline on every item the pin
  engine has not reached — which is every item today. Measured on this toolchain, 2026-08-15:
  absent-key `== NO` evaluates false, `!= YES` evaluates true. `ActivationRuleEvaluationTests`
  carries a specimen with **no `userInfo` at all** and a control proving the two spellings differ.
- **AC2 needs an Objective-C shim.** `NSPredicate(format:)` raises `NSInvalidArgumentException` on a
  malformed format string and Swift cannot catch an `NSException`, so "assert it does not throw"
  either crashes the test process or passes vacuously. `Sources/PredicateExceptionShim` is the
  `@try`/`@catch`, and its positive control feeds it a deliberately broken rule.
- **What no off-device test can see**, in `ActionDeviceLaneTests` as explicit skips with reasons:
  whether the system agrees with the plist nesting (the only precedent is Nextcloud's shipping
  FileProviderUIExt plist; Apple's sample shows the key without its context), whether
  `NSExtensionFileProviderActionName` resolves a key through `InfoPlist.strings`, whether
  `NSPasteboard.general` is writable from the `fileproviderd` sandbox, whether
  `extensionContext.open` launches a browser from a view service, AC12's process-list half, AC13's
  signed-binary half, and Q6's grouping question.
| `apps/macos` search (SCR-0013) | XCTest over SPM `AppCore`, plus a source scan | `cd apps/macos && swift test` | `NSFileProviderSearching` is macOS 26+ and macOS-only, so the framework never reaches the tested layer: the run loop delivers through `SearchResultSink` and every decision — query translation, the slice to `maximumNumberOfResultsPerPage`, paging, the budget, the single rate-limit retry, insert-if-absent — is asserted against doubles at the macOS 14 deployment target. `swift build` **is** the 14.0 gate (it compiles every source at that target, so an ungated macOS 26 symbol fails the build rather than a user's Mac), and `SearchGatingScanTests` fails if the target is raised or a search declaration loses its `@available`. Three checks do run against the real framework on a macOS 26 host and skip below it: the domain factory's `supportsStringSearchRequest`, the observer adapter, and the principal class's `searchEnumerator(for:)` |
| `apps/macos` recursive-offline spike (SCR-0015) | XCTest over SPM `PinSpike` | `cd apps/macos && swift test` | The measurement protocol and its verdict function. `#if SCRIM_PIN_SPIKE`-gated and depended on by nothing that ships, so `swift test` compiles it and Release compiles it to nothing. See the lane note below for what it cannot assert |
| `apps/macos` thumbnails (SCR-0012) | XCTest over SPM `AppCore`, plus two source scans | `cd apps/macos && swift test` | Every thumbnail decision lives in `Sources/AppCore/Thumbnails/` behind injected collaborators, so AC1–AC13 and AC15–AC17 pass with only `AppCore` built; only `ThumbnailExtensionWiringTests` links the extension target, and a scan fails if a second file starts to. Two structural checks carry the criteria a behavioural test cannot: **the disk-cache key and the URL builder take no size argument** (no documented Drive parameter requests a thumbnail at a chosen size, so keying on `requestedSize` would fragment the cache by a value Finder chooses and we cannot influence — a scan over the module for `CGSize`/`requestedSize` is what makes that unfakeable), and the extension's `fetchThumbnails` body carries no branch on HTTP status, size, host, cache state or concurrency. `scripts/run-thumbnail-tsan.sh` runs AC11's 200-item concurrency batch under `--sanitize=thread` on demand — out of the ordinary gate because an instrumented rebuild costs minutes |

| `apps/macos` conflicts (SCR-0017) | XCTest over SPM `AppCore` + `SyncStore`, plus two source scans | `cd apps/macos && swift test` | Everything above the sequencer is pure and runs here: the decision table (clauses 1–3, 13, and the `beforeFirstSyncComponent` row), the naming function under a pinned `en_US_POSIX` locale, the streaming checksum, the three-step `Keep mine` plan, and the delta-driven close. The ordering itself — clause 8's "copy committed before the handler returns" — is asserted twice, in `ConflictSequencerTests` and again at the callback in `LocalChangeConflictBranchTests`, and both assert **what survives** rather than what was sent: the conflict-copy upload *is* a Drive write and is the thing being stubbed. Two scans: `ConflictHonestyScanTests` (clause 21 / AC15) over the conflict sources, `docs/MARKETING-FEATURES.md` and `apps/web`, and `LocalChecksumTests`' structural check that no whole-file read enters the hashing path |

## The [SPM] / [ENTITLED] split (macOS shared store)

`SyncStore`'s acceptance criteria come in two lanes and the difference is load-bearing:

- **[SPM]** runs under `swift test` against a temp directory. It proves schema, queue, paging, role
  and API behaviour.
- **[ENTITLED]** needs signed, sandboxed bundles carrying `com.apple.security.application-groups`
  and a real App Group container, because the mechanic under test — WAL across sandboxed processes
  needing write access to the *directory* — is sandbox-mediated. **An [ENTITLED] criterion asserted
  from an SPM helper is a failed criterion, not a passed one.**

The entitled tests are committed and explicitly skipped, each naming why
(`Tests/SyncStoreTests/ConcurrencyTests.swift`). `scripts/run-wal-spike.sh` drives the three-process
topology and refuses `--entitled` rather than running the unsandboxed helper under an entitled label;
`docs/spikes/SCR-0001-wal-spike.md` records what has and has not been measured. When reviewing a
claim that the concurrency criteria pass, check *how* they ran.

Two checks live outside `swift test` because XCTest cannot express them:

- `scripts/check-host-role-negative-compile.sh` — type-checks a committed fixture that attempts a
  host-role sync-state write and **requires the compiler to reject it**. It also fails if the compile
  fails for the wrong reason. Driven from `RoleDisciplineTests`, so the gate covers it.
- `scripts/run-wal-spike.sh` — on-demand multi-process load, not part of the gate.

## macOS opt-in lanes

Two kinds of check are present but skipped by default, each naming its reason in the skip
message rather than being deleted:

- **Device-verified criteria** (SCR-0002 A14/A15; SCR-0004 AC4a/AC5/AC10b and R5's rendered sidebar
  string; SCR-0008 AC1/AC7/AC14/AC17 and its B2 measurement; SCR-0014 AC12/AC14's real kill and
  its `reimportItems` behaviour) need a reboot, a signed build with a
  string; SCR-0008 AC1/AC7/AC14/AC17 and its B2 measurement; SCR-0013 AC1/AC13a and AC21's device
  half; SCR-0012 AC14 and the five other device facts in `ThumbnailDeviceLaneTests`) need a reboot,
  a signed build with a
  real team prefix, the File Provider testing-mode entitlement, a registered domain, or a real
  Google account. They are `XCTSkip`ped and recorded in the owning plan's manual checklist.
  **SCR-0004 AC5 is the one to watch**: it is not a regression test but the experiment that settles
  whether re-adding a live domain updates it or throws, and the reconciler's display-name arm is
  built on the unverified reading.
- **SCR-0017's live-domain half.** Five things about conflicts cannot be observed off a device and
  none of them is written as a passing test here: **AC1** (a real concurrent edit producing two
  files, neither a mix), **AC2 layer (b)** — atomic saves from TextEdit, Preview and one Office app,
  which is R3's only real guard because a synthesised write cannot reproduce a checksum that is
  absent or stale for a class of files — **AC6**'s case-variant siblings in Finder with no
  `filenameCollision` raised, **Q6**'s measurement of how long the `modifyItem` handler may be held
  open against clone size (R7: the ordering has no time bound and this project does not invent one),
  and whether macOS 26 passes `NSFileProviderModifyItemFailOnConflict` at all now that the Info.plist
  key ships. The feature does not depend on that last one: the retention clause 8 needs comes from
  the header's rule that any other error is transient and causes a retry.
- **SCR-0014's two parked criteria.** AC7's admin half needs an administrator account and a
  populated system log store — `OSLogStore.local()` "requires permission from the system. The
  caller must be run by an admin account" (`Store.h:71`), so a standard-account run cannot assert
  it. R22's duplicate-matching arm is not implementable in this build at all: `createItem` returns
  `NSFeatureUnsupportedError` by SCR-0004's design and the item store a matcher would consult is
  SCR-0005/0006/0007's. Both are committed as skipped tests naming the reason
  (`Tests/AppCoreTests/Diagnostics/`), and R22's carries forward to whichever spec implements
  `createItem`.
- **`SCRIM_LOOPBACK_LIVE_TEST=1`** binds a real `127.0.0.1` listener for the OAuth loopback
  round trip. Off by default: binding a listening socket can raise a firewall prompt, and a
  gate that can hang is worse than one that skips.
- **`SCRIM_MEMORY_CURVE=1`** runs SCR-0005 AC6, the enumeration memory curve
  (`Tests/AppCoreTests/Enumeration/MemoryCurveTests.swift`). Off by default because it enumerates a
  220,000-item synthetic corpus and takes about 70 s. It carries a **positive control** — the same
  instrument pointed at an enumeration that deliberately keeps every page — because a memory
  measurement whose failure mode is "it saw nothing and reported a flat curve" proves nothing on
  its own. Measured 2026-08-15: the shipping enumerator held 278 KB at 10,000 items and 557 KB at
  100,000, against a control holding 6.9 MB then 65.7 MB — 0.85% of what an accumulating
  enumeration holds, and a marginal cost over the extra 90,000 items of about 3 bytes per item.

  **The 15% bound is not met (the ratio is 2.0) and the assertion is deliberately left where it
  is**, but not for the reason first recorded here. An out-of-family review corrected two claims:
  the residual is *not* identified as SQLite's page cache — 278,528 and 557,056 are exactly 17 and
  34 **16 KB VM pages**, which is how `phys_footprint` quantizes on Apple silicon, and every 16 KB
  multiple is also a 4 KB multiple, so the page-size arithmetic identifies nothing. And the pager
  cannot *be* that residual: this machine's libsqlite3 is built with a 2,000-**page** default cache
  (8 MiB), and 10,000 rows plus three secondary indexes would touch megabytes, not kilobytes.

  What actually makes the bound unmeetable is the instrument: **15% of 278,528 B is about 42 KB,
  under three 16 KB VM pages**, so `phys_footprint` cannot resolve a bound that tight however flat
  the enumerator is. Clause 11's real property — holds a page, not a container — is the one the
  positive control tests, and it passes decisively. Recorded as a partial with its numbers rather
  than relaxed to fit, and the correct replacement assertion is a follow-up in `ORCHESTRATOR.md`.
- **Criteria waiting on a captured artefact or an OS behaviour** (SCR-0018 AC2b, AC9, AC10). These
  are skipped for a different reason from the device lane: not "needs hardware" but "asserting it
  here would assert our own fixture back at us". AC2b needs a 403 captured from a live Drive
  account under real storage exhaustion, because no storage-exhaustion `reason` string appears
  anywhere in `docs/deep-research/` and inventing one would pass while the shipping classifier
  misroutes a real 403 — the highest-consequence bug in that feature. Its cached-quota fallback is
  asserted unskipped in its place. AC10's real-eviction half and AC9's live repair round trip are
  the two the OS will not perform on demand.

**A skipped criterion must not leave the behaviour untested.** Where one is skipped, its
covering-but-weaker assertion runs unskipped and says so in the skip message — the pattern to copy,
rather than skipping a criterion and leaving a hole where a gate should be.
  100,000, against a control holding 6.9 MB then 65.7 MB. The criterion's 15% bound is **not met**
  (the ratio is 2.0) and the assertion is deliberately left where it is: the residual is SQLite's
  page cache growing with the row count, quantised to 4 KiB pages, and separating that from the
  enumerator needs a fresh process per corpus size. Recorded as a partial with its numbers.
- **`SCRIM_FETCH_MEMORY=1`** runs SCR-0006 AC4, the download footprint
  (`Tests/AppCoreTests/Fetch/FetchDeviceLaneTests.swift`). Off by default because it streams a
  5 GB and then a 10 GB body to disk and needs ~16 GB free. The property it pins is that the
  footprint is **flat in file size**, not that it sits under a number: both bounds (64 MB over
  baseline, ±10% between the two sizes) are declared starting values — `claude-local.md` §6.3
  carries `<CONFLICTING_EVIDENCE>` for any macOS File Provider memory ceiling and `<MISSING_DATA>`
  for throughput. It measures the harness process hosting `ContentFetcher`; footprinting the real
  extension process is device-only and is not claimed.

## The fetch path's structural gates (SCR-0006)

Two of SCR-0006's rules cannot be a type or a measurement, so they are asserted over the sources in
`Tests/AppCoreTests/Fetch/FetchSourceScanTests.swift` — and both scans **strip comments before
matching**, because every file on that path documents the APIs it must not use, and a raw-text scan
would fail on its own explanation of why it passes:

- **Nothing on the fetch path buffers a body** (clause 4) — no `URLSessionDataTask`, no
  `Data(contentsOf:)`, no `readDataToEndOfFile`. Structural rather than measured, because a
  byte-count assertion passes just as happily on an implementation that buffers. Its positive
  control is that the scan still sees a `URLSessionDownloadTask` somewhere on the path.
- **Neither the fetch path nor the extension names a process temporary directory** (AC2) —
  `NSTemporaryDirectory()` works on a single-volume Mac and fails on an external-volume domain, a
  bug that passes every developer machine. The staging directory is injected, and `StagingTests`
  mounts a **RAM disk** so the volume assertion is about a volume rather than about a path;
  comparing against `temporaryDirectoryURL()` itself would be a tautology. If `diskutil` refuses,
  that half skips with its reason named rather than silently weakening.

`ContentFetcherTests` asserts the pie *moves*: the byte counts KVO saw **during** the transfer, not
the reading taken at completion. Measured by mutation on 2026-08-15, disconnecting the byte
callback still leaves the completion-time reading at the full size, because the success path sets
the final count on its way out — so the intermediate-values assertion is the only one that fails
when the progress stops advancing.

## Checks that read the tree rather than the code (SCR-0008)

Three of SCR-0008's criteria are rules a type system cannot express, so they are asserted over the
sources and over the String Catalog. Each one carries a **positive control**, because the failure
mode of a scan is that it reads nothing and reports a clean tree:

- `SourceScanTests` — no Swift file under `apps/macos/Sources` carries a colour literal (AC18) and
  no file in this feature calls `getService` (AC5a). Exactly two files are exempt from the first,
  both generated from `packages/design-tokens/src/tokens.mjs`:
  `AppUI/Generated/DesignTokens.swift` (SwiftUI colours) and
  `AppCore/Generated/DesignTokenValues.swift` (the `#RRGGBB` strings the OAuth loopback page
  serves to a browser).
- `MenuBarCopyTests` — `CopyLint` over `Localizable.xcstrings` (AC16), plus the review's extension:
  `free up space` in the same string as `keep offline` / `make available offline`. It is a substring
  guard and catches regression; whether copy *implies* that quitting stops sync is a `design-review`
  judgement recorded there.
- `MenuBarDeviceLaneTests` — the app declares no termination hook at all, which is clause 2's
  assertable half.

## Checks that read the bundle rather than the code (SCR-0009)

The Finder decorations are half Swift and half `Info.plist`, and the plist half is the one whose
failure mode is silent — a badge UTI that does not conform to `com.apple.icon-decoration.badge`, or
that is declared in the host app rather than the extension, produces **no badge and no error**, at
runtime, on a device. `DecorationDeclarationTests` therefore asserts against the committed files
rather than against Swift constants, and its two load-bearing assertions are the ones a
bundle-agnostic parse would miss: that `project.yml` binds `Signing/Info-Extension.plist` as
`ScrimFileProvider`'s `INFOPLIST_FILE`, and that `Signing/Info-App.plist` declares neither UTI.

`DecorationArtworkTests` reads the asset catalog for the same reason in the other direction: the
no-colour-literal source scan above reads `.swift`, so an `.xcassets` is the one place in the repo
allowed to carry a brand colour and, without this suite, the one place nothing checks. It holds the
`DESIGN.md` shape rule as far as a machine can — the two badges are different primitives, not one
primitive in two colours — and leaves the legibility judgement to AC9's greyscale contact sheet,
which is a human gate.

`ItemDecorationsTests` covers the wiring rather than the decision. An emit path that forgot to
resolve returns an item with no decorations and no error, which from outside is indistinguishable
from an item with nothing to show, so all three emit paths (folder enumeration, the working set,
`enumerateChanges`) are driven through the real observer protocols.


**The String Catalog is read at runtime, deliberately.** Measured on Swift 6.3.3 (2026-08-15):
SwiftPM copies an `.xcstrings` into the resource bundle verbatim and does **not** compile it, so
`String(localized:bundle: .module)` resolves every key to itself under `swift test`. `StringCatalog`
parses the JSON instead, which keeps one artefact for the app and the gate and makes a missing key
visible rather than shipping a key as UI text.

## The upload path (SCR-0007)
## The measurement spike's lane (SCR-0015)

`PinSpikeTests` covers a different kind of thing from the rest of this harness: not "does the
feature work" but **"would this measurement lie"**. Every test there is a defect that produces a
clean-looking number, because a spike that crashes is obvious and a spike reporting four minutes
over a tree it never touched is not.

Three of them are worth knowing about by name:

- **The floor cannot be self-computed.** `SpikeCorpusManifest` has no memberwise initialiser —
  `init(from:)` is the only route in — and `SpikeRunValidity.assess` takes a manifest rather than an
  integer, so *B* comes from the committed corpus manifest and from nowhere else. The test drives a
  run claiming 50 blobs' worth of spend against a 10,000-blob manifest and asserts it is **invalid**,
  with a positive control that a full spend over a full tree is complete. This is the defect an
  out-of-family review found in AC6: a floor of `itemsSeen × 200` passes on a tree nothing touched.
- **The witness is never the store.** A run whose store claims everything materialized and whose
  system witness claims nothing is **incomplete**. The verdict function has no path that reads
  `SpikeStore` for materialization.
- **The transfer log is asserted durable against a real `SIGKILL`.** `ScrimPinLogProbe` is a second
  OS process that writes 200 records and kills itself with the log still open — no `deinit`, no
  close, no atexit flush. Mutation-checked on 2026-08-15: a buffering implementation fails it. It
  passed the mutation at first, because the probe's `do` block let the log deinit *before* the kill,
  which is a clean close; that is fixed, and it is the reason the kill lives inside
  `withExtendedLifetime`. If this log can buffer, R12's duplicate-transfer count is always zero and
  AC7 reads as a perfect result on a harness that cannot see a duplicate.

**What the lane cannot assert, and does not claim to.** Extension RSS, `SIGKILL`-and-relaunch of a
real extension, `evictItem` against the real framework, and system-driven materialization are all
device work: they need a signed build with a real team prefix, the testing-mode entitlement, a
registered domain and a real Google account. `apps/macos/scripts/run-pin-spike.sh` **refuses**
rather than emitting a run record when any of those is missing — a record from a harness that
measured nothing is worse than no record, because it is read later as evidence.
`docs/decisions/recursive-offline.md` records the state, and it currently names no winner.

Two checks live outside `swift test` for the usual reason:

- `scripts/check-release-excludes-spike.sh` — AC14's built-product half. The file half (`#if`
  gating, no shipping target depending on `PinSpike`, the Debug-only build condition, Release
  entitlements) is asserted in `SpikeSourceScanTests`; this one reads the signed artefact. It
  captures `codesign -d --entitlements` output *before* matching, because `set -o pipefail` plus
  `grep -q` closing the pipe early has already turned this exact check shape into a silent pass
  elsewhere in this project.
- `scripts/run-pin-spike.sh --preflight` — verifies the committed manifest against AC1's floors and
  runs the verdict-function suite before anything is spent.

## The eviction engine (SCR-0016)

`Tests/AppCoreTests/Eviction/` covers the run engine, the taxonomy, the cache ceiling and the
attribution of a shrink nobody explains. Three shapes are worth knowing before adding to it:

- **The doubles model one system, not two.** `RecordingEvictor` and `BoxedMaterializedSet` share a
  `MaterializedSetBox` the evictor mutates and the observer reads, so a fake can evict siblings and
  *then* fail — which is Apple's documented behaviour ("the system may have evicted other
  materialized items, based on the traversal order") and the partial outcome the whole feature
  exists to report. A fake that only succeeded or only failed wholesale could not produce it.
- **Counts come from the enumeration, never from the call log.** `itemsEvicted` and `bytesFreed`
  are asserted from the closing materialized set, because the call log would count a call that
  threw. AC4's fixture perturbs free disk space mid-run for the same reason: a free-space-delta
  implementation agrees with the correct one in any fixture where nothing else moves.
- **Every cap assertion carries a control that does not cap.** An engine that gives up after one
  pass "terminates", and one that always reports `.capped` satisfies a `.capped` assertion — so
  each cap test runs the same fixture without the blocker and asserts `.completed` in fewer passes.

**Clause 1's gate is two gates, and the first is deliberately stronger than the criterion asks.**
AC9(a) describes a filesystem shim; a shim only catches calls that go *through* it, so
`EvictionSafetyGateTests` runs a real pass against a directory of real files and asserts every file
and every byte length survives — that fails on a removal by any route. AC9(b) is the source scan
over `Sources/AppCore/Eviction/`, `Sources/AppUI/Eviction/` and the two `SyncStore` eviction files,
matching `removeItem` / `unlink` / `truncate` / `ftruncate` **as calls** rather than as substrings:
the first form failed on the engine's own `scopeTruncated` flag, and a rule that has to be exempted
stops being read. Both scopes are the module only — those APIs stay legitimate elsewhere in
`apps/macos` for user-initiated delete, temporary files and domain teardown.

**Device-gated and skipped, not dropped** (`EvictionDeviceLaneTests`): AC10 (a Finder invoke names
exactly the two blockers, with the remaining descendants read from `enumeratorForMaterializedItems`
rather than from `isDownloaded`, which a replicated extension ignores), AC11 (Free Up Space on a
pinned folder clears the pin and then evicts) and AC12(b) (pinned roots survive a system eviction —
a measured check with a written result, because filling a boot volume does not deterministically
evict this domain). AC12(a), the attribution logic including the two zeros that stop a remote or
local delete being blamed on macOS, is automated and needs no disk-pressure fixture.

## The two reachability gates (SCR-0020, and the 2026-08-15 audit)

Nineteen features merged green while the app mounted nothing, because every long-lived coordinator
was constructed at **zero** sites. Two gates now stand against that, and they answer the same
question at different layers.

**`AppCompositionTests.ReachabilityTests` — actors.** Every `public actor` under the source roots
must carry a `- Composition:` line in its own doc comment: `host` or `extension` when a root builds
it, `none - built by X` when something else does and names what, `unreachable` when nothing does.
Marked types are then asserted, in both directions, against an inventory taken from the objects the
**real roots construct** rather than from a list of literals.

The classification requirement is the load-bearing half and was added after the original gate went
green over five unbuilt coordinators. Both original assertions compare *marked* types against
*built* ones, so an unmarked type is in neither set and cannot fail either. Requiring a
classification is what makes an omission visible.

**`AppUITests.SurfaceReachabilityTests` — views.** A `View` is a struct, so the actor gate cannot
see one. Every public view must be constructed somewhere in `Sources/` or appear on an explicit
`knownUnreachable` list; the list can only shrink, and a view left on it after being wired fails
too. It found 15 of 39 public views that nothing constructs.

Three things both gates do deliberately, each bought by a failure:

- **Construction inside the declaring file counts.** Excluding it made five views read as dead when
  a neighbour builds them, and a gate that over-reports is ignored as fast as one that is silent.
- **The known-unreachable lists are explicit, never derived.** A derived list absorbs a new defect
  silently; an explicit one makes the next addition a visible edit.
- **Constructed is not driven.** Both gates answer "does a root build this", which is weaker than
  "does it run" — a graph that builds a coordinator and never calls it satisfies them completely.
  `CompositionRootTests` asserts the calls separately, through `runLaunchTasks()` rather than by
  invoking the method under test directly, because the first version of each of those tests passed
  with the launch-path call deleted.

## Rules of the harness

`Tests/AppCoreTests/Upload/` covers `createItem`, `modifyItem`, `deleteItem` and the resumable
path. Two things about its shape are worth knowing before adding to it:

- **Most criteria are assertions about the requests that were made**, not about what came back. A
  rename must carry no `uploadType`; a replayed create must issue no `files.list`; a Move to Trash
  must issue no `deleteItem`. `RecordingDriveWriter` answers the first kind and
  `RecordingUploadTransport` plus `DriveWriter` answer the second, at the level of the composed
  `HTTPRequest` — `DriveWriteRequestTests` is where `supportsAllDrives` is proven on every verb,
  which nothing else would catch until a user with a Shared Drive hit it.
- **A byte total cannot tell a resume from a restart.** A full restart after a 40% drop totals 1.4×
  the file, so the offset's *provenance* is what is asserted: it advances only from a server
  `Range`, and a `308` with no `Range` header means zero bytes received. The ≤1.05× total and the
  `md5Checksum` match are device work.

`UploadSourceScanTests` and `apps/macos/scripts/check-no-file-watchers.sh` are the same rule twice:
no FSEvents/kqueue watcher in the extension target or the upload engine (R26). The script runs from
`scripts/build.sh`, so a build that never runs the suite still fails, and both refuse to pass when
they read fewer files than the tree holds. The scan is scoped to file watchers rather than to the
bare word `DispatchSource`, which would ban the GCD timer the upload backoff uses.

`UploadDeviceLaneTests` parks eight criteria with the reason named: AC1, AC2(b)/(c), AC3, AC5/AC6's
counting half, AC11(a)/(b), AC13's `footprint` measurement, AC12's conditional cap half — which by
decision does not gate — and R11's flagged 429 carve-out, which is inference rather than a quoted
rule and inverts if a live 429 contradicts it.

## Rules of the harness
## Google Docs, Sheets and Slides (SCR-0011)

Every refusal this feature makes is spelled as a success, because the framework has no vocabulary
for "not a file" — so its tests assert the *shape of the success* rather than the absence of an
error, and each one names the destructive neighbour it exists to rule out.

- `WorkspaceItemTests` — classification, the stub bytes, the two version components, the item
  shape, and clause 12's write rejection. The rejection test asserts **five** things together, and
  the load-bearing one is `error == nil`: a test asserting only "no conflict copy" passes on an
  implementation returning `excludedFromSync`, which the header says downloads the item and then
  issues `deleteItem` — deleting the user's Google Doc from Drive.
- `WorkspaceStubProviderTests` — clause 9. `isFinished`, never `totalUnitCount ==
  completedUnitCount`: measured on this toolchain (2026-08-15), `Progress(totalUnitCount: 0)`
  reports `isFinished == false` and `fractionCompleted == 0.0`, so a 0/0 progress satisfies the
  equality while being an *unfinished, 0%* progress. "Zero outbound HTTP" is asserted structurally
  — the provider holds no transport, token provider or Drive client — because a recorded count of
  zero passes on an implementation that made a request and dropped the answer.
- `ExportTests` — the matrix, the family resolution, and the ceiling in three cases. The 500 case
  is the one that matters: without it, a mapper returning the 10 MB message for everything passes.
  The overrun is proved on a document *well* past the ceiling, because one byte over lands on the
  last chunk's callback and leaves nothing to cancel.
- `ShortcutResolutionTests` — the cache and its three invalidation triggers, plus the store-reopen
  case, without which an implementation that re-resolves on every launch passes every freshness
  assertion. Clause 23 is asserted on **both** halves: the header scopes `symlinkTargetPath` to
  `public.symlink`, so a path set on any other content type produces no symlink at all.
- `OfflineSelectionTests` — clause 13's arithmetic, including the Workspace-only selection that is
  a plan with zero downloads and something to say rather than an empty plan.
- `WorkspaceDeclarationTests` — the export path names no buffering API, and `Info-App.plist`
  carries five **imported** UTI declarations and exports none.
- `WorkspaceDocsCopyTests` — the copy lint. **It bans the promise, not the word.** The spec already
  corrected a draft that banned the substring "offline", which would have made the shipped menu
  fail its own lint; "download" carries the same trap, because "A Google Doc has no file to
  download" is the truest sentence in the feature. A string is a violation when a promise term
  appears in a sentence with no negation before it, and capital-D "Downloads" is read as the macOS
  folder rather than the verb. The test drives the lint with strings that must fail as well as the
  catalogue that must pass, and asserts the audited set names every `public static` string in
  `WorkspaceDocsCopy` — a gate that skips whatever was added last is not a gate.

**Device-gated and not asserted here:** that an *imported* UTI's description renders as "Google
Doc" in Finder's Kind column (measured 2026-08-15, `UTType(importedAs:conformingTo:)` returns the
right identifier under `swift test` but reports `conforms(to: .data) == false`, because the test
host has no declaration and LaunchServices is where conformance is registered — so the conformance
is asserted against the plist instead); LaunchServices behaviour with Google Drive for desktop
installed; whether a Terminal write reaches `modifyItem` once `AllowsWriting` is dropped; whether
`NSSavePanel` presents from a FileProviderUI extension; and predicate evaluation against `userInfo`,
which needs a registered domain.

## The pin engine (SCR-0019)

`Tests/AppCoreTests/Pins/` covers the pin set, the fill and the reconciliation. Three shapes in it
are worth copying rather than reinventing:

- **The doubles record; they do not stub.** What this feature has to be right about is which call it
  made and in what order — the working-set signal's *argument*, folder-before-child request order,
  and that no request goes out for an identifier the system has never enumerated. `RecordingRequester`
  **fails the test** on an unknown identifier rather than throwing something the engine could catch,
  because a swallowed error looks exactly like progress from outside.
- **The negative is the criterion.** `materialized` is asserted by driving a fill to completion with
  every request reporting success against an *empty* system materialized set, and requiring that no
  row moved. Written the obvious way round it would pass against an engine that trusted its own
  downloads, which is the defect the rule exists to prevent.
- **Every "unchanged" assertion carries a positive control in the same test.** The blocked branch's
  zero rows are asserted against the confirmed branch's non-zero count, in one test, over one
  fixture. `review-SCR-0010.md` finding 8 found four criteria comparing an empty pin set with
  itself, all of which would have gone green the day the fixture was written.

Expected totals for the pre-flight come from `PinFixtures.Manifest`, whose byte and item totals are
**written out by hand** (A2). A test that summed the fixture with the code under test would assert
only that the code agrees with itself.

**Device-gated and skipped, not dropped** (`PinDeviceLaneTests`): AC10 (the pin and its progress
survive a reboot), AC18 (the eager policy makes the subtree non-evictable — the only external
evidence that the system read `contentPolicy` at all), and A7 (whether `waitForStabilization` needs
the testing-mode entitlement). Each names what it needs and what the SPM lane covers in its place.

## Rules of the harness
- Run flows **twice** — the second run catches isolation and leftover-state bugs (acceptance-e2e discipline).
- For known-good fixtures, assert value-shaped strings (a digit, a `$`, a date) and explicitly NOT the placeholder (`—`, `N/A`).
- Never remove or weaken a test to make a change pass; if a test is wrong, say so and fix the test deliberately.

## Thumbnails: the criterion that could not fail, and what replaced it (SCR-0012)

`items.has_thumbnail` is `NOT NULL DEFAULT 0`, so **a row that was never told about thumbnails and a
row Drive said has none are the same row.** There is no third state to read. That is what made the
original R3 dangerous: its `files.get` fallback fired only on "no cached metadata", every enumerated
identifier has a row, and the row's thumbnail columns were empty because SCR-0005's field mask never
requested them — so the fallback never fired, every item took the `(nil, nil)` path, and Finder would
have shown no previews at all at zero quota cost with every acceptance criterion green.

The protection is therefore upstream of this feature and is asserted in two places:

- `DriveFieldContractTests` — `thumbnailLink`, `thumbnailVersion` and `hasThumbnail` are in the
  `files.list` mask.
- `ThumbnailRowDecisionTests.testEnumerationPersistsAllThreeThumbnailColumns` — `ItemMapping`
  persists all three, and they are in the **`changes.list`** mask too. A mask on list alone leaves
  `thumbnail_version` frozen at its first value, and the disk cache then serves the stale image
  forever on every later system request.

The three states this feature can actually distinguish, and what each does: **no row** and
**`has_thumbnail = 1` with no stored link** are *unknown* and cost one `files.get`; **`has_thumbnail
= 0`** is *no thumbnail*, `(nil, nil)`, zero calls; a **stored link** fetches. Access is decided by
the presence of `thumbnailLink` and never by `hasThumbnail` — Drive's own reference says
`hasThumbnail` "doesn't indicate whether the requesting app has access to the thumbnail".

## The mock set's gates (design/mocks)

`scripts/visual-gate.sh` runs all 40 mocks × 2 themes through `design/mocks/probe.js` and reports
**three things separately**, because conflating them is how a clean sweep gets claimed over a page
that never rendered:

1. **What it measured** — contrast composited over the real background, child overflow via
   `scrollWidth`, and clipped labels against an off-screen span carrying the element's font. The
   denominator is printed (`runs 80/80 · text nodes examined N`), because "0 failures" over 0
   examined nodes is a gate that never ran and reads identically to a clean one.
2. **What it could not measure** — any text-bearing block whose box has zero width. Obscura is a
   Rust engine, not packaged Chrome, and it has reported block divs at 0×64 whose identically-marked
   siblings measured 238×28. Every check above is a comparison of box measurements, so a zero-width
   box makes them meaningless rather than clean. Those runs print as NOT MEASURABLE and deliberately
   **do not fail** the gate: failing would make an engine gap look like a design defect, and hiding
   it would let a clean sweep stand over an unrendered page.
3. **What the markup says** — `scripts/mock-tone-check.py` fails when a non-fault state is painted
   in the fault tone. `DESIGN.md` is explicit that rate limiting, going offline and a paused quota
   are the system working as designed; `ErrorClass` groups them as non-faults. It is static, so it
   is unaffected by anything obscura cannot lay out, and it carries a `--self-test` built from the
   markup that actually shipped (`pill-bad` + "both kept" must be caught, `pill-cool` + "both kept"
   must not) — a checker that cannot fail is not a checker.

**Two obscura capture limits are documented in `design/mocks/html/INDEX.md`**, both found by nearly
acting on them as design defects: a spread-only `box-shadow` ring is painted as a solid fill, and
one surface drops spaces from rows containing a floated shortcut. Computed styles are reliable;
screenshots are not. **Measure the computed style before changing the CSS** — changing correct code
to satisfy a broken renderer is wrong in every real browser.

