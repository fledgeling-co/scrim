# spec-SCR-0018 — The four things that actually go wrong

- **Status:** Triaged — ready to plan
- **Surface:** macos (File Provider extension classifier + host menu-bar presentation)
- **Priority:** P1
- **Brief:** `docs/features-to-triage/consumed/SCR-error-surfaces.md`
- **Mocks:** `design/mocks/html/menubar-errors.html`, `auth-repair.html`, `state-drive-full.html`,
  `state-rate-limited.html`, `state-disk-full.html`, `state-offline.html`,
  `menubar-signed-out.html`, `menubar-diagnostics.html`
- **Depends on:** SCR-0001 (durable shared store), SCR-0002 (OAuth + Keychain), SCR-0004 (domain),
  SCR-0008 (menu-bar shell that hosts these surfaces)

## Summary

One classifier that turns every sync failure into exactly one of a small set of **causes**, and the
menu-bar surfaces that present each cause with its own action. The four the brief names — signed
out, Drive full, rate limited, local disk pressure — plus offline, which `DESIGN.md` explicitly
lists among the classes that must not read as faults.

Two facts shape the whole feature. First, `notAuthenticated` makes the system **stop retrying until
re-triggered**, so the repair screen is not a notification — it is the mechanism that restarts sync.
Second, three of the five causes are normal operation, and presenting them as errors generates
support load for a system working correctly (`DESIGN.md`, "Writing").

## Context & evidence

- **Auth stops the world.** `claude-local.md` §2.1, verbatim on `fetchContents`: "`notAuthenticated`
  / `serverUnreachable` produce a user alert and stop retrying until re-triggered. The system
  considers any other errors to be transient, and automatically retries." Same section:
  `noSuchItem` "causes the system to delete the local copy".
- **The error vocabulary is fixed.** `claude-local.md` §5.5 lists the available signalling set —
  `localVersionConflictingWithServer`, `versionNoLongerAvailable`, `filenameCollision`,
  `deletionRejected`, `insufficientQuota`, `cannotSynchronize`, `excludedFromSync` — cleared with
  `signalErrorResolved(_:)` on `NSFileProviderManager`.
- **Rate limiting is Google's normal backpressure.** `claude-local.md` §5.3, verbatim: quota
  exhaustion returns `403: User rate limit exceeded`; backend checks may return `429: Rate limit
  exceeded`; the prescribed formula is `min(((2^n)+random_number_milliseconds), maximum_backoff)`
  with the random component ≤1,000 ms "recalculated each retry to prevent synchronized waves of
  client requests", and `maximum_backoff` "typically 32 or 64 seconds". Corroborated by
  `openai-gpt56.md` (§ backoff, High Confidence).
- **Drive-full is not a local problem.** Quota state comes from Drive's `about.get`
  (`storageQuota`), not from FileProvider, and is a Read at 5 quota units — cache it
  (`claude-local.md` §4.2). The framework-side signal is `insufficientQuota` (§5.5). Separately,
  daily upload is capped at 750 GB and "exceeding blocks uploads for 24 hours" (§5.3 quota table).
- **Automatic eviction is not ours.** `claude-local.md` §2.3, verbatim: "The system will evict local
  files automatically and without involving your file provider extension when there is an urgent
  need for disk space… The system will evict the minimum set of least recently used files
  necessary," and "The system will only evict a file that you report as uploaded." The local
  materialized set is readable via `enumeratorForMaterializedItems()` (§4.1), which is how a
  post-hoc "what was removed" report is computed.
- **Offline is degradation, not failure.** `DESIGN.md`: "Three of the four failure classes are not
  faults. Rate limiting, automatic eviction and offline are normal operation." Mock
  `state-offline.html` leads with what still works.
- **The host may not be talking to a live extension.** The extension is launched on demand by
  `fileproviderd`, so "every XPC call needs a timeout and a not-running path" (`claude-local.md`
  §4.2). Pause is `disconnect(reason:options:)` / `reconnect()`, not error state (same section).
- **Anchor expiry is invisible.** A rejected page token maps to `NSFileProviderError.syncAnchorExpired`
  and the system re-enumerates from scratch (`claude-local.md` §1, §5.2 gap note) — it is recovery,
  not a user-facing cause.
- **Token loss has ordinary causes.** Refresh tokens are "valid until revoked or expired", with
  per-client/per-user issuance limits where exceeding them means "older refresh tokens will stop
  working" (`claude-local.md` §5.1) — which is why the copy names revocation, password change and
  inactivity rather than blaming the user.
- **`SYNTHESIS.md`** ("Facts to design against") is the authority for pause-is-not-an-error and for
  the pending set being a stuck-work rather than work-in-progress view.

## Requirements

### Classification

1. A single pure classifier shall map any sync failure — an `NSFileProviderError`, a Drive HTTP
   response, or a local `errno` — to exactly one **cause** from a closed enumeration:
   `signedOut`, `driveFull`, `rateLimited`, `localDiskPressure`, `offline`, `other`.
2. `signedOut` shall be produced by revoked/expired refresh-token state and by any operation
   returning `NSFileProviderError.notAuthenticated`.
3. `driveFull` shall be produced by `NSFileProviderError.insufficientQuota` and by a Drive HTTP 403
   whose error reason denotes storage exhaustion, and shall never be produced by a local free-space
   condition.
4. `rateLimited` shall be produced by HTTP 429 and by a Drive HTTP 403 whose error reason denotes
   rate limiting. Clauses 3 and 4 share HTTP 403, so the classifier shall discriminate on the
   response's error `reason` field and shall not classify on status code alone.
5. `localDiskPressure` shall be produced by local write failures for want of space (`ENOSPC`) and by
   an observed system-initiated eviction, and shall never be produced by a Drive quota condition.
6. `offline` shall be produced by `NSFileProviderError.serverUnreachable` and by transport-level
   reachability failure.
7. `syncAnchorExpired` and `pageExpired` shall classify as neither a cause nor a presented
   condition; they are handled by re-enumeration and are never shown to the user.
8. A domain that has been deliberately paused via `disconnect(reason:)` shall not produce any cause;
   pause is a state, not a failure.

### Presentation

9. Presented conditions shall be grouped **by cause**, one entry per cause per account, carrying an
   affected-item count — never one entry per file.
10. Each cause shall carry exactly one primary action, per its mock: `signedOut` → Sign in;
    `driveFull` → Manage Drive storage (with a secondary "Show the file"); `rateLimited` → no action;
    `localDiskPressure` → no action; `offline` → no action.
11. `rateLimited` shall be presented as backing off, never as a failure, and shall display the
    next-attempt time and progress-so-far counts (`state-rate-limited.html`). It shall carry no
    error styling and shall not contribute to any "needs attention" count.
12. `driveFull` shall route only to Google account storage. No `driveFull` surface shall offer,
    link to, or mention local disk cleanup, and it shall state that freeing space on this Mac will
    not help.
13. `localDiskPressure` caused by system eviction shall be reported **after the fact**, stating the
    bytes reclaimed, that macOS removed local copies of files opened but not kept offline, that
    those files download again on open, and that kept-offline folders were not touched.
14. `offline` shall lead with what still works — the byte total materialized on this Mac — before
    naming anything queued.
15. Only `signedOut` and `driveFull` shall count toward the menu bar's "needs attention" total;
    `rateLimited`, `localDiskPressure` and `offline` shall not.
16. All copy shall follow `DESIGN.md`: about the user's Drive and this Mac rather than the sync
    engine, naming the fix rather than blaming the user, buttons naming the outcome. `--bad` is
    reserved for `signedOut` and `driveFull`; the non-fault causes use neutral or `--cool` treatment
    and never `--lamp`.

### Repair and resolution

17. The auth repair surface shall state that nothing has been lost, quantifying both the bytes
    already on this Mac and the count of changed-but-unuploaded files, and shall offer sign-in as
    primary and account removal as a quiet secondary (`auth-repair.html`).
18. Completing sign-in shall resume sync without a Finder relaunch, a remount, or a domain re-add:
    the extension shall clear the condition with `signalErrorResolved(_:)` and re-trigger work with
    `signalEnumerator(for: .workingSet)`.
19. Every presented condition shall clear automatically when its underlying state clears, without
    the user dismissing it.
20. Cause state shall live in the shared store (SCR-0001) and be readable by the host without the
    extension running; every host→extension call in this feature shall carry a timeout and a
    not-running path.
21. Drive quota shall be read from `about.get` (`storageQuota`) and cached; `driveFull` presentation
    shall not issue a Drive request per render.

### Notifications

22. Exactly two causes shall be permitted to raise a system notification: `signedOut` and
    `driveFull`. The remaining causes are menu-bar-only.
23. A notification shall be raised at most once per (account, cause) transition into that cause, and
    shall not repeat while the cause persists.

### Sync-status checklist

24. The checklist (`menubar-diagnostics.html`) shall render one row per precondition — signed in,
    Finder location mounted, reading changes from Drive, applying to this Mac, Drive storage
    available, disk space available — each with a state of ok / in-progress / waiting / failed and a
    mono detail value.
25. Each failed checklist row shall map to the same cause as the classifier produces, so a row and
    the grouped entry above it never disagree.
26. The checklist shall render from stored state alone and shall degrade to "unknown" rows rather
    than blocking when the extension is not running.

## Acceptance criteria

- **AC1** — Table-driven over the classifier: each of `notAuthenticated`, `insufficientQuota`,
  `serverUnreachable`, HTTP 429, 403+rate-limit reason, 403+storage reason, `ENOSPC` and an
  unrecognised error maps to exactly one expected cause. Asserts total function, single result.
- **AC2** — 403+rate-limit reason yields `rateLimited` and 403+storage reason yields `driveFull`;
  a test asserts the two are never conflated (guards clause 4).
- **AC3** — No input produces `driveFull` from a local free-space condition, and none produces
  `localDiskPressure` from a Drive quota condition (guards clauses 3 and 5).
- **AC4** — `syncAnchorExpired`, `pageExpired` and a disconnected domain each produce no cause and
  no presented condition.
- **AC5** — Given 40 failing items across 2 causes, the presentation model returns 2 entries with
  counts summing to 40, not 40 entries.
- **AC6** — The `rateLimited` entry exposes a next-attempt timestamp and is excluded from the
  needs-attention count; snapshot assert that it carries no error styling class.
- **AC7** — A string/DOM assertion over the rendered `driveFull` surface finds no reference to local
  disk, cache, or freeing space on this Mac, and finds the "will not help" statement.
- **AC8** — Backoff scheduling matches `min(((2^n)+jitter), maximum_backoff)` with jitter ≤1,000 ms
  freshly drawn per retry and a configured ceiling of 32 s or 64 s; assert monotonic growth to the
  ceiling and that two consecutive retries at the same `n` differ.
- **AC9** — Integration: revoke the token against a live domain, confirm the repair surface appears;
  complete sign-in; confirm queued uploads proceed with no Finder relaunch and no domain re-add, and
  that `signalErrorResolved` + `signalEnumerator(.workingSet)` were both issued.
- **AC10** — Integration: force system eviction under disk pressure, confirm the after-the-fact
  report states bytes reclaimed and that every item in the pin set is still materialized.
- **AC11** — Notification test: entering `signedOut` raises one notification; remaining in
  `signedOut` across three classifier passes raises none; entering `rateLimited`,
  `localDiskPressure` or `offline` raises none.
- **AC12** — With the extension not running, the checklist renders within the host's timeout with
  unknown rows and no hang; every failed row's cause equals the classifier's cause for the same
  underlying state.

## Out of scope

- Eviction **mechanics** — `evictItem`, its failure taxonomy (`unsyncedEdits`, `nonEvictable`,
  `nonEvictableChildren`, `EBUSY`, `EMLINK`), partial-success reporting and
  `state-partial-eviction.html` — SCR-0016. This spec classifies and presents the *automatic*
  eviction case only.
- Conflict detection, conflict copies and `menubar-conflicts.html` — SCR-0017.
- OAuth flow, PKCE, loopback redirect and Keychain storage — SCR-0002. This spec consumes token
  validity and triggers sign-in; it does not implement it.
- `requestDiagnosticCollection`, the Report a Problem flow and "Reset this location" — SCR-0014.
  This spec owns the checklist rows only, not the two buttons beneath them.
- Finder badges and the needs-attention decoration — SCR-0009, which consumes clause 15's set.
- The menu-bar shell, popover chrome, transfers list and pause control — SCR-0008.
- Retry/upload machinery itself (resumable sessions, 4xx-restarts-the-upload) — SCR-0007.
- Settings surfaces, onboarding, and any marketing copy.

## Assumptions

- **A1** — `offline` is in scope as a fifth condition despite the brief naming four, because
  `DESIGN.md` lists it among the classes that must not read as faults and `state-offline.html` is
  inside the brief's cited `state-*.html` mock glob. If cut, clauses 6, 14 and 15 drop cleanly.
- **A2** — The sync-status checklist belongs here, per this brief's "plus the sync-status
  checklist", even though `spec-SCR-0008.md` assigned `menubar-diagnostics.html` wholesale to
  SCR-0014. The split taken is rows here, buttons there; SCR-0014's spec should record the same
  boundary.
- **A3** — Drive's 403 error payload carries a machine-readable `reason` (e.g. a rate-limit reason
  versus a storage-quota reason) that reliably separates clauses 3 and 4. The corpus documents the
  status codes and the message strings but not the reason enumeration; see Q1.
- **A4** — Bytes reclaimed by automatic eviction (clause 13) are computed as the delta between a
  periodically-snapshotted materialized-set size and the current one, via
  `enumeratorForMaterializedItems()`. macOS gives no eviction callback, so the figure is
  approximate and is presented as such.
- **A5** — Notification delivery uses `UNUserNotificationCenter` from the host app, with
  authorization requested at first need rather than at launch. The corpus says nothing about
  notifications; this is a plain platform default.
- **A6** — "Signed out" is per-account: with two domains, one signed-out account produces one entry
  and does not affect the other's presentation.
- **A7** — The 750 GB/day upload block classifies as `driveFull` (its user-visible shape is "uploads
  are refused, and the fix is not on this Mac"), with copy naming the 24-hour window rather than
  storage.

## Open questions

- **Q1** — Which exact Drive error `reason` values denote storage exhaustion versus rate limiting on
  a 403? Clause 4 depends on it. Resolve against the Drive v3 error reference during planning; if no
  reliable discriminator exists, fall back to consulting cached `storageQuota` at classification
  time and record the extra call's cost.
- **Q2** — Which causes deserve a system notification (the brief's own open question)? Clause 22
  answers it as `signedOut` + `driveFull` on the grounds that they are the only two with a user
  action; confirm before build.
- **Q3** — Does `signalErrorResolved(_:)` alone restart work after `notAuthenticated`, or is
  `signalEnumerator(.workingSet)` required, or neither sufficient without a domain reconnect?
  Clause 18 requires both defensively; measure on a live domain, since this is the single mechanism
  the whole repair path rests on.
- **Q4** — Is there any observable signal for system-initiated eviction other than diffing the
  materialized set (A4)? If not, clause 13's report latency is bounded by the snapshot interval,
  which needs a value.
- **Q5** — Does `insufficientQuota` returned from `createItem`/`modifyItem` stop retrying like
  `notAuthenticated`, or is it treated as transient per the §2.1 catch-all? Determines whether
  `driveFull` also needs an explicit re-trigger after the user frees Drive space.

## Risks

- **R1** — The 403 ambiguity (Q1) is the highest-consequence classification bug in the feature:
  misrouting rate limiting to `driveFull` sends a user to buy Google storage they do not need, and
  misrouting the reverse hides a real blockage behind "this is normal". AC2 exists for it.
- **R2** — Over-reporting during first sync. A large first sync legitimately produces sustained
  429/403 rate limiting across thousands of items. If clause 9's grouping or clause 15's exclusion
  regresses, the first-run experience becomes a wall of red for a system working correctly — the
  exact support load `DESIGN.md` warns about.
- **R3** — If Q3 resolves badly and no in-process call reliably restarts sync after
  `notAuthenticated`, the repair path degrades to requiring a domain remove/re-add, which is
  user-visible and risks the local cache. This should be measured before planning commits to
  clause 18's wording.
- **R4** — Eviction reporting is inferential (A4). A wrong bytes-reclaimed figure, or a report that
  arrives an hour late, is worse than no report — it reads as the app having deleted files itself.
  Prefer suppressing the report over publishing a figure the snapshot cannot support.
- **R5** — Cause state is written by the extension and read by the host across the shared store. If
  the write is not atomic with respect to the Darwin-notification wake, the menu bar can render a
  cleared error or miss a new one; SCR-0001's write-ownership rule is what this feature depends on.
- **R6** — `--bad` styling is applied by cause, not by severity, so any later cause added to the
  enumeration must pick a side in clause 15 explicitly. An unclassified cause defaulting to `other`
  must render as neutral, never as an error.
