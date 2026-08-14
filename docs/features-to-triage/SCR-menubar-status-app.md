# SCR-menubar-status-app — the menu bar control plane

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P1
**Source:** deep research — `claude-local.md` §4.1, §4.2; mocks `design/mocks/html/menubar-*.html`

## What

The `MenuBarExtra` host: status item states, popover with transfers, pinned roots, storage,
errors and account list, plus pause/resume.

## Why

The extension does the syncing; this app observes and commands, and must never be required for
sync to run. Two framework facts shape it. **`globalProgress(for:)` must be retained** and observed
via KVO on the main queue — not retaining it is the classic cause of a readout that never moves.
And the **pending set is a stuck-work view, not a work-in-progress view**: a newly created local
file never appears in it even during a multi-minute upload, so queued work must come from our own
store or the queue renders empty mid-transfer. Pause is `disconnect(reason:)`/`reconnect()`, which
makes Finder show our reason string, rather than a local flag that generates error state.

## Acceptance sketch

- Quitting the app does not stop sync; files continue to download.
- Byte throughput matches the system's aggregate progress, and updates while transfers run.
- A queued-but-not-started upload renders as `Waiting`.
- Pause stops transfers and Finder displays the reason string we passed.
- Storage shows Drive quota and local materialized bytes as two separate figures.
- The status item reflects idle / syncing / paused / error / signed-out distinctly at 18pt.

## Open questions

- `MenuBarExtra` or `NSStatusItem`? No published idle-cost comparison exists; measure under Instruments.
- Does the popover need a window-style variant for the transfer list, or is a separate window right?
