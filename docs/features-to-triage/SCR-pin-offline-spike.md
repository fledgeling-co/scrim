# SCR-pin-offline-spike — settle how recursive offline actually works

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P0
**Source:** deep research — the panel's central disagreement; `claude-local.md` §2.2 vs `openai-gpt56.md` §1.7

## What

A measured spike, not a feature. Build both candidate implementations of "Keep Offline" on a
≥10,000-item, ≥8-deep tree and compare wall-clock time, peak memory, 403/429 rate and resume
behaviour after a forced kill. Output is a decision written into the repo.

## Why

This is the one thing the research could not settle and it changes the architecture.
`claude-local` argues for the declarative route — mark the folder
`downloadEagerlyAndKeepDownloaded`, leave descendants `inherited`, keep our own pin set, and never
own a recursion. `openai-gpt56` argues no recursive primitive is documented, so build a durable
bounded queue. **The SDK favours the declarative reading**: `inherited` is documented as "the
default policy on every item other than the root", and the eager policy states the system
automatically schedules a download when an inherited item enters such a folder. But nobody
documents how aggressively it materializes an existing subtree, or how that interacts with Drive's
325,000 units/min/user ceiling. `NSFileProviderNamespacePolicy`, cited by `openai-gpt56` as a beta
answer, **does not exist in the macOS 26.5 SDK** — verified. So the choice is between these two.

## Acceptance sketch

- Both implementations run to completion on the same ≥10k-item tree, recorded.
- Wall-clock, peak extension RSS, and count of 403/429 responses captured for each.
- Each is killed mid-run and resumed; duplicate transfers counted (target: zero).
- The pin set remains queryable for total size in both.
- A written decision lands in `docs/` naming the winner and the evidence.

## Open questions

- What is a realistic test corpus — synthetic, or a real Drive account?
- Does the declarative route give us enough progress granularity for the UI in SCR-menubar-status-app?
