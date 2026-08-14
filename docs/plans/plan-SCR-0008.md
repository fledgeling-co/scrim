# plan-SCR-0008 — The menu bar control plane

**Spec:** `docs/specs/spec-SCR-0008.md` (Findings 1–5 of `docs/reviews/review-SCR-0008.md` applied
2026-08-15) · **Surface:** macos · **Pipeline:** native / device-gated
**Mocks:** `menubar-icon-states.html`, `-popover-idle`, `-popover-syncing`, `-popover-paused`,
`-transfers-expanded`, `-pinned-roots`, `-storage`, `-accounts`, `-signed-out`
**Depends on:** SCR-0001 (store — merged, with gaps below), SCR-0002 (`AccountRecord`), SCR-0004
(domains, `DomainManaging`, `AccountsRowModel`)

## Shape

This app renders numbers it does not own and issues two kinds of write. The plan is that sentence
made structural:

1. **Status derivation is two pure functions, not one.** `activity(for: DomainInput) ->
   DomainActivity` runs per domain; `aggregate([DomainActivity], now:, completeHoldSeconds:) ->
   StatusItemState` runs over the results. That split is clause 4's whole correction — a single
   precedence chain over merged inputs is the bug where one signed-out account hides another's
   syncing — and it makes the collapse unrepresentable rather than merely untested.
2. **The control plane splits by destination, and so does the code.** Pause/Resume go through
   `DomainManaging` (SCR-0004's protocol — `disconnect(reason:options:)` / `reconnect()` /
   `getDomains`); pin, unpin, cancel and retry go through `HostStoring.enqueue`, the only write the
   host role can perform at all (SCR-0001 R4 enforces it at compile time). No XPC in either path.
   `ExtensionWaking` is a no-op-by-default nudge, so the "wake the extension" idea has somewhere to
   live without becoming load-bearing.
3. **`Progress` is read through a value type.** `ProgressReadout` snapshots the six fields we use
   (`isFinished`, `totalUnitCount`, `completedUnitCount`, `fileTotalCount`, `fileCompletedCount`,
   sample time). Tests construct readouts; only `GlobalProgressObserver` touches `Progress`, holding
   each in a stored non-optional property for the process lifetime. Idle is `isFinished == true` —
   never a total of 0, which the shipping header says never happens.
4. **Refresh is a coordinator, and the poll is mandatory, not a fallback** — see below.

All of it compiles into `AppCore`/`AppUI` and runs under `cd apps/macos && swift test`. The
entitlements check, the animation-cost measurement and the three device criteria cannot, and are
device work rather than quietly dropped.

## What SCR-0001 does not expose yet

Read against `apps/macos/Sources/SyncStore/` as merged, not against the spec's picture of it. Enough
already exists to build on: `HostStore.open`, `StoreReading`'s paged `transferPage` / `pinPage` /
`pinOccupancy` / `errorPage` / `commandPage` / `itemCount`, `HostStoring.enqueue`, and
`SyncStore.observeChanges`. Missing, each with a clause depending on it:

| Missing | Needed by | Route |
|---|---|---|
| An accounts table and a GRDB-backed `AccountRecordStore` (`AccountRecord` is AppCore-only, in-memory, and carries no `domainIdentifier`) | clause 4's per-domain account row, clause 20's union, AC5b | SCR-0001 + SCR-0002's carried edit (plan-SCR-0004 already names it) |
| Drive quota cache (`limit`, `usage`, `usageInDrive`, `usageInDriveTrash`, `fetchedAt`) | clauses 18, 19, 20, AC8, AC9 | SCR-0001 schema v2 |
| Pending-set summary (`pendingCount`, `pendingTruncated`, `pendingObservedAt`) | clause 8, AC13 | SCR-0001 schema v2 |
| An aggregate materialized-bytes read, split pinned vs cached | clause 18 | SCR-0001 read API. Summing `pinOccupancy` does **not** substitute: `pin_membership` is keyed `(pin_root_id, file_id)`, so an item under two pin roots is counted twice |
| `CommandName.cancelTransfer` | clause 11, AC5a | SCR-0001 enum + migration-free (text column) |
| A per-transfer failure reason | clause 16, AC15 | `Transfer` has no reason column; the only text is `errors.message` joined on `(domain_id, file_id)`. SCR-0018 owns the copy — settle the join with 0018 before building the failed row |

`CommandName.pauseDomain` / `.resumeDomain` are now **stale** and must not be used (review Finding 1;
SCR-0001's own next edit removes them).

**The observation API and the Darwin notification are the same channel.** `observeChanges` is a thin
wrapper over `StoreChangeNotifier`, which is `CFNotificationCenterGetDarwinNotifyCenter`. Clause 12's
"three inputs" are therefore two mechanisms, and the ~30s status-derivation poll is **not** a
fallback for an unavailable observer — it is the correctness path, because the only observer we have
is the lossy one R18 warns about. The store's own comment goes further: delivery is on the main
runloop, and a blocked main thread misses wakes entirely (measured — 200 writes, zero wakes). So the
poll is armed unconditionally and every wake is a hint to reread early.

## Files

**Add — `Sources/AppCore/MenuBar/`**

| File | Holds |
|---|---|
| `DomainInput.swift` | one domain's derivation inputs: account connection state, SCR-0004's `DomainSnapshot` (`isDisconnected`, `userEnabled`), its fault rows, its `ProgressReadout` pair, `lastCompletedAt` |
| `DomainActivity.swift` | the per-domain enum: `signedOut`, `error(…)`, `paused`, `syncing`, `complete`, `idle` |
| `StatusItemState.swift` | the six variants with their accessibility-label keys. Labels are **activity, not materialization** — "up to date" / "just finished", never "everything is on this Mac" |
| `StatusDerivation.swift` | both pure functions. `aggregate` implements clause 4's order and the complete→idle hold, the hold yielding to anything higher-precedence so a transfer starting mid-hold reads `syncing` |
| `ProgressReadout.swift` | the value snapshot. `isIdle` is `isFinished`; a readout knows nothing about zero totals |
| `ProgressObserving.swift` | protocol + `GlobalProgressObserver` (two stored `Progress` properties per domain, KVO on the main queue) + `RecordingProgressSource` double |
| `ThroughputSampler.swift` | two timestamped samples ⇒ bytes/sec and ETA; items from `fileTotalCount`/`fileCompletedCount`, bytes from `totalUnitCount`/`completedUnitCount`. Sampling stops while `isFinished`, and the idle readout carries no rate string at all — not "0 B/s" |
| `TransferRowModel.swift` | store `Transfer` ⇒ row, and the mono state vocabulary. `FailedTransferRow` takes a **non-optional** reason, so a reasonless failed row cannot be constructed |
| `PinnedRootModel.swift` | `PinOccupancy` ⇒ counted completion (done over *known*), `Queued` + `—` for an unenumerated root, never a predicted total |
| `StorageModel.swift` | `DriveQuotaProviding` and `LocalMaterializedBytesProviding` as two protocols feeding two typed fields; the Drive breakdown is `usageInDrive` and `usage − usageInDrive`, nothing else |
| `MenuBarAccountsModel.swift` | decorates SCR-0004's `AccountsRowModel` union rows with item count and usage; usage is **omitted** (not zeroed) whenever the quota cache is empty, for any reason |
| `PauseController.swift` | eligibility (`connectionState != .signedOut && domain.userEnabled`), the per-domain call, and `PauseOutcome` — a per-domain result list with `retryTargets`. There is no boolean |
| `CommandDispatcher.swift` | pin / unpin / cancel / retry ⇒ exactly one `enqueue`; returns accepted intent, never a retryable failure, when the extension is not running. `ExtensionWaking` optional, default no-op |
| `RefreshCoordinator.swift` | process-lifetime `observeChanges` + the unconditional ~30s poll + `refreshNow()` for popover presentation; `StoreObserving` and `Ticking` protocols so tests drive a fake clock |
| `MenuBarModel.swift` | the `@Observable` the views read; owns the observer, the sampler and the coordinator |

**Add — `Sources/AppUI/MenuBar/`:** `StatusItemGlyphs.swift` (six template shapes),
`MenuBarPopover.swift` (idle / syncing / paused, from the three mocks), `TransfersWindow.swift` (the
`Window` scene, four groups), `PinnedRootsSection.swift`, `StorageSection.swift`,
`AccountsSection.swift`, `SignedOutSection.swift`, `AttentionSection.swift` (layout and grouping only
— SCR-0018 owns classification and copy).

**Add — `Sources/AppUI/Resources/Localizable.xcstrings`.** Deliberate divergence from clause 27's "in
the app target": a catalog in `AppMain` is compiled only by Xcode, so AC16's lint would run outside
the gate — the same reason `AppUI` exists (`docs/TESTING.md`). `Package.swift` gains
`defaultLocalization: "en"`; `AppUI` gains `resources: [.process("Resources")]`.

**Add — `Sources/AppUI/Generated/DesignTokens.swift`,** emitted by `packages/design-tokens/build.mjs`
(whose header already names "native token structs" as a generated downstream) and covered by the
existing `pnpm --filter @scrim/design-tokens check` drift gate.

**Change:** `Package.swift` (`AppCore` gains a `SyncStore` dependency — the store's row types are the
DTOs; a parallel model layer would be a second source of truth for the same rows, and the mapping is
where drift lives), `Sources/AppUI/AuthPalette.swift` (**must** move onto the generated tokens: it
holds `0xFA_F9F7`-style literals today, and AC18's grep gate as written fails on shipped SCR-0002
code), `Sources/AppMain/App.swift` (own the object graph; the placeholder popover body and
`systemImage` go), `project.yml` + `Signing/App.entitlements` (`network.client`), `docs/TESTING.md`,
`design/mocks/html/menubar-storage.html` (B1's edit — delete the Gmail/Photos row).

## Order

1. `ProgressReadout`, `DomainInput`, `DomainActivity`, `StatusItemState` — value types first, so
   everything after them is testable with no framework.
2. `StatusDerivation` + its table tests, including the two-domain and mid-hold fixtures. This is the
   feature's most-corrected logic; it lands before anything renders it.
3. `ThroughputSampler` (AC2) and `ProgressObserving` + `GlobalProgressObserver` (AC3).
4. `PauseController` (AC5, AC6) against SCR-0004's `RecordingDomainManager`.
5. `CommandDispatcher` (AC5a) against a real `HostStore` over a temp directory — the store is
   merged, so the command path needs no fake.
6. `RefreshCoordinator` (poll + observer + forced reread).
7. `TransferRowModel`, `PinnedRootModel`, `StorageModel`, `MenuBarAccountsModel`.
8. The token generator + `AuthPalette` refactor + AC18's scan — before the views, so no view is
   written against a literal.
9. `StatusItemGlyphs` + the alpha-mask harness (AC10); then the popover, the window and the sections.
10. `Localizable.xcstrings` + AC16's lint; `AppMain` wiring; entitlements, `project.yml`, docs.

## Tests (`Tests/AppCoreTests/MenuBar/`, `Tests/AppUITests/MenuBar/`)

- **AC2** two `ProgressReadout`s at t and t+Δ ⇒ rate within 1 B/s and ETA from the remainder. Plus
  the corrected idle pair: `totalUnitCount == 1, completedUnitCount == 1, isFinished == true` ⇒ idle
  copy and **no rate string**; `isFinished == false` with a non-zero delta ⇒ a rate. A test asserting
  `totalUnitCount == 0` anywhere in this file is the regression, not the coverage.
- **AC3** construct the observer, drop every external reference to the injected progress objects,
  force a collection point, mutate through a retained test handle, assert the readout still changes.
  Proves the observer owns the lifetime; framework KVO delivery is AC14's.
- **AC4** a `queued` transfer with zero bytes renders exactly `Waiting`, while injected progress
  reports a non-zero in-flight total for other items.
- **AC5** eligible domains get exactly one `disconnect` with `"Paused by you in Scrim"` and one
  `reconnect`; a `signedOut` account and a `userEnabled == false` domain get **zero** of each. Those
  two zeros are the criterion — asserted positively off the recorder's ordered call log, so "zero
  calls" is not the accidental pass of a broken fake.
- **AC5a** each of pin / unpin / cancel / retry writes exactly one `commands` row and issues no
  `getService`; with `ExtensionWaking` failing, the row is still written and the model reports
  accepted intent. A source scan asserts no `getService` call site exists in this feature at all.
- **AC5b** an account row with no registered domain still appears; a domain with no account row
  appears as the orphan. Against `AccountsRowModel`, so the union is asserted once and consumed here.
- **AC6** two-domain fake, one `disconnect` succeeds and one throws ⇒ `error` (not `paused`), the
  still-running domain named, retry scoped to it alone.
- **AC8** two providers supplying deliberately different values ⇒ each field carries its own
  provider's value; a throwing quota provider still renders the local figure.
- **AC9** the rendered Drive breakdown labels contain no service name other than Drive.
- **AC10** each glyph rendered at 18×18pt through `ImageRenderer`, reduced to its alpha mask, all
  fifteen pairs asserted unequal, plus fifteen label inequalities. No snapshot library and no golden
  images: the criterion is pairwise inequality, and template rendering makes one mask per state the
  whole assertion.
- **AC11** syncing+error ⇒ `error`; signed-out+error ⇒ `signed-out`; the hold at 1s ⇒ `complete` and
  at `hold + 1` ⇒ `idle`; **plus** (Finding 4) two domains A-signed-out/B-syncing ⇒ `syncing`, and a
  new transfer during the hold ⇒ `syncing`.
- **AC12** a never-replying fake resolves as a timeout within the configured interval, bounded
  elapsed time, no escaping error. Scoped to `ExtensionWaking` — pause and resume are not XPC.
- **AC13** `pendingTruncated == true` ⇒ truncation notice, header renders no total count.
- **AC15** the failed row's reason is non-optional (a construction without one does not compile); the
  rendered row contains the reason text, `Try again` and `Reveal in Finder`.
- **AC16** the catalog lint, **extended** per the review with `free up space` in the same string as
  `keep offline` / `make available offline`. A positive control asserts it fires on a seeded bad
  string, so an unparsed catalog fails rather than passes.
- **AC18** the hex-literal and `Color(red:green:blue:)` scan, exempting exactly
  `Generated/DesignTokens.swift`, with a positive control that finds the expected token references.
- **Four criteria the review flagged as missing and the spec has not yet added**, written here
  regardless: clause 17 (three pin-set snapshots with a growing known count ⇒ the fraction uses the
  current denominator; a zero-known root renders `Queued` and `—`); clause 25 (the storage panel
  places no Keep Offline control, asserted structurally); clause 21 (the signed-out strings assert
  downloaded files stay and un-uploaded changes are kept); clause 15 (a paused domain leaves queue
  rows at `waiting`/`active` with their confirmed offset — no row moves to a paused state, because
  there is no local paused flag).
- **RefreshCoordinator** a fake clock advances past the poll interval with the observer silent ⇒ a
  reread happens. This is the test that would have caught the "no polling timer" claim.

## Boundaries stubbed, and why

| Boundary | Protocol | Unverified until |
|---|---|---|
| `NSFileProviderManager` disconnect/reconnect/getDomains | SCR-0004's `DomainManaging` | a signed Debug build with the testing-mode entitlement and a registered domain |
| Real `Progress` KVO from `globalProgress(for:)` | `ProgressObserving` | AC14 on hardware — a unit test can prove ownership, not framework delivery |
| Drive quota cache | `DriveQuotaProviding` | SCR-0001 ships the table; the host never calls `about.get` |
| Local materialized bytes, pinned vs cached | `LocalMaterializedBytesProviding` | SCR-0001 ships the aggregate read |
| Pending-set summary | `PendingSummaryReading` | SCR-0001 ships the columns; the host never enumerates the pending set — not because the API forbids it (the review found the host *may*), but because the host may be quit and R4 forbids it writing sync state |
| Account rows | SCR-0002's `AccountRecordStore` | a GRDB-backed implementation exists |
| Cross-process Darwin delivery | `StoreObserving` | two real processes; the poll is what makes this non-load-bearing |
| `MenuBarExtra` idle cost with an animated label | — | B2's Instruments run |

## Manual checklist (device, signed Debug build, testing-mode entitlement)

- **AC1** — quit the host, confirm `pgrep -x Scrim` is empty, start a download in Finder, watch it
  complete and materialize. Recorded run attached.
- **AC7** — pause, confirm Finder displays `"Paused by you in Scrim"` for the domain. Screenshot.
- **AC14** — start a download and confirm the readout moves within 5s and keeps moving. This is the
  only check that the retain rule holds against the real framework.
- **AC17** — `codesign -d --entitlements - --xml` on the Release binary: four keys present,
  testing-mode absent. A read yielding no entitlements fails rather than passes.
- **B2** — Instruments on a continuously animating `MenuBarExtra` label with a 10k-item pending set.
  If idle cost is unacceptable, clause 24's static glyph applies; the host does not change.
- **`design-review`** — the two judgements this plan deliberately does not fake into tests:
  monochrome distinguishability of the six glyphs (AC10's other half) and "no copy implies quitting
  stops sync" (AC16's other half). Also the ten-mock token/spacing conformance pass.

## Carried decisions

**The review's Job 2 decisions are not yet in the spec.** Findings 1–5 landed; the decided open
questions did not — the spec's status line still reads "Needs input — two blocking items", clause 18
still says "see B1", and the XPC timeout default still says 2s. Build to the review, and apply these
to the spec in the same change: **B1** renders `Drive <usageInDrive>` and
`Other Google services <usage − usageInDrive>` (with the `menubar-storage.html` edit — the Gmail and
Photos figures are deleted, not implemented); **B2** is not a blocker and is measured during
implementation; **A4** stands, the expanded transfers list is a `Window`; the timeout default is
**5s**, and it now applies only to the optional extension wake; **six** status-item glyphs stay, with
accessibility labels phrased as activity rather than materialization.

Three cross-spec prerequisites, in the same spirit as plan-SCR-0004's: SCR-0001 gains the accounts
table, quota cache, pending summary, materialized-bytes read and `cancelTransfer`, and drops
`pauseDomain`/`resumeDomain`; SCR-0018 settles how a failed transfer reaches its non-optional reason
text; SCR-0007 OQ3 is answered — a system pause does not move queue rows to a paused state.
**If any is unapplied when this item starts, apply it first**: each is a contradiction between
shipped specs, and building over one produces code that satisfies this spec and violates another.

One divergence recorded rather than glossed: the String Catalog ships in `AppUI`, not the app target,
so AC16 runs inside `swift test`.
