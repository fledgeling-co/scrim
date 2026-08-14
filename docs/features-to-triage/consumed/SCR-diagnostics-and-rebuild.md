# SCR-diagnostics-and-rebuild — when Finder looks wrong

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P2
**Source:** deep research — `claude-local.md` §6.1, `perplexity.md` §2

## What

`requestDiagnosticCollection` wired to a Report a Problem flow, plus a "rebuild this location"
action that removes and re-adds the domain while keeping downloaded files.

## Why

Stale and ghost File Provider domains left by uninstalled apps or OS upgrades are a documented,
recurring failure, and the user-visible symptom is a Finder location that is simply wrong. Apple
provides both a diagnostic collection API and a logging profile; using them beats asking users for
screenshots.

## Acceptance sketch

- Collecting diagnostics produces a file including the system's own File Provider logs.
- No token or file content appears anywhere in the bundle.
- Rebuild removes and re-adds the domain, and downloaded files survive.
- Rebuild is refused while transfers are in flight, with a reason.

## Open questions

- Should verbose logging expire automatically? It measurably slows sync.
