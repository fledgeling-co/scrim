# Scrim — Testing Strategy

BP §15 posture: bias toward end-to-end coverage over unit tests; type checking IS a test (tsgo in the gate); tests are part of the feature, never a later sweep. Assert real **data**, not just "it rendered" — a screen full of placeholders passes a naive load test while hiding a broken pipeline.

## Harness map

| Surface | Harness | Run | Covers |
|---|---|---|---|
| `apps/web` | Playwright (`e2e/`) | `pnpm --filter web test:e2e` | golden-path flows; build suites with the acceptance-e2e skill |
| `apps/macos` | XCTest over SPM `AppCore` | `cd apps/macos && swift test` | UI-free app logic (keep AppMain a thin shell) |
| `apps/macos` | XCTest over SPM `AppUI` | `cd apps/macos && swift test` | SwiftUI screens and their copy. Views live in the `AppUI` SPM target, not `AppMain`, so `swift build` compiles them — a view written into `AppMain` is only ever built by Xcode and ships outside the gate |

## macOS opt-in lanes

Two kinds of check are present but skipped by default, each naming its reason in the skip
message rather than being deleted:

- **Device-verified criteria** (SCR-0002 A14/A15) need a reboot, a signed build with a real
  team prefix, or a real Google account. They are `XCTSkip`ped and recorded in the owning
  plan's manual checklist.
- **`SCRIM_LOOPBACK_LIVE_TEST=1`** binds a real `127.0.0.1` listener for the OAuth loopback
  round trip. Off by default: binding a listening socket can raise a firewall prompt, and a
  gate that can hang is worse than one that skips.

## Rules of the harness

- The pre-push gate runs `lint + typecheck + build`; unit suites run via `pnpm test`; e2e/device suites run on demand and before release — a default `test` must never require Docker (BP §15).
- Run flows **twice** — the second run catches isolation and leftover-state bugs (acceptance-e2e discipline).
- For known-good fixtures, assert value-shaped strings (a digit, a `$`, a date) and explicitly NOT the placeholder (`—`, `N/A`).
- Never remove or weaken a test to make a change pass; if a test is wrong, say so and fix the test deliberately.
