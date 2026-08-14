# SCR-0008 — The menu bar control plane

**Status:** In Review — built on `feat/SCR-0008-menubar` (see Progress)
**Surface:** macOS (`apps/macos`) · **Pipeline:** native / device-gated · **Priority:** P1
**Brief:** `docs/features-to-triage/consumed/SCR-menubar-status-app.md`
**Mocks:** `design/mocks/html/menubar-icon-states.html`, `-popover-idle`, `-popover-syncing`,
`-popover-paused`, `-transfers-expanded`, `-pinned-roots`, `-storage`, `-accounts`, `-signed-out`;
`-errors` **for layout only** — its rows, grouping semantics and copy belong to SCR-0018.

> **Review lanes (2026-08-15).** Reviewed in-family first, then **out-of-family** by `grok-4.6` — a
> different model family, standing in for the rate-limited `codex gpt-5.6-sol` lane and recorded as a
> substitution rather than the original gate. That pass found five defects the in-family review
> missed, four of them contradictions with *other* specs and one an API that does not exist, and
> settled both blocking questions. See `docs/reviews/review-SCR-0008.md`.

## Summary

The host app: a `LSUIElement` menu-bar agent that **observes and commands** the File Provider
extension and is never required for sync to run. It ships a status item with distinct states, a
popover (transfers, pinned roots, storage, attention, accounts), an expanded transfers window,
and pause/resume. All sync work happens in the extension; this app owns no authoritative state.
Concretely, that means every number this app renders is either read from the shared store, read
from a retained `globalProgress`, or read from `getDomainsWithCompletionHandler` — the host issues
no network call, holds no credential, and enumerates neither the pending set nor the materialized
set. The two framework calls it makes on its own behalf are `disconnect`/`reconnect` and the XPC
command channel.

## Context & evidence

- **The engine is the extension.** Host app + extension + shared App Group container + shared
  Keychain access group, and *neither process's in-memory state may be authoritative*
  (`SYNTHESIS.md`, "What all five agree on"). `DESIGN.md` makes it a hard UI rule: the interface
  must never imply that quitting the menu bar app stops sync.
- **Throughput.** `globalProgress(for:)` accepts only `.uploading` and `.downloading`, gives two
  series — item counts (`fileTotalCount` / `fileCompletedCount`) *and* bytes
  (`totalUnitCount` / `completedUnitCount`) — updates on the main queue, and "you must retain the
  progress item, and observe its changes through key-value observing"; not retaining it is the
  classic cause of a readout that never moves (`claude-local.md` §3.1, §4.2).

  **It does NOT reset to 0 when idle, and an earlier draft of this spec said it did.** Verbatim from
  `NSFileProviderManager.h` (read 2026-08-15, shipping SDK): *"`totalUnitCount` will only be reset
  when there are no operations left."* and *"By default, when no matching kind operations are active,
  the progress has its values set to **1** and its state set to **finished**."* The "resets to 0"
  claim came from `claude-local.md` §3.1 and is not in the header. This mattered: an idle test of
  `totalUnitCount == 0` never fires on a real manager, and treating any non-zero total as in-flight
  renders "1 B" and "0 B/s" forever — the exact readout clause 6 exists to forbid. **Idle is
  `isFinished == true` on every retained progress.** The first-party header outranks the corpus.
- **The pending set is a stuck-work view.** Items join it only when the change is **more than one
  second old** and still unsynced, and "a new file in the local storage won't appear in the
  pending set, even if the upload to the remote storage takes several minutes to complete". It
  also exposes `domainVersion`, `refreshInterval` and `isMaximumSizeReached` (`claude-local.md`
  §4.1). A queue built on it alone renders empty mid-transfer, so queued work comes from our own
  store (SCR-0001).
- **IPC.** XPC via `NSFileProviderManager.getService(named:for:)` /
  `NSFileProviderServicing.supportedServiceSources(for:)` is the control plane; Darwin
  notifications + shared SQLite are the state fan-out; `globalProgress` KVO is the throughput
  readout. The extension is launched on demand by `fileproviderd` and may not be running, so
  every call needs a timeout and a not-running path (`claude-local.md` §4.2).
- **Pause is a framework call.** `NSFileProviderManager.disconnect(reason:options:)` /
  `reconnect()` — the system then shows the reason string in Finder and stops issuing requests,
  "rather than your extension refusing them and generating error state" (`claude-local.md` §4.2).
- **Storage is two numbers, and neither is the host's to fetch.** Drive quota comes from Drive's
  `about.get` (`storageQuota`), a Read costing **5 quota units**, and should be cached
  (`claude-local.md` §4.2). `storageQuota` carries exactly four fields — `limit`, `usage`,
  `usageInDrive`, `usageInDriveTrash`, all int64 bytes — with **no per-service breakdown**
  ([Drive API v3 About reference](https://developers.google.com/workspace/drive/api/reference/rest/v3/about),
  retrieved 2026-08-15). Local materialized bytes come from `enumeratorForMaterializedItems()`,
  which per Apple's own wording "the File Provider extension calls … to pass the list of items
  currently stored on disk back to the File Provider extension" (`claude-local.md` §4.1) — it is
  an extension-side call, not a host-side one. Both figures are therefore produced in the
  extension and read by the host from the shared store.
- **The pending set is extension-side too.** §4.1 is titled "the extension already computes your
  sync queue"; `pendingItemsDidChange` and `materializedItemsDidChange` are extension callbacks
  (`claude-local.md` §4.1), and §4.2's IPC table gives the host only four channels — XPC,
  `globalProgress` KVO, Darwin notifications and the shared store. Nothing in the corpus
  establishes that a host process may enumerate the pending set directly, so
  `isMaximumSizeReached` reaches the host as store state, not as a host-side enumeration.
- **Accounts are domains.** One `NSFileProviderDomain` per Google account, each its own sidebar
  entry; multi-account switching is domain add/remove, not app state (`claude-local.md` §4.2).
- **Eviction recurses, download does not** (`SYNTHESIS.md`), so Keep Offline is a tracked
  commitment with progress and durable resume and must never be styled as a sibling of Free Up
  Space (`DESIGN.md`). It also means a pinned root has **no known byte total** until its subtree
  has been enumerated — a completion figure is counted, not predicted.
- **Deployment target diverges from the research recommendation, deliberately.**
  `SYNTHESIS.md` says "Target the macOS 15 API set", and `claude-local.md` §1 dates the API
  freeze to macOS 15 (June 2024). This repo ships `deploymentTarget: macOS 14.0`
  (`apps/macos/project.yml`), one minor version below that. Nothing this feature uses is
  macOS 15-only — `MenuBarExtra` is macOS 13+, `NSFileProviderPendingSetEnumerator` macOS 11.3+,
  `disconnect`/`reconnect` and `globalProgress` macOS 11+ — but the divergence is recorded here
  rather than glossed, and the macOS 15+ surface named in the corpus (`claimKnownFolders`,
  `NSFileProviderKnownFolders`, volume-backed domains) is unavailable to this target.
  `NSFileProviderSearching` is `macos(26.0)` (`SYNTHESIS.md`) — twelve versions above the target
  — so any reference to it requires an `@available` gate and a macOS 14 fallback path.

## Requirements

1. The host ships as a menu-bar agent: `LSUIElement: YES`, no Dock icon, `MenuBarExtra` with
   `.menuBarExtraStyle(.window)` (already scaffolded in `apps/macos/Sources/AppMain/App.swift`).
2. Quitting or force-quitting the host must not stop, pause or degrade sync. The host issues no
   teardown, `disconnect`, or domain mutation on `applicationWillTerminate`.
3. The status item renders six visually distinct 18×18pt variants per
   `menubar-icon-states.html`: idle, syncing, complete, paused, error, signed-out. Each is
   distinguishable in monochrome (template rendering) and carries a distinct accessibility label.
4. The status item's state is derived by a pure function in `AppCore` over observed state. **It is
   computed per domain first, then aggregated** — an earlier draft used a single-account precedence
   chain, which on a two-account Mac made one signed-out account hide the other's syncing or error,
   and left the signed-out account's still-registered domain (SCR-0004 clause 16a keeps it
   registered and `isDisconnected == true`) tripping "any domain disconnected" so the working
   account read as paused. Per domain, from that domain's account row, its freshly fetched
   `NSFileProviderDomain`, its store error rows and its retained progress: signed-out, error,
   paused, syncing, complete, idle. Then aggregate:

   - **signed-out** only when there is no eligible (signed-in) domain;
   - **error** if any eligible domain is in error, including a partial pause (clause 10);
   - **paused** only when *every* eligible domain is disconnected;
   - **syncing** if any eligible connected domain has in-flight progress;
   - then the complete/idle hold below.

   This matches SCR-0018 A6 ("one signed-out account produces one entry and does not affect the
   other's presentation") and clause 10's own refusal to collapse a mixed outcome into a boolean.
   The final two are separated by a stated predicate, not by taste:
   **`complete`** means a transfer finished within the last `completeHoldSeconds` (default 5) and
   nothing is outstanding; **`idle`** is every other quiescent state, including first launch and
   any time after the hold elapses. `complete` decays to `idle` on a timer rather than on a state
   change, so the two are reachable independently and separately testable — but that applies **only
   to the complete → idle decay, and only while nothing higher-precedence is true**. A transfer
   starting during the hold makes the state `syncing`; read literally, the earlier wording froze it
   at `complete`.
5. The host retains a strong reference to `globalProgress(for: .downloading)` and
   `globalProgress(for: .uploading)` **per domain** for the process lifetime, holds each in a
   stored (non-computed, non-optional-after-init) property, and observes each via KVO on the main
   queue (`claude-local.md` §3.1). Per-domain observation with host-side aggregation is the
   decision; a single cross-domain readout is not offered.
6. Aggregate throughput is computed only from those retained progress objects. Bytes/sec is a
   rate over **two timestamped samples** of `completedUnitCount` (not a snapshot value); items
   remaining comes from `fileTotalCount`/`fileCompletedCount` and bytes from
   `totalUnitCount`/`completedUnitCount` — the same objects, but not the same properties. **Idle is
   `isFinished == true` on every retained progress**, never `totalUnitCount == 0`: the header
   documents that an idle progress sits at 1 and `finished`, so a zero test never fires and a
   non-zero test renders "1 B" and "0 B/s" forever. When idle, the header renders the idle copy and
   no rate is shown. Bytes/sec is sampled only while `isFinished == false`.
7. Transfer rows are read from the shared store's transfer queue (SCR-0001), not from the pending
   set. A queued-but-not-started item renders the mono state `Waiting`.
8. The pending set is consumed only as a stuck-work signal, and it is consumed **in the
   extension**: the extension enumerates it and writes `pendingCount`, `pendingTruncated`
   (mirroring `NSFileProviderPendingSetEnumerator.isMaximumSizeReached`) and `pendingObservedAt`
   into the shared store. When `pendingTruncated` is true the UI must not present the list as
   complete (`claude-local.md` §4.1). The host performs no pending-set enumeration of its own.
9. Pause calls `NSFileProviderManager.disconnect(reason:options:)` on every **eligible** domain
   with the user-facing reason string `"Paused by you in Scrim"`; Resume calls `reconnect()`. No
   local "paused" flag gates transfers. **Eligible** means the account's connection state is not
   `signed-out` and the freshly fetched domain has `userEnabled == YES`. Both exclusions come from
   SCR-0004: clause 16a leaves a signed-out account registered and disconnected, so reconnecting it
   wakes a token-less extension into the authentication-failing state clause 16's ordering exists to
   avoid; clause 24 forbids `reconnect` on a domain the user disabled in System Settings, which we
   cannot write anyway.
10. Pause and Resume are **per-domain operations with per-domain outcomes**. The host records the
    result for each domain and never collapses a mixed outcome into a boolean: if some domains
    disconnect and others fail, the popover names the domains still running and offers a retry
    scoped to those, and the status item resolves to `error` (per clause 4's precedence), not to
    `paused`. A partial pause is a fault state, not a paused state.
11. **The control plane splits by destination; it is not all XPC.** An earlier draft routed pause
    and resume over XPC, which contradicts clause 9 and SCR-0004 clause 22 ("nowhere else — no
    custom XPC command"). It is also self-defeating: `disconnect` is host → system and does not need
    the extension running, so routing pause through XPC makes the extension-not-running path the way
    you *fail to pause*.

    - **Pause / Resume** are `disconnect` / `reconnect` on each eligible domain's manager (clause 9).
      No XPC, no command row, no `getService`.
    - **Pin, unpin, cancel, retry**, and the eviction run SCR-0016 asks this feature to request, are
      host-legal writes to SCR-0001's `commands` table — durable intent, executed when the extension
      next runs (SCR-0001 R4, R13). The not-running path is *"the row is queued, the UI shows
      accepted intent"*, never *"timed out, please retry"*, which would silently drop the intent and
      take SCR-0016's Free Up Space down with it. An XPC wake to make it prompt is optional and must
      never be the only write.

    Every XPC call that does exist has an explicit timeout and a not-running path that surfaces as a
    retryable UI state rather than a crash or an indefinite spinner (`claude-local.md` §4.2).
    Credential and sign-in operations are **not** in this list — the signed-out surface hands off to
    SCR-0002 and this feature issues no auth call.
12. Cold state (pin set, queue, error rows, per-account totals, Drive quota cache, materialized
    bytes) is read from the shared App Group store; the host caches nothing across a popover open
    as authoritative and refreshes on a Darwin notification wake plus on popover presentation.
    These are hints, not the correctness path. SCR-0001 R18 states that **a missed notification is
    expected** and that "no correctness decision may be made on a notification alone".

    **Corrected against the merged store, 2026-08-15.** An earlier revision of this clause treated
    SCR-0001's change-observation API as an independent correctness path with the Darwin notification
    as a mere hint. It is not independent: `SyncStore.observeChanges` calls `notifier.observe`, which
    is `CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), …)`. The observer
    **is** the Darwin channel, so "observer plus Darwin hint" is one lossy mechanism counted twice.
    The store's own comment adds that delivery is on the main runloop and a blocked main thread misses
    wakes entirely — measured at 200 writes, zero wakes.

    So the correctness path is the **~30s status-derivation poll, armed unconditionally**, not as a
    fallback for an unavailable observer but because the only observer available is the lossy one R18
    warns about. Every notification is a hint to reread early, and popover presentation is a forced
    reread. Throughput stays KVO on the retained progress and is never polled. The original draft's
    "there is no polling timer" would have left the always-visible status item reading idle over a
    `signedOut` or `driveFull` row until the user happened to open the popover.
13. The popover's default (idle) layout matches `menubar-popover-idle.html`: one-line verdict,
    last-checked time, the `Pause` control, account section with item count, kept-offline total,
    Drive storage bar, and the `Open in Finder` / `Settings…` rows. No activity feed when idle.
14. The syncing popover matches `menubar-popover-syncing.html`: header verdict + throughput +
    ETA, per-row direction glyph, name, mono state, inline progress bar for active rows, per-row
    cancel, and a `Show all transfers` affordance.
15. The paused popover matches `menubar-popover-paused.html`: Resume as the primary action, the
    reason string shown as what Finder displays, the waiting list — retaining each row's partial
    progress where it has any, per the mock's `Waiting · 22% done` — and the statement that files
    already on this Mac stay available.
16. `Show all transfers` opens a separate window (`menubar-transfers-expanded.html`) grouped
    Downloading / Uploading / Needs attention / Done, with per-row byte counts and, for failed
    rows, the failure reason plus `Try again` and `Reveal in Finder`. A failed row never reads
    only "Failed"; the reason text is supplied by SCR-0018 and the row type makes it
    non-optional, so an empty reason is unrepresentable rather than merely disallowed.
17. The pinned-roots section (`menubar-pinned-roots.html`) lists each pinned root with a
    completion figure **counted from the store's pin set** — items done over items known, never a
    predicted total — and states that pins survive a restart. A root whose subtree has not been
    enumerated renders its state (`Queued`) with no byte total, drawn as `—` exactly as the mock
    does; it never renders a guessed figure. Download does not recurse (`SYNTHESIS.md`), so
    "known" grows as enumeration proceeds and the denominator is allowed to move.
18. The storage panel (`menubar-storage.html`) shows Drive quota and local materialized bytes as
    two separate figures with two separate bars, splits local into kept-offline (not evictable)
    and cached (macOS may reclaim), and never combines them into one bar. The Drive line renders
    `usage` of `limit`, then exactly one breakdown: `Drive <usageInDrive>` and
    `Other Google services <usage − usageInDrive>`. **Gmail and Photos figures, as drawn in the mock,
    are not obtainable from `about.get` and are not drawn.** No third "Trash" line —
    `usageInDriveTrash` stays inside whichever side Drive assigned it to. The `Free up space…` button
    on `menubar-storage.html` is SCR-0016's; this feature renders the two figures and places no Keep
    Offline control on the panel.
19. Drive quota is fetched by the **extension** via `about.get`, written to the shared store with
    a `fetchedAt` stamp, and read by the host; the panel renders the cached value with a visible
    staleness fallback and never blocks popover presentation on a network call. The host makes no
    Drive API call and holds no OAuth token — that is SCR-0002's and the extension's, and clause
    12's read path is the host's only route to this number.
20. The accounts list (`menubar-accounts.html`) renders the **same union SCR-0004 clause 23 defines**
    — account rows from the shared store plus this provider's domains from
    `getDomainsWithCompletionHandler` — shows per-account item count, usage and state pill, and
    presents no "active account" mode; all domains are mounted simultaneously. An earlier draft named
    a `NSFileProviderManager.domains` property, which **does not exist** (the call is
    `+[NSFileProviderManager getDomainsWithCompletionHandler:]`), and reading only registered domains
    would hide the repair row in exactly the case that needs it: `NSFileWriteFileExistsError` is the
    state where the domain is *not* registered. The mock's "Signed out · local files kept" row is an
    account record, not a `getDomains` hit. Usage is omitted (not zeroed) whenever the quota cache is
    empty — first launch and a cold cache as much as sign-out; signed-out is the account row's
    connection state, not a missing `about.get`.
21. The signed-out surface (`menubar-signed-out.html`) offers a single `Sign in again` action
    that hands off to SCR-0002, and states that already-downloaded files stay put and un-uploaded
    local changes are kept.
22. The attention section renders error rows supplied by SCR-0018's classification, grouped by
    cause with that group's own action button; this feature owns the layout and the grouped
    presentation, not the classification or copy.
23. All UI conforms to `DESIGN.md`: tokens from `packages/design-tokens` (never literal hex), the
    lamp accent reserved for materialization/progress/pinned/primary action, per-row transfer
    state always in the mono face with tabular figures, no text below 11pt, and static-first —
    motion is added only when `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` is
    false (SwiftUI: `@Environment(\.accessibilityReduceMotion)`), observed live via
    `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`. `prefers-reduced-motion` is a
    CSS query and has no meaning in this target; the mocks' use of it is a web-mock artefact.
24. `syncing` is the only animated status-item state (`menubar-icon-states.html`). Its animation
    is driven by SwiftUI inside the `MenuBarExtra` label, is suspended whenever clause 23's
    reduce-motion signal is set, and is suspended when no transfer is in flight. If measurement
    (B2) shows the animation cannot be driven at acceptable idle cost through `MenuBarExtra`, the
    fallback is a static `syncing` glyph — not a migration to `NSStatusItem` — because
    `NSStatusItem` is required for custom *drawing* in the status item (`claude-local.md` §4.2,
    `<MISSING_DATA>`) and this feature draws no live content there.
25. No surface implies that quitting stops sync, that Free Up Space and Keep Offline are
    opposites, or presents rate limiting / automatic eviction / offline as a fault (`DESIGN.md`).
26. State derivation, throughput formatting, ETA computation, status-item precedence and
    row-state mapping live in the SPM `AppCore` module; `AppMain` stays a thin SwiftUI shell
    (`docs/TESTING.md`, `apps/macos/project.yml`). Every framework type this feature touches
    (`NSFileProviderManager`, `Progress`, the XPC proxy, the store reader) is reached through a
    protocol declared in `AppCore`, so the acceptance criteria below can run under `swift test`
    with no extension and no signing.
27. All user-facing strings live in a String Catalog (`Localizable.xcstrings`) in the app target;
    no user-facing literal is inlined in a view. This exists so clause 25 has an artefact to
    check against.
28. The host target carries App Group, `keychain-access-groups`, App Sandbox and
    `network.client` entitlements; `com.apple.developer.fileprovider.testing-mode` is never
    present in a Release build (`SYNTHESIS.md`).

## Acceptance criteria

Each criterion names its lane: **[unit]** runs under `swift test` against `AppCore` protocols;
**[snapshot]** renders a view and compares images; **[build]** inspects a built product;
**[device]** is a manual, recorded check on hardware and cannot be automated — it is signed off
with a dated note and an attached screen recording, not by CI.

1. **[device]** With the host quit (verified by `pgrep -x Scrim` returning nothing), a download
   started in Finder runs to completion and the file materializes. Recorded run attached.
2. **[unit]** Given two `Progress` fixtures sampled at t and t+Δ with known
   `completedUnitCount` deltas, `AppCore`'s rate function returns `(Δbytes / Δt)` within one
   byte/sec, and its ETA returns `(totalUnitCount - completedUnitCount) / rate`. A fixture whose
   `completedUnitCount` mutates produces a changed readout on the next sample. **Idle is asserted
   the way the framework actually reports it:** a fixture with `totalUnitCount == 1`,
   `completedUnitCount == 1` and `isFinished == true` produces the idle readout and no rate string,
   and a second fixture with `isFinished == false` and a non-zero `completedUnitCount` delta still
   produces a rate. The earlier form asserted `totalUnitCount == 0`, which the header says never
   happens — that fixture was green against a state the framework does not produce, and the failure
   would have surfaced only at AC14, on a device, late.
3. **[unit]** The observer type declares its `Progress` handles in stored properties: a test
   constructs the observer, drops every external reference to the injected progress objects,
   forces a collection point, mutates them through a retained test handle, and asserts the
   readout still changes — proving the observer, not the caller, owns the lifetime. (This is the
   assertable form of clause 5's retain rule; the framework's own KVO behaviour is out of a unit
   test's reach and is covered by AC 14.)
4. **[unit]** A store row in state `queued` with zero bytes transferred renders exactly
   `Waiting`, and does so while injected progress reports a non-zero in-flight total for other
   items.
5. **[unit]** Invoking Pause calls `disconnect(reason:options:)` exactly once per **eligible**
   domain with the reason string `"Paused by you in Scrim"`; Resume calls `reconnect()` exactly once
   per eligible domain, and **zero** times for an account whose connection state is `signed-out` and
   zero times for a domain with `userEnabled == NO` (SCR-0004 clauses 16a and 24). The two zero
   assertions are the point of this criterion, not an addendum: a global Resume over every registered
   domain is the natural implementation and it is the wrong one. Asserted against a fake conforming
   to `AppCore`'s domain-manager protocol.
5a. **[unit]** Pin, unpin, cancel and retry each write exactly one row to SCR-0001's `commands`
   table and issue no `getService` call. With the extension not running, the row is still written and
   the view model reports accepted intent rather than a retryable failure (clause 11).
5b. **[unit]** An account row with no registered domain still appears in the accounts list, and a
   registered domain with no account row appears as the orphan row (SCR-0004 clauses 21a and 23).
   Guards the union read — reading only `getDomainsWithCompletionHandler` hides the repair row in
   exactly the case that needs it.
6. **[unit]** With a two-domain fake where one `disconnect` succeeds and one throws, the derived
   status is `error` (not `paused`), the view model names the still-running domain, and the retry
   action it exposes targets only that domain (clause 10).
7. **[device]** With sync paused, Finder displays the passed reason string for the domain.
   Recorded screenshot attached.
8. **[unit]** The storage view model exposes `driveUsedBytes`/`driveLimitBytes` and
   `localMaterializedBytes` as separate typed fields fed by two separate protocol providers. A
   test supplies deliberately different values from each provider and asserts each field carries
   its own provider's value; a second test supplies a quota provider that throws and asserts the
   local figure still renders. (The original phrasing — "never rendered from the same source
   value" — was a property no test can quantify over; this is its assertable form.)
9. **[unit]** The Drive line renders only from `usage`, `limit` and `usageInDrive`; a test
   asserts the rendered breakdown labels contain no service name other than Drive, guarding
   clause 18 against the mock's unbuildable Gmail/Photos row.
10. **[snapshot]** Each of the six status-item states produces a distinct rendered image at
    18×18pt as a **template** asset (single alpha mask — light and dark are the system's tint of
    the same mask, so one template snapshot per state is the whole assertion, not three), and a
    distinct accessibility label. The test asserts pairwise inequality across all fifteen pairs
    and pairwise label inequality. Perceptual distinguishability in monochrome (clause 3) is a
    `design-review` judgement, not a hash comparison, and is signed off there.
11. **[unit]** Precedence: a fixture that is simultaneously syncing and carries an error row
    resolves to `error`; a fixture that is signed-out and carries an error resolves to
    `signed-out`; a fixture with a transfer completed 1s ago resolves to `complete` and the same
    fixture at `completeHoldSeconds + 1` resolves to `idle` (clause 4's separating predicate).
12. **[unit]** An XPC call against a fake that never replies resolves as a timeout within the
    configured interval and produces a retryable UI state; the test asserts the call site
    completes, that the elapsed time is bounded by the configured timeout, and that no error
    escapes unhandled.
13. **[unit]** With `pendingTruncated == true` in the store fixture, the transfer list renders its
    truncation notice and the header renders no total count.
14. **[device]** On hardware with a real domain, starting a download moves the menu bar readout
    within 5s and it continues to move for the transfer's duration — the end-to-end check that
    clause 5's retain rule holds against the real framework, which AC 3 can only approximate.
15. **[unit]** The failed-row type's reason is a non-optional non-empty-checked value, so a row
    with no reason does not compile; a test asserts the rendered row contains the reason text and
    both `Try again` and `Reveal in Finder`.
16. **[unit]** A string lint over `Localizable.xcstrings` (clause 27) fails on any value matching
    an explicit denylist — `quit`/`quitting`/`close the app`/`turn off` within the same string as
    `sync`/`syncing`/`transfer`/`upload`/`download`. This is a substring guard, not a semantic
    one: it catches regression, and a claim that no copy *implies* quitting stops sync is a
    `design-review` judgement recorded there.
17. **[build]** The Release-configuration built product's entitlements contain App Group,
    `keychain-access-groups`, App Sandbox and `network.client`, and do **not** contain
    `com.apple.developer.fileprovider.testing-mode` (`codesign -d --entitlements`). Debug may
    contain it.
18. **[build]** No Swift source under `apps/macos/Sources` contains a literal hex colour or a
    `Color(red:green:blue:)` initialiser (clause 23's token rule), asserted by a grep gate.

## Out of scope

- Error **classification** and the four failure-class copy/actions — SCR-0018
  (`SCR-error-surfaces.md`), which owns `menubar-errors.html` semantics.
- Conflict listing and keep-both resolution — SCR-0017 (`SCR-conflict-handling.md`,
  `menubar-conflicts.html`).
- The sync-status checklist / diagnostics surface — `SCR-diagnostics-and-rebuild.md`
  (`menubar-diagnostics.html`).
- The Settings window and all `settings-*.html` surfaces.
- Onboarding, OAuth, Keychain storage and any credential refresh — SCR-0002
  (`SCR-drive-oauth-keychain.md`). This feature issues no auth call and holds no token.
- The shared store schema, migrations and write-ownership rule — SCR-0001.
- Executing pin/eviction work; this feature issues the command and renders the result.
- Enumerating the pending set or the materialized-item set; both are extension-side work whose
  results this feature reads from the store (clauses 8, 19).
- Calling any Drive API; `about.get` is the extension's call (clause 19).
- Finder badges, custom actions and pre-flight alerts — SCR-0009, SCR-0010.

## Assumptions

- **A1.** `menubar-icon-states.html` is the authority for the status-item set, so `complete` is a
  real sixth variant — verified against the mock, which names exactly idle · syncing · complete ·
  paused · error · signed-out. `INDEX.md` row 1 still names `offline` as the sixth and is stale
  against the built mock; that is an `INDEX.md` defect to correct, not an open design question.
  Offline is treated per `DESIGN.md` as normal operation, surfaced in popover copy.
- **A2.** `MenuBarExtra` with `.menuBarExtraStyle(.window)` is the implementation, matching the
  existing scaffold and the research note that it is the higher-fidelity route for progress bars
  and lists (`claude-local.md` §4.2). `NSStatusItem` is not a fallback for cost: the corpus names
  it as necessary only for custom *drawing* in the status item, which clause 24 declines to do.
  A migration would be a re-architecture, so B2's outcome changes the animation, not the host.
- **A3.** The shared store (SCR-0001) exposes a read API for the transfer queue, pin set,
  attention rows, quota cache and pending-set summary before this feature integrates; until it
  lands, the host reads a protocol-backed fake so every `[unit]` criterion runs without the
  extension (clause 26).
- **A4.** The expanded transfers list is a separate `Window` scene, not a popover variant — the
  mock draws a titlebar window.
- **A5.** Per-row `Cancel` is expressed as a store-level queue mutation plus, for in-flight items,
  `Progress.cancel()`; there is no framework call to cancel an arbitrary queued transfer.
- **A6.** Refresh is **poll-driven with event hints**: a ~30s status-derivation poll is armed
  unconditionally and is the correctness path, with the store's change notification as a hint to
  reread early and popover presentation as a forced reread (clause 12). Both earlier framings here
  were wrong — "no polling timer" fails silently on a missed wake, and "the observation API is the
  correctness path" double-counts one mechanism, because that API is itself the Darwin notify centre.
  Throughput remains KVO-only and is never polled. The pending set enumerator's `refreshInterval` is **not** repurposed as the UI
  cadence: it describes how often that one extension-side enumerator refreshes, the host does not
  hold the enumerator (clause 8), and transfer rows change far faster than it. An earlier draft
  of this spec asserted the opposite and contradicted its own clause 12.
- **A7.** A timeout talking to a not-running extension is **not** a status-item state. Clause 3
  fixes the set at six variants, so a timeout renders as in-popover copy plus the retry
  affordance while the status item holds its last known state; it escalates to `error` only if
  the store's own error rows say so.

## Decisions and remaining open questions

Both blocking items were settled on 2026-08-15 by out-of-family review
(`docs/reviews/review-SCR-0008.md`). Nothing here blocks planning or implementation.

- **B1 — the storage breakdown. Decided: `Drive · Other Google services`, by subtraction.**
  `menubar-storage.html` draws `Drive 38.4 GB · Gmail 2.4 GB · Photos 0.4 GB`, and `about.get`'s
  `storageQuota` has no per-service split. Dropping the line entirely is worse than a two-part split:
  the mock exists so Drive quota is not read as "disk on this Mac", *and* so "Drive is full" is not
  read as "Gmail is fine, so this must be local". An API-true two-part split keeps both lessons.
  **Cost if wrong:** "Other Google services" may quietly include Drive trash — a slightly broad label,
  not a fabricated Gmail figure, which would be a false public claim of the kind
  `docs/MARKETING-FEATURES.md` is graded on. `menubar-storage.html` needs the mock edit before this
  panel is built: the Gmail/Photos row is **deleted**, not implemented. AC9 already guards the
  service-name set and now matches the decision.
- **B2 — the animated `syncing` glyph. Decided: not a blocker; keep it, measure during
  implementation.** The spec already carries a defined static fallback (clause 24 / A2), so the spike
  cannot change the architecture. Holding a P1 observer app's whole control plane on an unmeasured
  idle-cost measurement is how it misses the P0 extension work it exists to watch. **Cost if wrong:**
  we ship the static glyph — a small visual loss, recoverable in a day — against a blocked menu bar,
  which is not.
- **Transfer list: window or popover variant? Decided: A4, a separate `Window` scene.** The mock is a
  titlebar window, and a popover that can grow to hundreds of rows is the failure A4 exists to avoid.
  The syncing popover already carries a compact "last N" list (clause 14). Adding a compact slice
  later is cheap; unpicking hundreds of rows from a popover is not.
- **Not-running-extension XPC timeout: 2s, tunable.** AC12 is written against a configured value, so
  the number never blocked planning. Presentation is settled by A7.
- **Does `complete` deserve its own glyph?** Open, and deliberately left to the eye: clause 4
  separates it from `idle` by a hold timer, and if `design-review` judges the two indistinguishable
  in monochrome, collapsing to five states is a smaller change than inventing a distinction. Not a
  blocker — it changes one glyph, not a code path.

## Risks

- **Frozen readout.** Failing to retain `globalProgress` produces a menu bar that never moves and
  looks like a sync failure (`claude-local.md` §3.1). Mitigated by clause 5, AC 3 (ownership) and
  AC 14 (the on-device check that a unit test cannot stand in for).
- **Empty queue mid-transfer.** Any drift back to the pending set as the queue source reproduces
  the documented empty-queue-during-upload bug (`claude-local.md` §4.1).
- **Store dependency, and it is load-bearing.** Clauses 7, 8, 12, 17, 18, 19 and 22 now all read
  through SCR-0001, whose shared-WAL-across-App-Group premise is the research run's one contested
  design point (`SYNTHESIS.md`, disagreement 3 — `claude-local` returns INSUFFICIENT_EVIDENCE and
  notes Nextcloud ships XPC rather than a shared DB). Moving the quota, materialized-bytes and
  pending-set figures out of the host into the store (the correct fix for their evidence
  contradiction) *increases* this exposure. If the spike lands on XPC-only, every one of those
  clauses changes its read path, and this feature should not be planned before that spike
  resolves.
- **Extension not running.** `fileproviderd` launches the extension on demand; a control plane
  that assumes a live peer will hang the popover (`claude-local.md` §4.2). It also means the
  store's quota and materialized-bytes figures can be arbitrarily stale on a cold boot, which is
  what clause 19's staleness fallback exists for.
- **Quota cost and staleness.** `about.get` is 5 units against the 325,000 units/min/user ceiling
  (`SYNTHESIS.md`), and it is now charged once per domain, so a multi-account user multiplies it.
- **Pause semantics.** `disconnect(reason:)` is domain-wide; with multiple accounts a partial
  failure leaves some domains disconnected and some not. Covered by clause 10 and AC 6 — the
  earlier draft named this risk while its requirements and its single `paused` status state made
  it unrepresentable.
- **Deployment-target divergence.** The repo targets macOS 14.0 while the research corpus
  recommends building against the macOS 15 API set. Nothing here needs a macOS 15 symbol, but any
  later clause that reaches for one (known-folder sync, volume-backed domains,
  `NSFileProviderSearching` at `macos(26.0)`) needs an `@available` gate and a macOS 14 path.
- **Design drift.** Ten mocks and one popover: implementing them as ten independent SwiftUI views
  invites token and spacing divergence. Route the built UI through `design-review` before
  sign-off — it also owns the two judgements this spec deliberately declined to fake into tests
  (monochrome distinguishability, AC 10; "implies quitting stops sync", AC 16).

## Progress — built 2026-08-15 (`feat/SCR-0008-menubar`)

`pnpm install --frozen-lockfile && pnpm typecheck && pnpm build` exits 0.
`cd apps/macos && swift build && swift test` exits 0 at **218 tests, 11 skipped, 0 failures**
(baseline before this item: 107 tests, 6 skipped).

**Where it lives.** `apps/macos/Sources/AppCore/MenuBar/` (derivation, throughput, pause, commands,
refresh, the row and section models), `apps/macos/Sources/AppUI/MenuBar/` (glyphs, popover, panels,
transfers window, copy), `apps/macos/Sources/AppUI/Resources/Localizable.xcstrings`, and the two
generated token files. `AppMain/App.swift` is the shell: `MenuBarExtra` label, popover, a `Window`
scene for the full list, and no termination hook.

**Criteria met under `swift test`:** 2, 3, 4, 5, 5a, 5b, 6, 8, 9, 10, 11, 12, 13, 15, 16, 18, plus
the four the review flagged as uncovered (clauses 15, 17, 21, 25).

**Parked, with the test present and explicitly skipped:** AC1, AC7, AC14 and AC17 are device- or
signing-gated (`MenuBarDeviceLaneTests`), and B2's Instruments measurement with them. AC17's
*source* half — the entitlements file the build is told to sign — is asserted; its built-product
half needs `codesign -d --entitlements` on a signed Release build.

**Divergences, recorded rather than glossed:**

- The String Catalog ships in `AppUI`, not the app target, so AC16's lint runs inside `swift test`
  (plan-SCR-0008 already recorded this). It is also **read at runtime** rather than through
  `String(localized:)`: measured on Swift 6.3.3, SwiftPM copies an `.xcstrings` verbatim and does
  not compile it, so every key would otherwise resolve to itself under the gate.
- Type floors at 11pt everywhere. `_scrim.css` sets the mono state vocabulary and section titles at
  10px; clause 23 and `DESIGN.md` both say never below 11, and the spec wins.
- `GlobalProgressKind` rather than `ProgressKind`: Foundation already exports the latter, and the
  collision is invisible inside the module but ambiguous in any test target importing both.
- KVO observes `completedUnitCount`, `totalUnitCount` and `fractionCompleted`. `fileCompletedCount`
  and `fileTotalCount` are `Optional<Int>` bridges with no resolvable ObjC name and trap at runtime
  with *"Could not extract a String from KeyPath"* — measured. The item counts are read on each
  sample, which the byte-count wakes already schedule.

**Three reads SCR-0001 has not shipped** are behind protocols with `Unavailable*` implementations
that omit their figure rather than inventing a zero (A3): the Drive quota cache, the pending-set
summary, and the aggregate materialized-bytes split. Two small additive changes were made to
SCR-0001's merged code because the criteria turn on them: `CommandName.cancelTransfer` (clause 11,
AC5a) and `PinOccupancy.residentCount` (clause 17's counted numerator — `itemCount` is what is
known, `residentCount` is what is done). `pauseDomain` / `resumeDomain` were left in place here as
stale and unused, with the note that SCR-0001's own next edit removes them. **That edit happened on
2026-08-15**: both cases are gone from `CommandName`, and the property this spec's dispatcher test
asserted — that no `HostIntent` maps to either — is now enforced by the compiler, since there is no
longer a name to map onto.

**Also changed:** `design/mocks/html/menubar-storage.html` carries B1's edit (the Gmail/Photos row
is deleted, not implemented), and SCR-0002's `AuthPalette` and OAuth loopback page now read the
generated tokens — AC18's scan as written failed on shipped SCR-0002 literals.
