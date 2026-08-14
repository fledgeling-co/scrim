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
  working" (`claude-local.md` §5.1) — so the loss is routine and not the user's doing. The three
  causes the copy names ("revoked, the password changes, or the account is inactive for a long
  time") come from `menubar-signed-out.html`, not from §5.1: the corpus documents revocation and
  expiry only. Password change and inactivity are a copy choice, unverified against Google's
  documentation, and are to be confirmed or dropped before the surface ships.
- **`SYNTHESIS.md`** ("Facts to design against") is the authority for pause-is-not-an-error and for
  the pending set being a stuck-work rather than work-in-progress view.

## Requirements

### Classification

1. A single pure classifier shall be a **total function** over any sync failure — an
   `NSFileProviderError`, a Drive HTTP response, or a local `errno` — returning either exactly one
   **cause** from a closed enumeration (`signedOut`, `driveFull`, `rateLimited`,
   `localDiskPressure`, `offline`, `other`) or the explicit result `none`. `none` is reserved for
   the inputs clauses 7 and 8 name and is not a member of the cause enumeration; every other input
   returns a cause, with `other` as the catch-all.
2. `signedOut` shall be produced by revoked/expired refresh-token state and by any operation
   returning `NSFileProviderError.notAuthenticated`.
3. `driveFull` shall be produced by `NSFileProviderError.insufficientQuota` and by a Drive HTTP 403
   whose error reason denotes storage exhaustion, and shall never be produced by a local free-space
   condition.
4. `rateLimited` shall be produced by HTTP 429 and by a Drive HTTP 403 whose error reason denotes
   rate limiting (`rateLimitExceeded`, `userRateLimitExceeded` — `openai-gpt56.md` § backoff).
   Clauses 3 and 4 share HTTP 403, so the classifier shall discriminate on the response's error
   `reason` field and shall not classify on status code alone. Where a 403's reason is absent or
   not one the classifier recognises, it shall resolve the ambiguity against the cached
   `storageQuota` (clause 21) — at or over the storage limit yields `driveFull`, under it yields
   `rateLimited` — and shall never default to either cause on the status code.
5. `localDiskPressure` shall be produced by local write failures for want of space (`ENOSPC`) and by
   an observed system-initiated eviction, and shall never be produced by a Drive quota condition. A
   shrinking materialized set is not on its own a system-initiated eviction: extension-initiated
   `evictItem` runs (SCR-0016), unpins and local deletes all shrink it too, so the classifier shall
   subtract every delta attributable to a recorded local operation and treat only the unattributed
   residual as system eviction. A shrink with no residual is not a failure at all and is never
   handed to the classifier.
6. `offline` shall be produced by `NSFileProviderError.serverUnreachable` and by transport-level
   reachability failure.
7. The raw error value `-1002` in `NSFileProviderErrorDomain` — surfaced under both names
   `syncAnchorExpired` and `pageExpired`, which `spec-SCR-0005.md` establishes are "the **same raw
   value** (`-1002`)" and cannot be told apart by name — shall classify as `none` per clause 1: it
   is neither a cause nor a presented condition. It is handled by re-enumeration and is never shown
   to the user.
8. A domain that has been deliberately paused via `disconnect(reason:)` shall classify as `none`;
   pause is a state, not a failure.

### Presentation

9. Presented conditions shall be grouped **by cause**, one entry per cause per account, carrying an
   affected-item count — never one entry per file.
10. Each cause shall carry **at most one** primary action: `signedOut` → Sign in; `driveFull` →
    Manage Drive storage; `rateLimited`, `localDiskPressure` and `offline` → no action. Only
    `driveFull` carries a secondary, "Show the file", and only when that entry's affected-item
    count is exactly 1 — a per-file action is meaningless on a grouped entry (clause 9). The two
    mocks differ and the split is: `state-drive-full.html`, the whole-account surface, carries the
    storage action alone; `menubar-errors.html`, whose entry reads "1 file couldn't upload", is the
    count-of-1 case and is the only place "Show the file" appears. Where the two disagree on
    emphasis, the storage action is primary, since it is the action that clears the cause.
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
  unrecognised error maps to exactly one expected cause (the unrecognised error to `other`).
  Asserts totality — no input returns nothing and none returns two results.
- **AC2** — Discrimination of the shared 403, in three parts (guards clause 4). (a) A 403 carrying
  `rateLimitExceeded` or `userRateLimitExceeded` — the reason strings the corpus does cite
  (`openai-gpt56.md` § backoff) — yields `rateLimited`. (b) A 403 carrying the storage-exhaustion
  reason yields `driveFull`, driven by a fixture **recorded from a live Drive response**, not by a
  reason string invented in the test; until such a response has been captured (Q1) this part does
  not gate. (c) The fallback, which is assertable today: a 403 whose reason is absent or
  unrecognised yields `driveFull` when cached `storageQuota` is at or over the limit and
  `rateLimited` when it is under, and never resolves on the status code alone. A further test
  asserts the two causes are never conflated across all three parts.
- **AC3** — No input produces `driveFull` from a local free-space condition, and none produces
  `localDiskPressure` from a Drive quota condition (guards clauses 3 and 5). A materialized-set
  shrink fully attributable to a recorded `evictItem` run, unpin or local delete produces no cause.
- **AC4** — Error code `-1002` in `NSFileProviderErrorDomain` (the single raw value behind both
  `syncAnchorExpired` and `pageExpired`, per `spec-SCR-0005.md`) and a disconnected domain each
  return `none` and produce no presented condition. Asserted on the code's value, since the two
  names cannot be told apart.
- **AC5** — Given 40 failing items across 2 causes, the presentation model returns 2 entries with
  counts summing to 40, not 40 entries; and the `driveFull` entry at count 40 offers no "Show the
  file" secondary, while the same entry at count 1 does (guards clauses 9 and 10).
- **AC6** — The `rateLimited` entry exposes a next-attempt timestamp and is excluded from the
  needs-attention count; snapshot assert that it carries no error styling class.
- **AC7** — A string/DOM assertion over the rendered `driveFull` surface finds no reference to local
  disk, cache, or freeing space on this Mac, and finds the "will not help" statement.
- **AC8** — The `rateLimited` entry's next-attempt time equals the next-attempt timestamp the retry
  scheduler stored, renders as a time rather than a raw interval, and re-renders when that timestamp
  changes. The backoff schedule itself — `min(((2^n)+jitter), maximum_backoff)`, fresh jitter per
  retry, the 32 s / 64 s ceiling — is SCR-0007's machinery and is asserted there, not here; this
  spec consumes the value it publishes.
- **AC9** — Integration: revoke the token against a live domain, confirm the repair surface appears;
  complete sign-in; confirm queued uploads proceed with no Finder relaunch and no domain re-add, and
  that `signalErrorResolved` + `signalEnumerator(.workingSet)` were both issued.
- **AC10** — Unit, over the report generator rather than the OS: given a pair of materialized-set
  snapshots in which items disappeared with no recorded local `evictItem` run, unpin or delete
  against them, the report states bytes reclaimed equal to the summed recorded sizes of exactly
  those items, carries clause 13's four statements, and lists no pinned item. A second pair in
  which the same shrink is fully attributable to a recorded local run produces no report. Forcing
  genuine system-initiated eviction is not automatable, so real-eviction behaviour — including
  whether the pin set survives it, which is macOS policy and not this feature's — is observed once
  during live testing and recorded against Q4; it does not gate.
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
  eviction case only. **Boundary to settle:** `spec-SCR-0016.md` R14 specifies the same
  automatic-eviction explanation as clause 13 here, in the same words. One of the two must own it;
  the split taken here is that SCR-0016 owns detection and attribution of the shrink (its Q2) and
  this spec owns the cause and its presentation, and SCR-0016's spec should record the same
  boundary.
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
- **A3** — Drive's 403 error payload carries a machine-readable `reason` that separates clauses 3
  and 4. This holds asymmetrically on the evidence: the **rate-limit** reasons are cited —
  `openai-gpt56.md` (§ backoff, High Confidence) names "`429`, `rateLimitExceeded`,
  `userRateLimitExceeded`" against Google's usage-limits page — while no reason string for storage
  exhaustion appears anywhere in `docs/deep-research/`. `storageQuotaExceeded` appears only in
  `spec-SCR-0007.md` R19, itself uncited. Clause 4's cached-quota fallback is what covers the
  unverified side; see Q1.
- **A4** — Bytes reclaimed by automatic eviction (clause 13) are computed as the delta between a
  periodically-snapshotted materialized-set size and the current one, via
  `enumeratorForMaterializedItems()`, **less** every shrink attributable to a recorded local
  operation — `evictItem` (SCR-0016), unpin, or delete — since all three pass through the extension
  and are logged there. macOS gives no eviction callback (`spec-SCR-0016.md` Q2 asks the same
  question), so the figure is approximate, the attribution window needs a value in planning, and it
  is presented as approximate.
- **A5** — Notification delivery uses `UNUserNotificationCenter` from the host app, with
  authorization requested at first need rather than at launch. The corpus says nothing about
  notifications; this is a plain platform default.
- **A6** — "Signed out" is per-account: with two domains, one signed-out account produces one entry
  and does not affect the other's presentation.
- **A7** — The 750 GB/day upload block classifies as `rateLimited`, **not** `driveFull`. Buying
  Google storage does not lift a daily throughput cap, so routing it to clause 10's "Manage Drive
  storage" would commit exactly the R1 misroute. Nothing in the corpus says how the cap is
  signalled — `claude-local.md` §5.3 documents the cap and its 24-hour block but no status or
  reason for it, and the only 403 it documents for quota exhaustion is `User rate limit exceeded`,
  which clause 4 already maps to `rateLimited`. `spec-SCR-0007.md` R20 reaches the same place from
  the other side: the cap, if distinguishable at all, "does not present as a Drive-full state". If
  a live cap rejection is ever captured (SCR-0007's Open question 2) it earns its own copy naming
  the 24-hour window inside the `rateLimited` surface, where clause 11's next-attempt time is the
  end of that window; it does not move to `driveFull`.

## Open questions

- **Q1** — Which exact Drive error `reason` value denotes storage exhaustion on a 403? The
  rate-limit side is settled (A3: `rateLimitExceeded`, `userRateLimitExceeded`); the storage side is
  not, and clause 3 depends on it. Resolve against the Drive v3 error reference during planning and
  capture a live 403 to fixture it. Clause 4's cached-`storageQuota` fallback covers the gap either
  way, so record the extra call's cost against the 5-unit Read in clause 21.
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

## Delivered

Built on branch `scr-0018-classifier`. `Cause` / `FailureClassifier` / `EvictionReporter` /
`PresentedCondition` / `RecoverySignaller` / `CauseNotifications` / `SyncChecklist` /
`ErrorRowStore` in `apps/macos/Sources/AppCore/Failure/`; `CauseCopy`, `CauseSurfaces` and
`SyncChecklistView` in `Sources/AppUI/Failure/`.

Four decisions this build took, each where the text left a fork:

- **`isFault` is a property of `Cause`, not a flag a caller sets.** `localDiskPressure` carries its
  origin inside the case (`.writeFailed` / `.automaticEviction`) so the plan's "same cause,
  different fault flag" holds while `isFault` stays one exhaustive switch. This makes clause 15's
  needs-attention set `{signedOut, driveFull, localDiskPressure(.writeFailed)}` rather than the
  two the clause lists — the plan is the later reading, and the shipped `ErrorClass` already draws
  the same line (`diskFull` is a fault, `automaticallyEvicted` is not).
- **`ErrorClass.driveQuotaExceeded` added** (SCR-0001's enum). Drive-full had no storable class, so
  clause 20 was unrepresentable; `remoteRejected` would have conflated it with everything else the
  server rejects. A test asserts `Cause.isFault` and `ErrorClass.isFault` agree case by case.
- **An ambiguous 403 with no cached quota classifies as `other`**, not as either side. Clause 4
  forbids defaulting on the status code, and `other` renders neutral.
- **A 403’s storage reason is recognised but unproven** (`storageQuotaExceeded`, Q1). AC2b is
  present and skipped naming the missing live fixture; the cached-quota fallback that actually
  covers the storage side is asserted unskipped.

Skipped and named: **AC2b** (needs a captured live 403), **AC9** (device — the repair round trip,
which is what settles Q3), **AC10**'s real-eviction half (Q4 — macOS gives no callback and will not
evict on demand). Q2 is answered as clause 22 wrote it and asserted. Q5 is unresolved but no longer
blocking: `signalErrorResolved` accepts `insufficientQuota`, so `driveFull` recovers through the
same path as `signedOut`.

`design/mocks/html/menubar-errors.html` now tints by `isFault` — `driveFull` was reading as calm as
rate limiting — and its header counts faults only, which is what clause 15 asks for.
