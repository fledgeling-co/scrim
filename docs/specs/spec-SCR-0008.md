# SCR-0008 — The menu bar control plane

**Status:** Needs input — two blocking items (B1, B2) under Open questions
**Surface:** macOS (`apps/macos`) · **Pipeline:** native / device-gated · **Priority:** P1
**Brief:** `docs/features-to-triage/consumed/SCR-menubar-status-app.md`
**Mocks:** `design/mocks/html/menubar-icon-states.html`, `-popover-idle`, `-popover-syncing`,
`-popover-paused`, `-transfers-expanded`, `-pinned-roots`, `-storage`, `-accounts`, `-signed-out`;
`-errors` **for layout only** — its rows, grouping semantics and copy belong to SCR-0018.

> **Review-lane note (2026-08-15).** The adversarial review of this spec ran **in-family** — a
> Claude model reviewing a Claude-authored spec — because the out-of-family lane
> (`codex gpt-5.6-sol`) is rate-limited until 2026-08-20. Shared-blind-spot risk is therefore
> unretired; re-run the review out-of-family before this spec grounds a shipped claim.

## Summary

The host app: a `LSUIElement` menu-bar agent that **observes and commands** the File Provider
extension and is never required for sync to run. It ships a status item with distinct states, a
popover (transfers, pinned roots, storage, attention, accounts), an expanded transfers window,
and pause/resume. All sync work happens in the extension; this app owns no authoritative state.

## Context & evidence

- **The engine is the extension.** Host app + extension + shared App Group container + shared
  Keychain access group, and *neither process's in-memory state may be authoritative*
  (`SYNTHESIS.md`, "What all five agree on"). `DESIGN.md` makes it a hard UI rule: the interface
  must never imply that quitting the menu bar app stops sync.
- **Throughput.** `globalProgress(for:)` accepts only `.uploading` and `.downloading`, gives item
  counts + bytes transferred + total bytes, **resets its grand total to 0 when idle**, updates on
  the main queue, and "you must retain the progress item, and observe its changes through
  key-value observing" — not retaining it is the classic cause of a readout that never moves
  (`claude-local.md` §3.1, §4.2).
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
- **Storage is two numbers.** Drive quota comes from Drive's `about.get` (`storageQuota`), a Read
  costing **5 quota units**, and should be cached; local materialized bytes come from
  `enumeratorForMaterializedItems()`, which the system uses to hand the extension the list of
  items currently on disk (`claude-local.md` §4.1, §4.2; mock `menubar-storage.html`).
- **Accounts are domains.** One `NSFileProviderDomain` per Google account, each its own sidebar
  entry; multi-account switching is domain add/remove, not app state (`claude-local.md` §4.2).
- **Eviction recurses, download does not** (`SYNTHESIS.md`), so Keep Offline is a tracked
  commitment with progress and durable resume and must never be styled as a sibling of Free Up
  Space (`DESIGN.md`).
- Target is macOS 14+ (`apps/macos/project.yml` `deploymentTarget: macOS 14.0`); Tahoe (macOS 26)
  adds nothing to File Provider beyond `NSFileProviderSearching` (`SYNTHESIS.md`).

## Requirements

1. The host ships as a menu-bar agent: `LSUIElement: YES`, no Dock icon, `MenuBarExtra` with
   `.menuBarExtraStyle(.window)` (already scaffolded in `apps/macos/Sources/AppMain/App.swift`).
2. Quitting or force-quitting the host must not stop, pause or degrade sync. The host issues no
   teardown, `disconnect`, or domain mutation on `applicationWillTerminate`.
3. The status item renders six visually distinct 18×18pt variants per
   `menubar-icon-states.html`: idle, syncing, complete, paused, error, signed-out. Each is
   distinguishable in monochrome (template rendering) and carries a distinct accessibility label.
4. The status item's state is derived from, in precedence order: signed-out → error →
   paused → syncing → complete/idle. Precedence is a pure function over observed state and is
   unit-testable in `AppCore`.
5. The host retains a strong reference to `globalProgress(for: .downloading)` and
   `globalProgress(for: .uploading)` per domain for the process lifetime and observes each via
   KVO on the main queue (`claude-local.md` §3.1).
6. Aggregate throughput (bytes/sec, items remaining, estimated time) is computed only from those
   retained progress objects. When both report a grand total of 0 the header renders the idle
   copy, never "0 B/s".
7. Transfer rows are read from the shared store's transfer queue (SCR-0001), not from the pending
   set. A queued-but-not-started item renders the mono state `Waiting`.
8. The pending set is consumed only as a stuck-work signal, and when
   `NSFileProviderPendingSetEnumerator.isMaximumSizeReached` is true the UI must not present the
   list as complete (`claude-local.md` §4.1).
9. Pause calls `NSFileProviderManager.disconnect(reason:options:)` on every active domain with
   the user-facing reason string `"Paused by you in Scrim"`; Resume calls `reconnect()`. No local
   "paused" flag gates transfers.
10. Commands to the extension (pause, resume, pin, cancel, retry, sign-in refresh) travel over
    XPC obtained through `NSFileProviderManager.getService(named:for:)`. Every call has an
    explicit timeout and an extension-not-running path that surfaces as a retryable UI state, not
    a crash or an indefinite spinner (`claude-local.md` §4.2).
11. Cold state (pin set, queue, error rows, per-account totals) is read from the shared App Group
    store; the host caches nothing across a popover open as authoritative and refreshes on a
    Darwin notification wake plus on popover presentation.
12. The popover's default (idle) layout matches `menubar-popover-idle.html`: one-line verdict,
    last-checked time, account section with item count, kept-offline total, Drive storage bar,
    and the `Open in Finder` / `Settings…` rows. No activity feed when idle.
13. The syncing popover matches `menubar-popover-syncing.html`: header verdict + throughput +
    ETA, per-row direction glyph, name, mono state, inline progress bar for active rows, per-row
    cancel, and a `Show all transfers` affordance.
14. The paused popover matches `menubar-popover-paused.html`: Resume as the primary action, the
    reason string shown as what Finder displays, the waiting list, and the statement that files
    already on this Mac stay available.
15. `Show all transfers` opens a separate window (`menubar-transfers-expanded.html`) grouped
    Downloading / Uploading / Needs attention / Done, with per-row byte counts and, for failed
    rows, the failure reason plus `Try again` and `Reveal in Finder`. A failed row never reads
    only "Failed".
16. The pinned-roots section (`menubar-pinned-roots.html`) lists each pinned root with a real
    per-root completion figure and byte total sourced from the store's pin set — never an
    estimate — and states that pins survive a restart.
17. The storage panel (`menubar-storage.html`) shows Drive quota and local materialized bytes as
    two separate figures with two separate bars, splits local into kept-offline (not evictable)
    and cached (macOS may reclaim), and never combines them into one bar.
18. Drive quota is fetched via `about.get` and cached, with a visible staleness fallback; the
    panel never blocks popover presentation on a network call (`claude-local.md` §4.2).
19. The accounts list (`menubar-accounts.html`) enumerates domains via
    `NSFileProviderManager.domains`, shows per-account item count, usage and state pill, and
    presents no "active account" mode — all domains are mounted simultaneously.
20. The signed-out surface (`menubar-signed-out.html`) offers a single `Sign in again` action and
    states that already-downloaded files stay put and un-uploaded local changes are kept.
21. The attention section renders error rows supplied by SCR-0018's classification, grouped by
    cause with that group's own action button; this feature owns the layout and the grouped
    presentation, not the classification or copy.
22. All UI conforms to `DESIGN.md`: tokens from `packages/design-tokens` (never literal hex), the
    lamp accent reserved for materialization/progress/pinned/primary action, per-row transfer
    state always in the mono face with tabular figures, no text below 11px, static-first with
    motion added only under `prefers-reduced-motion: no-preference`.
23. No surface implies that quitting stops sync, that Free Up Space and Keep Offline are
    opposites, or presents rate limiting / automatic eviction / offline as a fault (`DESIGN.md`).
24. State derivation, throughput formatting, ETA computation, status-item precedence and
    row-state mapping live in the SPM `AppCore` module; `AppMain` stays a thin SwiftUI shell
    (`docs/TESTING.md`, `apps/macos/project.yml`).
25. The host target carries App Group, `keychain-access-groups`, App Sandbox and
    `network.client` entitlements; `com.apple.developer.fileprovider.testing-mode` is never
    present in a Release build (`SYNTHESIS.md`).

## Acceptance criteria

1. With the host quit, a download started in Finder runs to completion — asserted by observing
   file materialization with no host process running.
2. `AppCore` throughput derived from injected `Progress` fixtures equals the fixture's
   `completedUnitCount`/`totalUnitCount`; a fixture that mutates emits a changed readout, and a
   test that drops the strong reference reproduces the frozen readout (regression guard for
   clause 5).
3. A store row in state `queued` with zero bytes transferred renders exactly `Waiting`, and does
   so while `globalProgress` reports a non-zero in-flight total for other items.
4. Invoking Pause results in `disconnect(reason:options:)` being called once per active domain
   with the reason string `"Paused by you in Scrim"`; Resume results in one `reconnect()` per
   domain. Asserted against a fake `NSFileProviderManager` façade.
5. On-device: with sync paused, Finder displays the passed reason string for the domain.
6. The storage panel emits two distinct figures — Drive used/total from `about.get` and local
   materialized bytes from `enumeratorForMaterializedItems()` — and a test asserts they are never
   rendered from the same source value.
7. Each of the six status-item states produces a different rendered image hash at 18×18pt and a
   different accessibility label; a snapshot test covers light, dark and template rendering.
8. Status-item precedence: given a state fixture that is simultaneously syncing and has an error
   row, the item renders `error`.
9. An XPC call to a not-running extension resolves within the configured timeout and produces a
   retryable UI state; the test asserts no unbounded wait and no unhandled error.
10. With `isMaximumSizeReached == true`, the transfer list renders its truncation notice and the
    header does not claim a complete count.
11. A failed transfer row in the expanded window renders its reason text plus `Try again`; a
    test asserts no row can render with an empty reason.
12. Popover copy contains no string implying that quitting stops sync — asserted by a string
    lint over the localized strings file.

## Out of scope

- Error **classification** and the four failure-class copy/actions — SCR-0018
  (`SCR-error-surfaces.md`), which owns `menubar-errors.html` semantics.
- Conflict listing and keep-both resolution — SCR-0017 (`SCR-conflict-handling.md`,
  `menubar-conflicts.html`).
- The sync-status checklist / diagnostics surface — `SCR-diagnostics-and-rebuild.md`
  (`menubar-diagnostics.html`).
- The Settings window and all `settings-*.html` surfaces.
- Onboarding, OAuth and Keychain storage — SCR-0002 (`SCR-drive-oauth-keychain.md`).
- The shared store schema, migrations and write-ownership rule — SCR-0001.
- Executing pin/eviction work; this feature issues the command and renders the result.
- Finder badges, custom actions and pre-flight alerts — SCR-0009, SCR-0010.

## Assumptions

- **A1.** `menubar-icon-states.html` is the authority for the status-item set, so `complete` is a
  real sixth variant. `INDEX.md` row 1 names `offline` as the sixth; offline is treated per
  `DESIGN.md` as normal operation, surfaced in popover copy rather than as its own glyph.
- **A2.** `MenuBarExtra` with `.menuBarExtraStyle(.window)` is the implementation, matching the
  existing scaffold and the research note that it is the higher-fidelity route for progress bars
  and lists (`claude-local.md` §4.2). An `NSStatusItem` fallback is a measured decision, not a
  default (see Open questions).
- **A3.** The shared store (SCR-0001) exposes a read API for the transfer queue, pin set and
  attention rows before this feature integrates; until it lands, the host reads a protocol-backed
  fake so `AppCore` tests run without the extension.
- **A4.** The expanded transfers list is a separate `Window` scene, not a popover variant — the
  mock draws a titlebar window.
- **A5.** Per-row `Cancel` is expressed as a store-level queue mutation plus, for in-flight items,
  `Progress.cancel()`; there is no framework call to cancel an arbitrary queued transfer.
- **A6.** Popover refresh cadence follows the pending set enumerator's `refreshInterval` rather
  than a fixed timer.

## Open questions

- `MenuBarExtra` vs a hand-rolled `NSStatusItem`: no published idle CPU/memory benchmark exists
  for macOS 14–26 (`claude-local.md` §4.2, `<MISSING_DATA>`). Measure under Instruments with a
  10k-item pending set before committing.
- Does the transfer list need a window-style popover variant, or is the separate window (A4) the
  right split for a list that can run to hundreds of rows?
- Is `offline` a distinct status-item glyph (INDEX row 1) or popover copy only (A1)? Needs a
  design-review call.
- Does the host observe `globalProgress` per domain and aggregate, or is a single cross-domain
  readout acceptable when two accounts are transferring at once?
- What is the not-running-extension XPC timeout, and does a timeout render as `error` or as a
  neutral "checking" state on the status item?

## Risks

- **Frozen readout.** Failing to retain `globalProgress` produces a menu bar that never moves and
  looks like a sync failure (`claude-local.md` §3.1). Mitigated by clause 5 and acceptance 2.
- **Empty queue mid-transfer.** Any drift back to the pending set as the queue source reproduces
  the documented empty-queue-during-upload bug (`claude-local.md` §4.1).
- **Store dependency.** Clauses 7, 11, 16 and 21 depend on SCR-0001, whose shared-WAL-across-App-
  Group premise is the run's one contested design point (`SYNTHESIS.md`, disagreement 3). If the
  spike lands on XPC-only, the host's read path changes shape.
- **Extension not running.** `fileproviderd` launches the extension on demand; a control plane
  that assumes a live peer will hang the popover (`claude-local.md` §4.2).
- **Quota cost and staleness.** `about.get` is 5 units against the 325,000 units/min/user ceiling
  (`SYNTHESIS.md`); an uncached poll on every popover open is both wasteful and a latency risk.
- **Pause semantics.** `disconnect(reason:)` is domain-wide; with multiple accounts a partial
  failure leaves some domains disconnected and some not, and the UI must report that honestly
  rather than as a boolean.
- **Design drift.** Ten mocks and one popover: implementing them as ten independent SwiftUI views
  invites token and spacing divergence. Route the built UI through `design-review` before sign-off.
