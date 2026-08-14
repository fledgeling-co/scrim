# Scrim — Testing Strategy

BP §15 posture: bias toward end-to-end coverage over unit tests; type checking IS a test (tsgo in the gate); tests are part of the feature, never a later sweep. Assert real **data**, not just "it rendered" — a screen full of placeholders passes a naive load test while hiding a broken pipeline.

## Harness map

| Surface | Harness | Run | Covers |
|---|---|---|---|
| `apps/web` | Playwright (`e2e/`) | `pnpm --filter web test:e2e` | golden-path flows; build suites with the acceptance-e2e skill |
| `apps/macos` | XCTest over SPM `AppCore` | `cd apps/macos && swift test` | UI-free app logic (keep AppMain a thin shell) |

## Rules of the harness

- The pre-push gate runs `lint + typecheck + build`; unit suites run via `pnpm test`; e2e/device suites run on demand and before release — a default `test` must never require Docker (BP §15).
- Run flows **twice** — the second run catches isolation and leftover-state bugs (acceptance-e2e discipline).
- For known-good fixtures, assert value-shaped strings (a digit, a `$`, a date) and explicitly NOT the placeholder (`—`, `N/A`).
- Never remove or weaken a test to make a change pass; if a test is wrong, say so and fix the test deliberately.
