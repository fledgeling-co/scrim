# Out-of-family spec review — SCR-0008

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the spec's own review-lane note records that the only adversarial
pass was in-family, so shared blind spots were unexcluded. Codex (`gpt-5.6-sol`) is
rate-limited until 2026-08-20. This lane is not Codex but it is outside Claude's
family, which is the property that pass was buying. Recorded as a substitution,
not as the original gate.
**Date:** 2026-08-15
**Scope:** `docs/specs/spec-SCR-0008.md` in full, plus `spec-SCR-0001.md`,
`spec-SCR-0004.md`, `spec-SCR-0005.md`, `spec-SCR-0007.md`, `spec-SCR-0009.md`,
`spec-SCR-0015.md`, `spec-SCR-0016.md`, `spec-SCR-0018.md`, `DESIGN.md`, the
menubar mocks under `design/mocks/html/`, and the shipping headers
`MacOSX26.5.sdk/.../FileProvider.framework/Headers/{NSFileProviderManager,NSFileProviderDomain,NSFileProviderService,NSFileProviderReplicatedExtension,NSFileProviderDefines}.h`.

The two product mistakes this review was told to hunt — treating Free Up Space and
Keep Offline as siblings, and implying that quitting the menu bar app stops sync —
are **named correctly** in this spec (clause 2, clause 25, AC1, AC16). The expensive
bugs are elsewhere: the spec copies both halves of a self-contradictory research
paragraph, undoes a union-read that SCR-0004 already repaired, and asserts an idle
`globalProgress` value the header does not produce.

---

## Job 1 — Refute

### Header claims that are correct

These were re-read from `MacOSX26.5.sdk` headers, not from `claude-local.md`.

- **`globalProgress(for:)` kinds, retain, queue.** Only `.uploading` and
  `.downloading` are supported. “The progress will be updated on the main queue.
  It is to be retained by the caller and to be observed through KVO.”
  (`NSFileProviderManager.h` 282–287). Clause 5's retain rule is right. AC3 is
  the right unit shape for it; AC14 is the right device check.
- **Pending-set membership.** A new on-disk file is excluded even during a
  multi-minute upload; items appear only after they have been queued longer than
  the refresh interval and are already known to the provider
  (`NSFileProviderReplicatedExtension.h` 967–972). Clause 7 (rows from the store)
  and clause 8 (`isMaximumSizeReached` → `pendingTruncated`) are right.
  `isMaximumSizeReached` is `macos(13.0)` (`FILEPROVIDER_API_AVAILABILITY_V5_0_IOS`);
  the enumerator itself is `macos(11.3)`. The 14.0 target covers both.
- **`disconnect` / `reconnect`.** `disconnect(reason:options:completionHandler:)`
  and `reconnect(completionHandler:)` are on the manager
  (`NSFileProviderManager.h` 542–548). `isDisconnected` means the domain stays
  present and browsable and the extension stops receiving updates
  (`NSFileProviderDomain.h` 173–176). Non-temporary disconnect is “used in
  preparation of a log-out” (`NSFileProviderManager.h` 537). Clause 9's
  *mechanism* is right. Clause 15's “files already on this Mac stay available”
  matches the header.
- **`requestDownload` does not recurse.** “This method cannot be used to download
  directories recursively… materialization of the directory one level down only”
  (`NSFileProviderManager.h` 568–571). The Context paragraph and clause 17
  (counted denominator, `Queued` / `—`, no guessed total) are right, and they
  are the Keep Offline half of the asymmetry `DESIGN.md` requires.
- **`getService(named:for:)` exists**, with an `itemIdentifier`
  (`NSFileProviderService.h` 73–76). A restricted service is only reachable
  through that manager call (same header, 44–45). The method is real. It is not
  a domain-level pipe with no item, and it is not how pause works (Finding 1).
- **`NSFileProviderManager` is usable from the host.** “the extension, the main
  app containing the extension, sibling extensions… executables contained in
  the main app bundle (on macOS only)” (`NSFileProviderManager.h` 37–42).
- **`NSFileProviderDomainDidChange` / materialized-set / pending-set
  notifications** start only after `getDomainsWithCompletionHandler:`
  (`NSFileProviderDomain.h` 293–294; `NSFileProviderManager.h` 299, 330).

### Findings

**1. Clause 11 puts pause/resume on XPC. Clause 9 and SCR-0004 R22 put them
on `disconnect` / `reconnect` and forbid an XPC command. AC5 then reconnects
signed-out and `userEnabled == NO` domains.**

Clause 9: “Pause calls `NSFileProviderManager.disconnect(reason:options:)` on
every active domain with the user-facing reason string `"Paused by you in
Scrim"`; Resume calls `reconnect()`. No local "paused" flag gates transfers.”

Clause 11: “Commands to the extension (pause, resume, pin, unpin, cancel,
retry) travel over XPC obtained through
`NSFileProviderManager.getService(named:for:)`.”

SCR-0004 clause 22: “Per-account pause/resume is implemented as
`disconnect(reason:options:completionHandler:)` / `reconnect(completionHandler:)`
on that account's `NSFileProviderManager` and **nowhere else — no custom XPC
command**, no app-level "paused" flag.”

The research note the spec cites already contains both sentences, one after the
other (`claude-local.md` §4.2 table: XPC is the “Primary control plane:
credentials, pause/resume, pin commands”; next paragraph: “Pause/resume should
not be a custom XPC command”). In-family review copied both. They cannot both
ship.

`disconnect` is host → system. It does not need the extension running. Putting
pause on XPC means the not-running path clause 11 itself requires — timeout,
retryable UI — is how you *fail to pause*. Resume over XPC has the same shape.

AC5: “Resume calls `reconnect()` exactly once per domain.”
SCR-0004 clause 16a leaves a signed-out account **registered and disconnected**.
SCR-0004 clause 24 forbids `reconnect` on `userEnabled == NO`. A global Resume
that reconnects every domain wakes a token-less extension (the
authentication-failing state 0004 clause 16 exists to avoid) and fights the
System Settings switch 0004 cannot write.

The rest of clause 11 (pin, unpin, cancel, retry) collides with SCR-0001. R4:
the host writes only the command table. R13: `pinRoot` / `unpinRoot` /
`retryTransfer` are durable intent, “executed when it next runs,” not RPC.
Clause 11's not-running path *surfaces a retry* and drops the intent. SCR-0016
R2 then depends on “the XPC control plane (SCR-0008)” for eviction, so the
same loss hits Free Up Space.

**Correction.** Split the control plane by destination.

- Pause / Resume are `disconnect` / `reconnect` on each **eligible** domain's
  manager. Eligible = account connection state is not `signed-out`, and the
  freshly fetched domain has `userEnabled == YES`. No XPC, no `pauseDomain`
  command row. `getService` is not involved.
- Pin, unpin, cancel, retry, and the eviction run SCR-0016 asks this feature
  to request, are host-legal writes to SCR-0001's `commands` table. The
  not-running path is “row is queued, UI shows accepted intent,” not “timeout,
  please retry.” An XPC wake is optional and must not be the only write.
- AC5 asserts Resume issues `reconnect` once per eligible domain and **zero**
  times for a signed-out account and for a `userEnabled == NO` domain.

**2. Clause 20 (and the Summary) read accounts from
`NSFileProviderManager.domains`. That API does not exist, and the read
undoes the union SCR-0004 clause 23 already required.**

Summary: every number is “read from the shared store, read from a retained
`globalProgress`, or read from `NSFileProviderManager.domains`.”

Clause 20: “The accounts list (`menubar-accounts.html`) enumerates domains via
`NSFileProviderManager.domains`, shows per-account item count, usage and state
pill, and presents no "active account" mode.”

The header has no `domains` property. The call is
`+[NSFileProviderManager getDomainsWithCompletionHandler:]`
(`NSFileProviderManager.h` 242–244).

SCR-0004 clause 23, written after the out-of-family pass that caught this
exact hole: “Settings → Accounts and the **menu-bar Accounts popover** render
the **union** of (a) account rows in the shared store and (b) this provider's
domains from `getDomainsWithCompletionHandler`.” Reading only registered
domains hides the unregisterable repair row (`NSFileWriteFileExistsError` is
the case where the domain is *not* registered) and hides a signed-out account
if anyone ever deregisters. The mock draws “Signed out · local files kept”
(`menubar-accounts.html`). That row is an account record, not a
`getDomains` hit.

Clause 20's “Usage is omitted (not zeroed) for a domain with no cached quota,
which is the signed-out case the mock draws” is a second, independent miss:
first launch and a cold quota cache also have no figure. Signed-out is
SCR-0002 / SCR-0004 connection state, not a missing `about.get`.

**Correction.** Replace `NSFileProviderManager.domains` in the Summary and
clause 20 with `getDomainsWithCompletionHandler`. Clause 20 renders the same
union as SCR-0004 clause 23. Usage is omitted when the quota cache is empty,
for any reason. Signed-out is the account row's connection state. Add an AC
that an account row with no registered domain still appears, and that a
domain with no account row appears as the orphan (0004 21a).

**3. Clause 6 and AC2 assert `globalProgress` idles at a grand total of 0.
The header idles at 1, state `finished`.**

Context: “`globalProgress(for:)` … **resets its grand total to 0 when idle**.”

Clause 6: “When every retained progress reports a grand total of 0 — which
`globalProgress` does whenever it goes idle — the header renders the idle
copy and no rate is shown, never "0 B/s".”

AC2: “A fixture pair both reporting `totalUnitCount == 0` produces the idle
readout with no rate string.”

`NSFileProviderManager.h` 275–280, verbatim:

> `totalUnitCount` will only be reset when there are no operations left. …
> By default, when no matching kind operations are active, the progress has
> its values set to **1** and its state set to **finished**.

The “resets to 0” sentence is `claude-local.md` §3.1. It is not in the header
and not on the documented behaviour. This is the shared-prior failure the
in-family pass could not see: the same family wrote the research line and
then specified against it.

A clause 6 implementation that waits for `totalUnitCount == 0` never shows
idle on a real manager. One that treats any non-zero total as in-flight shows
`1` as one byte (or one item) forever and will emit the “0 B/s” / “1 B”
readout clause 6 exists to forbid. AC2 is green against a fixture the
framework will not produce. AC14 (the device check) is what will fail, late.

The header also says the object exposes *two* series — item counts and byte
counts (`NSFileProviderManager.h` 271–273). `completedUnitCount` is the byte
axis on a file-operation `Progress`; item remaining is
`fileTotalCount` / `fileCompletedCount`. Clause 6's “items remaining and
total bytes come from the same objects” is true and incomplete: they do not
come from the same *properties*.

**Correction.** Idle is: every retained progress has `isFinished == true`
(equivalently, no matching operations active). Never test
`totalUnitCount == 0`. Bytes/sec is sampled from `completedUnitCount` only
while `isFinished == false`. Rewrite AC2 to inject a finished progress
(`totalUnitCount == 1`, `completedUnitCount == 1`, `isFinished == true`) and
assert the idle copy and no rate string; a second fixture with
`isFinished == false` and a non-zero `completedUnitCount` delta still
produces the rate. Name `fileTotalCount` as the item source.

**4. Clause 4's precedence is a single-account function. The product is
multi-account, and a signed-out account is disconnected.**

Clause 4: “signed-out → error → paused (any domain disconnected) → syncing →
complete → idle.”

SCR-0004 A1 / clause 10: two domains, both mounted, no “current account.”
SCR-0004 16a: sign-out leaves the domain registered and `isDisconnected == true`.
SCR-0018 A6: “with two domains, one signed-out account produces one entry and
does not affect the other's presentation.”

Under clause 4, one signed-out account of two makes the status item
`signed-out` and hides the other account's syncing or error. If signed-out is
instead detected only when *every* account is signed out, the remaining
disconnected domain still trips “paused (any domain disconnected)” and the
working account looks paused. Clause 10 already refused that collapse for a
*partial pause* (“a mixed outcome [is] never [collapsed] into a boolean”).
Clause 4 then does the same collapse for signed-out and for any leftover
`isDisconnected`.

“`complete` decays to `idle` on a timer, **never on a state change**” is the
same class of bug in miniature. Read literally, a transfer that starts during
the hold stays `complete`. AC11 never crosses a live transfer with the hold.

**Correction.** Derive a per-domain activity first (signed-out, error, paused,
syncing, complete, idle) from that domain's account row, its freshly fetched
`NSFileProviderDomain`, its store error rows, and its retained progress.
Aggregate:

- `signed-out` only when there is no eligible (signed-in) domain;
- `error` if any eligible domain is in error, including a partial pause
  (clause 10);
- `paused` only when every eligible domain is disconnected;
- `syncing` if any eligible connected domain has in-flight progress;
- then the complete / idle hold.

A new transfer during the hold is `syncing`. “Never on a state change”
applies only to the complete → idle decay, and only while nothing
higher-precedence is true. AC11 gains a two-domain fixture (A signed-out, B
syncing → `syncing`) and a complete-hold + new transfer fixture.

**5. Clause 12 / A6 forbid the polling fallback SCR-0001 R18 requires, and
omit the store observer 0001 ships.**

Clause 12: “These two triggers are the whole refresh cadence — there is no
polling timer.”

A6: “Refresh is event-driven only — Darwin notification wake plus popover
presentation (clause 12).”

SCR-0001 R18: the store “documents that a **missed notification is
expected** — consumers must be correct under a polling fallback, and **no
correctness decision may be made on a notification alone**.” It also exposes
“(a) a change-observation API over the store and (b) a coalesced app-group
notification.”

The status item is always visible. `globalProgress` KVO covers throughput.
Error rows, pin-set totals, quota, pending-truncated, and signed-out
connection state do not. A missed Darwin wake leaves the item idle over a
`signedOut` / `driveFull` row until the user opens the popover — the support
load `DESIGN.md` assigns to presenting a working system as broken, in
reverse.

**Correction.** Three inputs, none of them “Darwin is truth”:

1. process-lifetime subscription to SCR-0001's store observation API (this is
   not a timer and is the path 0001 exists to provide);
2. Darwin notification as a hint to poke that observer;
3. popover presentation as a forced reread.

A slow correctness poll (status-item derivation only, on the order of 30s)
remains the 0001 R18 fallback if the observer is unavailable. Delete A6's
“there is no polling timer” as a correctness claim. Throughput stays KVO; do
not poll `globalProgress`.

### Header misread that is not load-bearing

Context: “Nothing in the corpus establishes that a host process may enumerate
the pending set directly, so `isMaximumSizeReached` reaches the host as store
state.” Same claim for `enumeratorForMaterializedItems()`: “it is an
extension-side call, not a host-side one.”

The header disagrees. The materialized enumerator “is unlike other
enumerators because the roles of the system and the **app/extension** are
reversed” (`NSFileProviderManager.h` 315–320).
`NSFileProviderMaterializedSetDidChange` / `NSFileProviderPendingSetDidChange`
are for “interested clients” after `getDomains`. Combined with the manager's
process list (host is listed), the host *may* enumerate both sets.

Do not move those enumerations onto the host. The store path is still right:
the host may be quit (clause 2), and SCR-0001 R4 forbids the host writing
sync-state. Correct the justification only: the host *must not* enumerate,
because of ownership and lifetime, not because the API is extension-only.

### Requirements with no covering AC (not otherwise above)

- **Clause 17** (pinned-root completion is counted, denominator may move,
  uneenumerated root is `Queued` / `—`). No AC. This is the Keep Offline
  half of the asymmetry. Add a unit fixture: three pin-set snapshots with a
  growing known-count, assert the fraction uses the current known count and
  that a root with zero known items renders `Queued` and `—`, never a
  predicted byte total.
- **Clause 25** (Free Up Space and Keep Offline are not opposites). AC16
  only denylists quit/sync substrings. The storage mock's only button is
  `Free up space…` (`menubar-storage.html`); the pinned-roots mock is a
  different surface and correctly states the asymmetry. SCR-0016 owns the
  eviction button. Clause 18 must say so, and must say this feature does not
  place a Keep Offline control on that panel. Extend AC16's denylist with
  `free up space` appearing in the same string as `keep offline` / `make
  available offline`, and snapshot-assert the two actions are not adjacent
  siblings in one chrome.
- **Clause 21** (signed-out copy: downloaded files stay; un-uploaded changes
  are kept). No AC. One string assertion against the catalog is enough.
- **Clause 15** (paused list retains partial progress, `Waiting · 22% done`).
  No AC. Crosses SCR-0007 OQ3: do **not** move queue rows to `paused` on
  `disconnect`. The system pause *is* the pause; rows stay `waiting` /
  `active` with their confirmed offset. That is what the mock draws and what
  clause 9's “no local paused flag” already requires. Record that as the
  answer to SCR-0007 OQ3 when 0007 is next edited.

### Not defects

- **Clause 2 / AC1.** Quitting the host must not stop sync; the device check
  is the right shape. `App.swift`'s `Quit Scrim` button is allowed; AC16
  correctly does not ban the word `quit` on its own.
- **Clause 7 / 8.** Transfer rows from the store; pending set is stuck-work
  only. This is the one research fact the menu bar is built on, and it
  matches the header.
- **Clause 9's reason string and AC7.** The header does not itself say
  Finder displays `localizedReason`; `claude-local.md` §4.2 does. AC7 is a
  recorded device check, which is the right humility.
- **Clause 10 / AC6.** Partial pause is `error`, not `paused`. Keep this.
  Finding 4 extends the same refusal to signed-out / leftover disconnect.
- **Clause 17's counted completion, `Queued` / `—`.** Right about download
  not recursing. Needs an AC (above), not a rewrite.
- **Clause 18 / 19 / AC8 / AC9.** Drive quota vs local materialized bytes as
  two figures; no Gmail/Photos split; host does not call `about.get`. Right.
  B1 is only the replacement *copy* (Job 2).
- **Clause 23 / 24 / AC10.** Tokens, lamp reserved, reduce-motion from
  `NSWorkspace` not a CSS query, `syncing` the only animated status-item
  state, static fallback rather than `NSStatusItem`. Right.
- **A1.** `complete` is a sixth status-item variant in the built mock.
  `INDEX.md` row 1 naming `offline` as the sixth is stale. Offline is
  normal operation (`DESIGN.md`, SCR-0018). Do not add a seventh glyph.
- **A2 / B2's fallback.** `MenuBarExtra` `.window` stays the host. Cost
  changes the animation, not the architecture.
- **A4.** Expanded transfers are a `Window` scene. The mock draws a titlebar.
- **A5.** Per-row cancel is a store mutation plus `Progress.cancel()` for
  in-flight items. No framework “cancel queued” call exists.
- **A7.** XPC timeout is not a seventh status-item state.
- **SCR-0009 clause 5.** Finder may not draw transfer state for a
  third-party provider; the menu bar must. Consistent with this spec.
- **SCR-0018 clause 8.** A disconnected domain classifies as `none`. Pause
  is not an error. Consistent with clause 9.
- **Deployment-target note.** Nothing here needs a macOS 15 symbol.
  `NSFileProviderSearching` at `macos(26.0)` is correctly left alone.

---

## Job 2 — Open questions, decided

None of these wait on a human, a later spec, or an experiment this review
cannot call. Each decision is the one I would implement tomorrow.

### B1 — storage breakdown the API cannot supply

**Decision.** Render `Drive <usageInDrive> · Other Google services
<usage − usageInDrive>`. Do not implement Gmail or Photos. Dropping the
line is worse.

**Reasoning.** Clause 18 already forbids inventing the split and already
names this subtraction. The mock exists so Drive quota is not read as
“disk on this Mac” *and* so “Drive is full” is not read as “Gmail is
fine, so this must be local.” A two-part, API-true split keeps that
lesson. `usageInDriveTrash` stays inside whichever side Drive assigned it
to; do not draw a third “Trash” line.

**Cost if wrong.** “Other Google services” may include Drive trash. That
is a slightly broad label, not a fabricated Gmail figure. Inventing
Gmail/Photos is a false public claim (`docs/MARKETING-FEATURES.md` grade).
Dropping the line leaves the single Drive bar next to the local bar, which
is the conflation the mock was drawn to stop.

**Spec edit.**

Replace the last two sentences of **clause 18** (from “The Drive line
renders…” through “see B1”) with:

> The Drive line renders `usage` of `limit`, then one breakdown:
> `Drive <usageInDrive>` and `Other Google services <usage − usageInDrive>`.
> Gmail and Photos figures are not obtainable from `about.get` and are not
> drawn. The `Free up space…` button on `menubar-storage.html` is
> SCR-0016's; this feature renders the two figures and does not place a
> Keep Offline control on this panel.

Replace **B1** with a Decisions entry:

> **B1** Decided 2026-08-15 (out-of-family review): `Drive · Other Google
> services` by subtraction. `menubar-storage.html` needs that mock edit
> before the panel is built; the Gmail/Photos row is deleted, not
> implemented.

AC9 already guards the service-name set. Keep it; it now matches the
decision.

### B2 — animated `syncing` glyph

**Decision.** Not a spec blocker. Keep the animated glyph as the intended
`MenuBarExtra` label. The static fallback in clause 24 stays. Measure
during implementation, not before planning.

**Reasoning.** The spec already has a defined fallback and already says
this “blocks the animation only.” Holding the whole control plane on an
unmeasured idle-cost spike is how a P1 observer app misses the P0
extension work it is supposed to watch. A static `syncing` glyph is a
small visual loss. A blocked menu bar is not.

**Cost if wrong.** If animation is cheap we ship static until someone
re-measures — recoverable in a day. If we block planning on Instruments,
every other clause in this spec waits on a spike that cannot change the
architecture (A2).

**Spec edit.** Move B2 out of Open questions into Decisions, same text as
clause 24 / A2. Status no longer names B2 as blocking.

### Transfer list: window or popover variant?

**Decision.** A4. Separate `Window` scene. No window-style popover
variant.

**Reasoning.** The mock is a titlebar window. A menu-bar popover that can
grow to hundreds of rows is the failure mode A4 exists to avoid. A compact
“show last N” list already lives in the syncing popover (clause 14).

**Cost if wrong.** Users ask for the full list inside the popover. Adding
a compact slice is cheap. Stuffing hundreds of rows into the popover and
pulling them back out is not.

**Spec edit.** Delete the open-question bullet. A4 stands.

### Not-running-extension XPC timeout

**Decision.** **5 seconds**, still tunable. AC12 stays written against the
configured value.

**Reasoning.** The remaining XPC (if any) and, more importantly, the first
store / manager call after `fileproviderd` has to launch the extension, is
a cold process start: extension init, App Group container, WAL open. 2s
will false-positive “not running” after reboot and after the system has
dropped the extension, which is the case A7 then freezes on the last
status-item state. 5s is still a bound a popover can absorb once.

This number does not apply to pause/resume (Finding 1: those are not XPC).

**Cost if wrong.** 5s too long: one slow popover open on a cold wake. 2s
too short: a retry loop that trains the user the app is broken every
morning.

**Spec edit.** Replace the open-question default “2s” with “5s”. A7
unchanged.

### Does `complete` deserve its own glyph?

**Decision.** Yes. Keep six status-item glyphs. Do not collapse.

**Reasoning.** The built mock names six. A1 already spent a paragraph
defending `complete` against a stale `INDEX.md`. Open weave vs solid fill
is pairwise distinct (AC10 can hash it). The danger is not the sixth
glyph; it is **copy that treats the weave as a materialization meter**.
`menubar-icon-states.html` contradicts itself on that axis (header: “open
mesh means cloud-only and idle … solid means everything is local”; idle
card: “Everything local · open weave”), and the idle *popover* draws the
solid mark (`menubar-popover-idle.html`). So: the status item's weave is
an activity mark that closes while work runs. Accessibility labels and
popover verdicts say “Up to date” / “Just finished,” never “everything is
on this Mac” / “files are cloud-only.” Finding 4 already stops the hold
from hiding a new transfer.

**Cost if wrong.** `design-review` later judges the two glyphs
indistinguishable in monochrome and we collapse to five — a small change,
and the open question already priced it that way. Collapsing now throws
away a mock-specified state to fix a copy problem.

**Spec edit.** Delete the open-question bullet. Add to clause 3:

> Accessibility labels are activity, not materialization: idle is “Scrim,
> up to date”; complete is “Scrim, just finished”; neither says that
> files are local or cloud-only.

### Status line

After the Job 2 edits land, B1 and B2 are not input. The remaining work
is Findings 1–5. Replace the status line with:

> **Status:** Triaged · ready to plan once Findings 1–5 are applied ·
> **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P1

---

## What this pass does not ask you to reopen

The extension-is-the-engine rule, the pending-set-is-stuck-work rule, the
`globalProgress` retain rule, two-bar storage, counted pin completion, and
“do not style Free Up Space and Keep Offline as a pair” are all specified
in the right direction. Finding 3 is the one of those that is *specified
wrongly* (idle = 0), not merely risky. Finding 1 is the in-family
blind spot: both sentences of `claude-local.md` §4.2 were kept.

SCR-0007 OQ3 (paused queue rows) is answered above under clause 15; apply
it on 0007's next edit. SCR-0001's example `pauseDomain` command is stale
against Finding 1; apply it on 0001's next edit. SCR-0016 R2's “XPC
control plane (SCR-0008)” should mean the host-side command channel
Finding 1 defines (durable `commands` row, optional XPC wake), not pause
over `getService`.
