# SCR-error-surfaces — the four things that actually go wrong

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P1
**Source:** deep research — `claude-local.md` §5.3; mocks `menubar-errors.html`, `state-*.html`, `auth-repair.html`

## What

Classify and present the four real failure classes — signed out, Drive full, rate limited, local
disk full — each with its own action, plus the sync-status checklist.

## Why

They need four different responses and three of them are not faults. Google's backoff is normal
operation during a large first sync and presenting it as an error generates support load for a
system working correctly. Drive-full is fixed in Google's account, not on this Mac, so offering
local cleanup wastes the user's time. And an authentication error makes Finder **stop retrying
until re-triggered**, which means the repair screen is not a notification — it is the only thing
that restarts sync.

## Acceptance sketch

- A 403/429 shows as backing-off with a next-attempt time, never as a failure.
- `insufficientQuota` routes to Drive storage, never to local disk cleanup.
- A revoked token surfaces the repair path, and repairing it resumes sync without a relaunch.
- Automatic eviction under disk pressure is explained after the fact, naming what was kept.
- Errors are grouped by cause rather than listed per file.

## Open questions

- Which of these deserve a system notification versus only the menu bar?
