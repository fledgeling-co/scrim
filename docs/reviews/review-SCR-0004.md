# Out-of-family spec review — SCR-0004

**Reviewer:** grok-4.6 at high effort, via the Grok CLI — a DIFFERENT MODEL FAMILY.
**Why it matters:** the spec's own Risk records that the only adversarial pass was
in-family, so shared blind spots were unexcluded. Codex (`gpt-5.6-sol`) is
rate-limited until 2026-08-20. This lane is not Codex but it is outside Claude's
family, which is the property that pass was buying. Recorded as a substitution,
not as the original gate.
**Date:** 2026-08-15
**Scope:** `docs/specs/spec-SCR-0004.md` in full, plus `spec-SCR-0001.md`,
`spec-SCR-0002.md`, `spec-SCR-0005.md`, `spec-SCR-0007.md`, `spec-SCR-0014.md`,
`spec-SCR-0016.md`, `spec-SCR-0008.md` (pause / signed-out), `DESIGN.md`, the
accounts mocks, and the shipping headers
`MacOSX26.5.sdk/.../FileProvider.framework/Headers/{NSFileProviderManager,NSFileProviderDomain,NSFileProviderDefines}.h`.

---

## Job 1 — Refute

### Header claims that are correct

These were re-read from the headers, not from the spec's paraphrase.

- **`addDomain`.** The two sentences the spec quotes (`NSFileProviderManager.h`
  222–227) are verbatim. The replicated initializer independently states the
  update path the spec treats as mere inference: “A domain with a specific
  identifier can be added multiple times; subsequent adds will update the
  properties of the existing domain” (`NSFileProviderDomain.h` 128–129). The
  remaining tension (live identifier vs leftover replica directory →
  `NSFileWriteFileExistsError`) is real; AC5 is the right experiment; clauses 8,
  9 and 21 should not be merged unless AC5 fails.
- **Removal modes.** The three `NSFileProviderDomainRemovalMode` cases, the
  `macos(12.0)` availability (`FILEPROVIDER_API_AVAILABILITY_V4_0` /
  `_V4_0_IOS` in `NSFileProviderDefines.h` 25–27), and
  `preservedLocation` as `_Nullable_result` all match. `.preserveDirtyUserData`
  is `V4_0` (macOS-only), which is why it is the right macOS preservation
  mode and why `.removeAll` is the mode whose comment is “Don't keep any files
  that are current in the domain”.
- **Identifier charset `[/:]`.** Documented on both initializers; not validated
  by the framework.
- **`NSFileProviderDomainDidChange`.** The “starts to be posted only after
  `getDomainsWithCompletionHandler:`” precondition is in
  `NSFileProviderDomain.h` 293–294, exactly as quoted. Clause 11 is right.
- **`userEnabled`.** `readonly` (`NSFileProviderDomain.h` 183–186). We cannot
  write it.
- **`isDisconnected`.** A disconnected domain stays present and browsable;
  updates stop (`NSFileProviderDomain.h` 173–176). Non-temporary
  `disconnect` is “used in preparation of a log-out”
  (`NSFileProviderManager.h` 537).
- **`supportsSyncingTrash`.** Defaults to `YES`, `macos(13.0)` (A5). Correct,
  and SCR-0005 must handle the trash reparent.
- **`removeAllDomains`.** Apple's own page is “Removes all domains from the
  File Provider **extension**” — this provider, not Dropbox or iCloud. Clause
  15's ban is still right (it would wipe every Scrim domain, including a
  developer's own), but the parenthetical “other providers' domains” overstates
  the blast radius. Not load-bearing.

`NSFileProviderManager.add(_:)` is the Swift importer name for
`+addDomain:completionHandler:`. Fine.

### Findings

**1. Clause 21's one repair action is the opposite of clause 8's orphan, and it
contradicts SCR-0014 R23.**

Clause 8: “a domain with no corresponding account is surfaced as an orphan
(clause 21), never silently removed.”

Clause 21: “An orphaned or unregisterable domain is presented as one repair row
in Settings → Accounts with a single action that removes the stale domain
(`.preserveDownloadedUserData`) and re-adds it.”

An orphan is a domain *without* an account. Re-adding it recreates a sidebar
entry with no backing account — still an orphan, plus a new replica directory.
The FileExists / unregisterable case (account exists, leftover directory) is
the one that wants remove-then-add. Those are opposite states sharing one
button.

SCR-0014 R23 already split them: “Any domain whose identifier has no live
account row in the shared store is presented as a stale location with a
**Remove** action using `.preserveDownloadedUserData`.” Remove only. No re-add.

AC4b covers only the unregisterable path (“exactly one `removeDomain` followed
by one `add`”). Nothing asserts orphan repair, so the wrong action can ship.

**Correction.** Split clause 21. Orphan (domain, no account row): one action
that `removeDomain(_:mode:.preserveDownloadedUserData)` and does not add.
Unregisterable (account row, `add` failed or leftover directory): the current
remove-then-add. Do not share a button.

**2. Clause 16 says repair resumes from a recorded step; clause 21 always
restarts. AC8 does not close it.**

Clause 16: “the step reached is recorded so the repair path (clause 21)
**resumes rather than restarts**.”

Clause 21: a single action that always removes and re-adds.

AC8: “injecting a failure at each of clause 16's four steps … leaves the
account row present, marked as needing repair, and recording the step reached.”
It never asserts that invoking repair continues from that step.

If disconnect + `removeDomain` succeeded and Keychain delete failed, resume
is “delete the token, then delete the rows.” Restart is “remove a domain that
is already gone, then `add` a domain whose token is still present” — the
auth-failing extension clause 16's ordering exists to avoid, and the worst
state the Risks section names.

**Correction.** Clause 21 (and the AC8 repair half) must branch on the recorded
step: run only the remaining suffix of clause 16. Remove-and-re-add is the
repair for “`add` failed / leftover directory,” not for a half-finished
removal. Add an assertion that a failure after `removeDomain` does not issue
another `add` until the token and rows are gone.

**3. Clause 23 cannot show the repair row clause 9 requires.**

Clause 9: on `NSFileWriteFileExistsError` the app “retains the account row, and
presents the repair path in clause 21.”

Clause 23: “Settings → Accounts and the menu-bar Accounts popover render one
row per **registered domain**, read from `getDomainsWithCompletionHandler`.”

FileExists is the case where the domain is *not* registered (directory only).
`getDomains` will not return it. The account row clause 9 retains is invisible
on both surfaces that are supposed to offer repair.

The same hole swallows any signed-out account if sign-out ever deregisters
(see Job 2b).

**Correction.** Those surfaces render the union of (a) account rows in the
shared store and (b) this provider's domains from `getDomains`. A registered
domain with an account is the normal row. An account with no domain is the
unregisterable / signed-out / in-repair row. A domain with no account is the
orphan row (Finding 1).

**4. Clause 2 persists a domain UUID in a store that has no place to put it.**

Clause 2: “The domain identifier is a stable per-account UUID minted at first
sign-in and persisted in the shared store (SCR-0001).”

SCR-0001's required tables are `items`, `sync_anchors`, `transfers`, `pins`,
`conflicts`, `errors`, `commands`. No accounts table, no domain-identity
column.

SCR-0002 R16's `AccountRecordStore` fields are “id, email, display name,
connection state, last error class.” No domain identifier.

Implementation has nowhere specified to write the value AC1 asserts (“its
`identifier` equals the UUID persisted in the shared store”).

**Correction.** Mint the UUID at first sign-in and store it on the account
record (SCR-0002's `AccountRecordStore`), as a required field
`domainIdentifier`. Point clause 2 at that field, not at a SCR-0001 table that
does not exist. SCR-0001 stays the file; the account row is the record.

**5. Clause 16 / AC8 never purge domain-scoped sync rows, and the host is
forbidden to.**

Clause 16: “delete the account's refresh token from the Keychain → delete its
rows from the shared store.”

AC8: “no Keychain item and no shared-store row remains **for that account**.”

SCR-0001 R4: “Only extension-role handles write the sync-state tables (items,
anchors, transfers, pins, conflicts, errors); the host-role handle writes only
the command table.”

After `removeDomain` there is no extension instance left to delete those rows.
The host may not. AC8 is satisfied by deleting the account row alone. Clause 2
mints a *new* UUID on the next sign-in of the same Google account, so the old
`items` / `transfers` / `pins` / `sync_anchors` rows are unreachable and
permanent. A 100k-item account that is removed and re-added leaks a 100k-row
corpse; AC8 stays green.

**Correction.** Clause 16's last step is a host-legal `purgeDomain(id)` on the
store (SCR-0001 must expose this as a host-role exception to R4 — it cannot be
an extension write, because the extension is gone). AC8 asserts that after
removal, a scan of every domain-scoped table returns zero rows for that
identifier, not merely that the account record is gone.

**6. SCR-0002 R24 assigns `signalErrorResolved` / `signalEnumerator` to this
spec; this spec never accepts them. SCR-0006 / SCR-0018 claim them instead.**

SCR-0002 R24: “consuming the cleared state (`signalErrorResolved` /
`signalEnumerator`) is SCR-0004's.”

SCR-0004: no mention of either call.

SCR-0006 clause 18: “Owning and emitting that signal is SCR-0018's.”

After a successful auth repair the domain owner is supposed to unthrottle
Finder. As written, 0002 thinks 0004 does it, 0004 does not, 0006 thinks 0018
does it. The implementer of this spec will ship a domain that stays
`notAuthenticated` after Sign in until something else happens to signal.

**Correction.** Do not take the assignment. Add one sentence to Out of scope:
consuming R24's cleared state (`signalErrorResolved` / `signalEnumerator`) is
SCR-0018 (recovery) / SCR-0006 (the `notAuthenticated` reporting half). This
spec owns `disconnect` / `reconnect` and domain add/remove only. (Reconnect
after *sign-in of a signed-out account* is Job 2b, and is a different call.)

### Requirements with no covering AC (not otherwise above)

- Clause 11 (`NSFileProviderDomainDidChange` only after `getDomains`) — the
  silent-failure mode the header names. No AC orders the observer after the
  first `getDomains`.
- Clause 12 / 18 (dialog options, default, honest copy, size line omitted) —
  no AC, only later UI work. Acceptable if the plan's device checklist takes
  them; they are not gated here.
- SCR-0002 A14's parked half (extension process reads the Keychain with the
  host never launched) is recorded “against SCR-0004” and does not appear
  here. That is 0002's to keep as a device check once the extension target
  exists; do not pretend AC1–AC13 cover it.

### Not defects

- A1 (one domain per account; Shared Drives as containers) is a product
  decision, consistent with SCR-0005 clause 2. Correct to keep.
- Clause 5 (`displayName` is the email; “Scrim — …” prefix unverified) is
  correctly humble. AC1 asserting only `displayName` is right.
- Clause 14's *mode* (not `.removeAll` on a user path) is right. The overclaim
  is the “whichever option” guarantee — see Job 2a.
- AC10's positive-control split is the right shape for a vacuous-pass trap.
- AC11's positive control (must also find the two preserve-mode call sites) is
  the right shape.
- AC4a-best-effort / AC4b-always is the right split for an unreproducible
  disk fixture.
- The remove-before-clear-auth ordering (clause 16 vs `openai-gpt56.md` §1.3)
  is a documented judgement call, not a transcription error.

---

## Job 2 — Open questions, decided

None of these are blocked on a human, a later spec, or an experiment we cannot
run. Each decision below is the one I would implement tomorrow.

### (a) `.removeAll` vs clause 14's mode

**Decision.** Clause 14's mode is correct. `.removeAll` stays banned on every
user-initiated path. Do not wait for AC7 to “let the option use the mode its
name implies.”

**Reasoning.** The header contrast is the contract, not a rumour.
`NSFileProviderDomainRemovalModeRemoveAll` is commented “Don't keep any files
that are current in the domain.” `PreserveDirtyUserData` exists *because*
`.removeAll` does not promise dirty data. The third mode exists to keep
downloaded bytes. Using `.removeAll` because we hope the framework secretly
preserves dirty files is betting user edits against a comment that says the
opposite. SCR-0014 R18 is also right that the two preserve modes are not a
total order: mode 2 keeps downloaded bytes and says nothing about a dirty
*dataless* rename or delete. So clause 14's “items with unsynced local changes
must survive **both** choices” is already slightly stronger than clause 13's
mode can swear to. That is a reason to narrow the copy, not a reason to reach
for `.removeAll`.

**Cost if wrong.** If `.removeAll` in fact preserves dirty data, we leave a
small preserved folder of unsynced files the user asked to delete — the
failure the revised copy already discloses, and the one we can still clean up.
If we switch to `.removeAll` and the header is right, we destroy unsynced
edits. Asymmetric. Stay on clause 14.

**Spec edit.**

Replace the last two sentences of **clause 14** (from “Whether the label can
honestly become…” through the end) with:

> The label stays “Remove downloaded files too”. It does not become “remove
> everything”, and `.removeAll` is not used on this path. `.removeAll`'s
> header comment is “Don't keep any files that are current in the domain”;
> that is the opposite of the dirty-data guarantee. The keep-downloads path
> (clause 13, `.preserveDownloadedUserData`) keeps downloaded bytes, dirty or
> not, and does not contractually keep a dirty change that was never
> downloaded. Dialog copy therefore says: downloaded copies are kept or freed
> according to the choice; files with changes that have not reached Drive and
> that are on this Mac are kept. It does not say “whichever option, every
> unsynced change survives.”

Replace **A4** with:

> **A4** `.preserveDirtyUserData` is the user-facing mode that keeps dirty
> content on macOS. The header comment (“keeps the at least all the dirty
> corresponding user data around”) is the contract; `.removeAll` is the mode
> that refuses that contract. Decided 2026-08-15 (out-of-family review):
> clause 14 stands without an empirical `.removeAll` trial. AC7 still runs
> once SCR-0007 lands, as confirmation, not as permission to change the mode.
> Until it runs, user-facing copy must not promise the space is fully
> reclaimed, and must not promise that a dirty-but-never-downloaded change
> survives the keep-downloads path.

Delete the first Open-question bullet (the `.removeAll` question).

### (b) Signed-out-but-not-removed: registered-and-disconnected

**Decision.** Keep the domain **registered and disconnected**. Do not
deregister. Keep the account row. Sign-out is not clause 16.

**Reasoning.** Three facts converge, and the spec's own framing of the
question is the wrong picture.

1. `settings-accounts.html` draws a signed-out row with “Sign in”.
   `menubar-accounts.html` draws “Signed out · local files kept.” Both
   require an account row and a still-present location.
2. The header already names this state. `isDisconnected`: “the domain is
   present, but disconnected from its extension. In this state, the user
   continues to be able to browse the domain's contents.”
   `DisconnectionOptions`: “a non-temporary disconnection would be used in
   preparation of a log-out.” That is the API for sign-out. Removal is the
   API for “Remove luke@work.com?”.
3. The spec says “a deregistered signed-out account looks identical to an
   orphan.” That is only true if the account row is also gone. If the row
   remains (the mock), clause 8's first arm — “an account with no domain is
   added” — **re-registers the domain on every launch.** Deregister-and-keep-
   the-row is not an orphan; it is an infinite add loop. Deregister-and-
   clear-the-row matches SCR-0002 R25 (“clears the account record”) and then
   there is no signed-out row at all, which is how you implement *remove*,
   not sign-out.

SCR-0002 R25 as written (revoke → delete Keychain → **clear the account
record**) cannot coexist with this decision. This spec owns the domain; it
overrides the row-lifetime half of R25. Credential teardown (revoke + delete
Keychain) still runs. The account row stays, `connection state = signed-out`.
SCR-0002 should be amended in its own change; until it is, implementers of
this spec do not delete the row on Sign out.

**Cost if wrong.** If we keep a disconnected domain and the user wanted it
gone from the sidebar, they still have a Locations entry they can Remove.
Recoverable. If we deregister, we either auto-re-add on launch (clause 8) or
we lose the signed-out row and the “local files kept” browse the header
gives us for free. Not recoverable without a migration.

**Spec edit.**

Replace **clause 8** with:

> 8. Reconciliation is four-way: an account whose connection state is not
>    signed-out and that has no domain is added; a domain whose `displayName`
>    differs from the account's is re-added with the same identifier to
>    update it; a domain whose account is signed-out is left registered and
>    is not an orphan; a domain with no corresponding account row is
>    surfaced as an orphan (clause 21), never silently removed. Sign-out
>    does not take the clause 16 path.

Insert a new clause after 16 (renumber 17+ in the next spec edit, or number
it **16a** if you want a surgical patch):

> 16a. Sign-out of an account that is not being removed leaves the domain
>      registered. The host calls `disconnect(reason:options:[])`
>      (non-temporary — “preparation of a log-out”) on that account's
>      manager, then runs SCR-0002's credential teardown (revoke, delete
>      the Keychain item) **without deleting the account row**. The row
>      remains with connection state `signed-out`. The domain stays
>      browsable. Sign-in of that account restores credentials in place
>      (SCR-0002 R24) and calls `reconnect`. This spec does not follow
>      SCR-0002 R25's “clears the account record” for sign-out: deleting
>      the row would make the still-registered domain an orphan under
>      clause 8, or, if the domain were also removed, would erase the
>      Settings row the mocks require. Removal is clause 12–16, not this
>      clause.

Add to **Acceptance criteria**:

> - **AC14** Sign-out of account A (not Remove) leaves A's domain
>   registered with `isDisconnected == true`, leaves A's account row in
>   the store with connection state signed-out, deletes A's Keychain
>   item, and does not call `removeDomain`. Account B is unchanged.
>   Sign-in of A calls `reconnect` and a subsequent fetch shows
>   `isDisconnected == false`. A launch reconciliation after sign-out
>   (before sign-in) does not call `add` for A. (R8, R16a)

Delete the second Open-question bullet (signed-out domain lifetime).

### (c) `userEnabled == NO`

**Decision.** Leave the domain registered. Do not add, re-add, remove,
disconnect, or reconnect in response. Do not mark repair. Show copy that
names the fix in System Settings.

**Reasoning.** `userEnabled` is the user's System Settings switch. It is
`readonly` for us (`NSFileProviderDomain.h` 183–186). `addDomain` updates
display name and hidden state, not `userEnabled`. `reconnect` is the inverse
of `disconnect`, a different bit. Treating a disabled domain as an orphan or
as unregisterable would run clause 21's remove-and-re-add and throw away the
replica the user still has, for a switch we cannot flip. Clause 8's current
three-way happens to leave a disabled-but-matching domain alone (account
exists, displayName matches); that must become an explicit non-action, not an
accident, and the row must say why Finder is not showing it.

**Cost if wrong.** If we “repair” a disabled domain we delete or relocate
the user's files because they flipped a system switch. If we only fail to
explain it, they see a row that looks broken and we get a support ticket
`DESIGN.md` already predicted. Copy is cheap; remove-and-re-add is not.

**Spec edit.**

Insert after clause 23:

> 24. When a freshly fetched domain has `userEnabled == NO`, the host does
>     not `add`, re-add, `removeDomain`, `disconnect`, or `reconnect`, and
>     does not mark the account as needing repair. The Settings and
>     menu-bar rows for that account state that the location is turned off
>     in System Settings and that turning it on there is what brings it
>     back in Finder. Copy names the fix and does not blame the user
>     (`DESIGN.md`). A `userEnabled == NO` domain is not an orphan and is
>     not clause 21. Reconciliation (clause 8) treats it as a matched
>     account-and-domain pair and does not try to “update” it via re-add.

Add to **Acceptance criteria**:

> - **AC15** A fixture domain whose injected snapshot has
>   `userEnabled == NO` and a matching account row: launch reconciliation
>   issues zero `addDomain`, `removeDomain`, `disconnect`, and `reconnect`
>   calls for that identifier; the account row is not in the repair state;
>   the Settings row contains the System Settings copy. (R24)

Delete the third Open-question bullet (`userEnabled`).

### (d) Do AC6 and AC7 gate this spec?

**Decision.** They do **not** gate this spec. The in-spec halves (correct
mode, completion without error, `preservedLocation` exists when non-`nil`,
never `.removeAll` on the user path) **do** gate. Bytes-intact moves to
SCR-0006. The dirty-item experiment moves to SCR-0007 and does not license a
mode change (Job 2a).

**Reasoning.** This is sequencing, and the sequence is already a cycle if we
get it wrong. SCR-0005/0006/0007 depend on a registered domain. Materializing
a file is SCR-0006; creating a dirty item is SCR-0007. Gating 0004 on those
assertions means 0004 cannot merge until 0006 and 0007 merge, and 0006/0007
cannot run until 0004 has a domain. The preservation *promise* is Apple's
mode contract plus our call site. The call site is assertable now (and AC6's
non-`nil` URL check, and AC7's “issues `.preserveDirtyUserData` and never
`.removeAll`”, already are). The bytes on disk are 0006's job because only
0006 can put them there.

**Cost if wrong.** We merge a removal dialog whose file-survival claim is
unasserted at that merge. Mitigations already in the spec: we do not call
`.removeAll`; copy does not promise full reclaim; AC6 still fails if
`removeDomain` errors or if a returned URL is missing. The residual risk is
a framework bug in the preserve modes. That is a 0006/0007 finding, not a
reason to stall the domain lifecycle.

**Spec edit.**

Replace the paragraph immediately above the AC list (“Two criteria (AC6,
AC7) cannot run…”) with:

> AC6's bytes-intact half and AC7's dirty-item experiment do not gate this
> spec; they are owned by SCR-0006 and SCR-0007. What gates this spec is
> the call-site half of each, written below.

Replace the **AC6** and **AC7** bullets with:

> - **AC6 — call site gates this spec; bytes-intact is SCR-0006.** Removal
>   via “Keep downloaded files on this Mac” issues exactly one
>   `removeDomain(_:mode:.preserveDownloadedUserData)`, the completion
>   returns without error, and the returned `preservedLocation` — when
>   non-`nil` — exists on disk and is readable. “Every file that was
>   materialized before removal is readable at that URL with its bytes
>   intact” is added to SCR-0006's suite and does not block merge here.
>   (R13, R17)
> - **AC7 — call site gates this spec; dirty-item experiment is SCR-0007
>   and is not a mode-change licence.** “Remove downloaded files too”
>   issues exactly one `removeDomain(_:mode:.preserveDirtyUserData)` and
>   never `.removeAll`. The empirical check that a dirty item survives
>   that call runs once SCR-0007 can create one. A failure of that check
>   is a framework fact: the copy changes (Job 2a), the mode does not.
>   (R14)

Delete the fourth Open-question bullet (AC6/AC7 gating).

Replace the Status line with:

> **Status:** Triaged · ready to plan · **Surface:** macos · **Pipeline:**
> native / device-gated · **Priority:** P0

---

## What this pass does not ask you to reopen

The re-registration inference, testing-mode-fixed-at-`add`,
`preservedLocation == nil` as a normal outcome, and the half-finished
removal as the worst state are all correctly named in Risks. Finding 2 is
the one of those that is *specified wrongly* (resume vs restart), not
merely risky.

After the Job 2 edits land, the “needs input” banner is stale. The remaining
work is the clause 21 split, the store field for the domain UUID, the host
`purgeDomain`, the Settings union-read, and the SCR-0002 R25 row-lifetime
amendment — all implementation-blocking, none of them open questions.
