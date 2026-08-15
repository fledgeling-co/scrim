# spec-SCR-0004 — Finder location per Google account

**Status:** In review — implemented on `feat/SCR-0004-domain-lifecycle` · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P0
**Brief:** `docs/features-to-triage/consumed/SCR-fileprovider-domain-lifecycle.md`
**Depends on:** SCR-0001 (shared durable store), SCR-0002 (Google sign-in + shared token storage)
**Adversarial review:** 2026-08-15 in-family, then 2026-08-15 **out-of-family** (grok-4.6, a different
model family — see `docs/reviews/review-SCR-0004.md`). The out-of-family pass found six defects the
in-family pass missed, three of them contradictions with *other* specs, and settled all four open
questions. Its corrections are applied below.

## Summary

Register one `NSFileProviderDomain` per signed-in Google account so each account appears as its
own entry under **Locations** in the Finder sidebar. This spec covers the domain lifecycle only:
create on sign-in, reconcile on every launch, remove with an explicit file-preservation choice,
and keep the release build free of the testing-mode entitlement. It does not cover enumeration,
transfer, or any item-level behaviour.

The domain **is** the sidebar entry, so multi-account is domain add/remove and never app state.
No "current account" concept may exist anywhere in the product.

## Context & evidence

- **The domain is the sidebar entry.** WWDC21, quoted verbatim in `docs/deep-research/claude-local.md`
  §1.2: "This will make an entry show up in the sidebar in Finder. We call these entries domains,
  and they usually correspond to a login session on your cloud server." Apple: "You can use domains
  to represent different accounts or locations."
- **One extension instance per domain.** `claude-local.md` §1.2 and `gemini.md` §1 ("Domain Lifecycle
  and Management Mechanics") both state the system spawns a separate extension instance per
  registered domain, isolating per-account execution.
- **Sign-in lifecycle ordering** — OAuth → domain create → extension init from App Group → root
  enumeration → token validation — is `openai-gpt56.md` §1.3 step list, adopted verbatim.
  **The removal ordering deliberately diverges from that list and is not adopted.** §1.3 step 9 is
  "pauses transfer scheduling, marks the domain as disconnecting, *clears auth*, then removes the
  domain". Clause 16 removes the domain *before* clearing auth, because between the two steps the
  extension is still live and a token-less extension answers the system's teardown traffic with
  authentication failures it cannot recover from. The divergence is a judgement call against a
  source marked High Confidence, is untested, and is called out here so a later reviewer does not
  read clause 16 as a transcription error.
- **Re-registration semantics.** Two facts are quoted verbatim from the shipping SDK
  (`MacOSX.sdk/System/Library/Frameworks/FileProvider.framework/Headers/NSFileProviderManager.h`,
  read 2026-08-15); the reconciliation between them is **inference, not verification**:
  1. "If a domain with the same identifier already exists, `addDomain` will update the display name
     and hidden state of the domain and succeed."
  2. "When the domain is backed by a `NSFileProviderReplicatedExtension`, the system will create a
     disk location where the domain will be replicated. **If that location already exists on disk
     this call will fail with the code `NSFileWriteFileExistsError`.**"

  A live registered domain necessarily has its replication directory on disk, so read literally the
  two sentences conflict. **INFERENCE (unverified):** sentence 1 governs when the domain is
  registered and sentence 2 governs when only the directory survives — a reinstall, or a removal
  interrupted after deregistration. Nothing in the header states this. It is nevertheless the
  load-bearing assumption under clauses 8, 9 and 21 and under AC4 and AC5; **AC5 is the experiment
  that settles it**, and if re-adding a live domain in fact throws, clause 8's update path collapses
  into the repair path of clause 21 and the two must be merged before implementation continues.

  Against that reading, both research reports are wrong about the trigger and in opposite
  directions: `gemini.md` §1 attributes the error to an extension binary updated over a live domain
  (sentence 1 says that succeeds), and `perplexity.md` attributes it to identifier collision —
  "If the identifier conflicts with an existing domain, the system reports an error such as
  NSFileWriteFileExistsError, enforcing uniqueness" — which sentence 1 contradicts outright. Neither
  claim is used here.
- **Removal modes** are `NSFileProviderManager.DomainRemovalMode` with exactly three cases, verified
  in `NSFileProviderManager.h`: `removeAll` (0), `preserveDirtyUserData` (1),
  `preserveDownloadedUserData` (2). `removeDomain(_:mode:completionHandler:)` is `macos(12.0)`
  (`FILEPROVIDER_API_AVAILABILITY_V4_0_IOS`) and returns a `preservedLocation: URL?` in its
  completion. `gemini.md` §1 flags `.preserveDirtyUserData` as the macOS preservation strategy that
  keeps locally-modified files rather than purging them.
- **Testing-mode entitlement.** `claude-local.md` §6.1 quotes Apple: "you must remove it before you
  submit your app to TestFlight or the Mac App Store", and "The system registers the domain's testing
  mode when you add the domain… You can't change the test mode after you add the domain."
- **Shared Drives are containers, not domains — a product decision, not a settled research finding.**
  `openai-gpt56.md` §1.4's container table places "My Drive, Shared Drives, Shared with me" under the
  account's `.rootContainer`, which is the layout adopted here. It does not settle the brief's first
  open question, and the spec should not be read as claiming it does: §1.3 of the same report says
  "Create one `NSFileProviderDomain` per Drive account **or per account-plus-root configuration**",
  and `perplexity.md` names "separate 'My Drive' and Shared Drives" as a legitimate domain split.
  One domain per account is chosen because a per-Shared-Drive domain multiplies sidebar entries with
  the number of Drives the user belongs to, and because domain identity is minted at sign-in
  (clause 2) whereas Shared Drive membership changes server-side without a local event. See A1.
- **Design authority.** `DESIGN.md` — copy is about Drive and this Mac, never our sync engine;
  headings are claims; never blame the user. Mocks: `design/mocks/html/finder-sidebar-location.html`
  (two always-mounted entries, never a switcher), `settings-accounts.html`,
  `settings-accounts-remove.html`, `menubar-accounts.html`.

## Requirements

**Extension target and identity**

1. `apps/macos/project.yml` gains a File Provider extension target whose principal class adopts
   `NSFileProviderReplicatedExtension`, bundle id `scrim.fledgeling.app.fileprovider`, deployment target
   macOS 14.0, embedded in the `Scrim` app target. 14.0 is the repo's existing
   `project.yml` deployment target and is kept rather than raised: `SYNTHESIS.md` advises "target the
   macOS 15 API set", but every symbol this spec uses is `macos(12.0)` or earlier
   (`removeDomain(_:mode:)`, `disconnect`/`reconnect`, `NSFileProviderDomainDidChange`), and the only
   macos(15.0) File Provider surface — `NSFileProviderKnownFolders` / `supportedKnownFolders`
   (`FILEPROVIDER_API_AVAILABILITY_DESKTOP`) and the external-volume initialiser — is explicitly out
   of scope. Raising the floor is a separate decision that costs supported OS versions and buys this
   spec nothing.
2. The domain identifier is a stable per-account UUID minted at first sign-in and persisted as a
   required `domainIdentifier` field on the **account record** (SCR-0002's `AccountRecordStore`,
   whose fields become id, email, display name, `domainIdentifier`, connection state, last error
   class). It is deliberately *not* a SCR-0001 sync table: SCR-0001's tables are `items`,
   `sync_anchors`, `transfers`, `pins`, `conflicts`, `errors` and `commands`, none of which carry
   account identity, so an earlier draft of this clause pointed at a column that does not exist and
   AC1 had nothing to assert against. It is never the email address, never a Drive user id, and never
   derived from anything the user can change.
3. The identifier must contain no character from the set `[/:]` — documented on both
   `NSFileProviderDomain` initialisers (`NSFileProviderDomain.h`) as a caller obligation, **not**
   validated by the framework. A UUID string satisfies it; our own factory for the domain identifier
   asserts it and refuses to construct otherwise, so an identifier from a future non-UUID source
   cannot reach `addDomain` unchecked.
4. Domains are constructed with `NSFileProviderDomain(identifier:displayName:)` — the replicated
   initialiser. **On macOS 26+ the factory also sets `supportsStringSearchRequest = true` before the
   first `add`** (SCR-0013 R22): the property defaults to `NO`, `addDomain` updates only display name
   and hidden state on a re-add, and the class is an immutable snapshot — so this is the only moment
   it can be set, and without it SCR-0013 ships a search that finds nothing. Clause 8's
   `displayName` re-add must still set the flag on the object it passes, and must not be read as
   evidence that `add` applied it. The non-replicated `pathRelativeToDocumentStorage` initialiser is not used.
5. `displayName` is the account email address (e.g. `luke@rhodes.gg`). `finder-sidebar-location.html`
   draws the sidebar row as "Scrim — luke@rhodes.gg"; that mock is our design intent, and **no
   evidence in the corpus or the SDK establishes how macOS composes the visible string from
   `displayName`**. Treat the app-name prefix as unverified system behaviour, assert only
   `displayName` in tests (AC1), and confirm the rendered string by eye on first run rather than
   writing product copy that depends on it.

**Registration and launch reconciliation**

6. Adding an account calls `NSFileProviderManager.add(_:)` exactly once, after OAuth has completed
   and the refresh token is readable from the shared Keychain group (SCR-0002 ordering, per
   `openai-gpt56.md` §1.3).
7. On every host-app launch the app calls `NSFileProviderManager.getDomainsWithCompletionHandler(_:)`
   and reconciles against the account list in the shared store before any `add`. It never calls
   `add` unconditionally.
8. Reconciliation is four-way: an account whose connection state is not signed-out and that has no
   domain is added; a domain whose `displayName` differs from the account's is re-added with the same
   identifier to update it; a domain whose account is signed-out is left registered and **is not an
   orphan**; a domain with no corresponding account row is surfaced as an orphan (clause 21), never
   silently removed. Sign-out does not take the clause 16 path — see clause 16a. A domain with
   `userEnabled == NO` counts as a matched pair and is left alone (clause 24).
9. `add` failing with `NSFileWriteFileExistsError` is handled as a recoverable state, not a crash or
   a user-facing error: the app logs it, retains the account row, and presents the repair path in
   clause 21. No launch path may `try!` or force-unwrap around domain registration.
10. Adding a second account produces a second domain; both remain registered and mounted
    simultaneously. No code path deregisters one domain as a side effect of adding another.
11. The app observes `NSFileProviderDomainDidChange` and re-reads domains on it, rather than caching
    a domain list in memory. Neither process's in-memory list is authoritative. The notification has
    a precondition the header states plainly — "this notification starts to be posted only after
    `+[NSFileProviderManager getDomainsWithCompletionHandler:]` is called" — so the launch
    reconciliation of clause 7 must run before, or as part of, registering the observer; an observer
    registered without a prior `getDomains` call receives nothing and fails silently.

**Removal**

12. Removing an account presents the dialog in `settings-accounts-remove.html` with two options,
    "Keep downloaded files on this Mac" (default) and "Remove downloaded files too", and shows the
    on-disk byte total for the domain. **The byte total is not computable inside this spec.** The
    mock's "2.7 GB" requires summing the materialized set, which needs the materialized-set
    enumerator and per-item sizes — SCR-0006 and SCR-0016, both in this spec's own out-of-scope list.
    Until one of those lands, this spec ships the dialog with the size line omitted entirely rather
    than showing a zero, a spinner, or a guess; a figure that is silently wrong about how much disk a
    user is about to free is worse than no figure. The size line is a follow-up on SCR-0016.
13. "Keep downloaded files on this Mac" calls `removeDomain(_:mode:.preserveDownloadedUserData)`.
14. "Remove downloaded files too" calls `removeDomain(_:mode:.preserveDirtyUserData)`.
    `.removeAll` is never called from any user-initiated path, because items with unsynced local
    changes must survive both choices. **This makes the option's label and the mock's hint copy
    ("Frees 2.7 GB. Everything remains in Google Drive.") inaccurate whenever dirty items exist**: the
    mode preserves them, so the path frees less than the stated total and returns a non-`nil`
    `preservedLocation` holding those items. Clause 17 applies to this path as much as to clause 13's.
    The copy must therefore say what actually happens — "Frees the space used by downloaded copies.
    Files with changes that haven't reached Drive are kept in a folder on this Mac." — and
    `settings-accounts-remove.html` needs that revision before implementation. The label stays
    "Remove downloaded files too". It does not become "remove everything", and `.removeAll` is not
    used on this path: its header comment is "Don't keep any files that are current in the domain",
    which is the opposite of the dirty-data guarantee. The keep-downloads path (clause 13,
    `.preserveDownloadedUserData`) keeps downloaded bytes, dirty or not, and does **not**
    contractually keep a dirty change that was never downloaded — so the dialog says downloaded
    copies are kept or freed according to the choice, and that files with changes that have not
    reached Drive and are on this Mac are kept. It must not say "whichever option, every unsynced
    change survives."
15. `removeAllDomainsWithCompletionHandler` is not called anywhere in the **product source**. The
    XCTest target may not call it either (it would destroy a developer's other providers' domains);
    fixture teardown removes only the domains the fixture itself added, by identifier, via
    `removeDomain(_:mode:.removeAll)` — the one sanctioned `.removeAll` call site in the repository,
    which is why AC11 is scoped to product source rather than repository-wide.
16. Removal sequence is: `disconnect(reason:options:[])` on the account's manager → remove the domain
    → delete the account's refresh token from the Keychain → **purge every domain-scoped row for that
    identifier** via a host-legal `purgeDomain(_:)` on the shared store, and delete the account
    record. A failure at any step leaves the account row present and marked as needing repair rather
    than half-deleted, and the step reached is recorded so the repair path (clause 21) resumes from
    that step rather than restarting. The disconnection is non-temporary:
    `DisconnectionOptions.temporary` is documented for "e.g. an update", where a non-temporary
    disconnection is "used in preparation of a log-out" (`NSFileProviderManager.h`), which is this
    case. See the evidence section for why the domain is removed before the token is cleared, against
    `openai-gpt56.md` §1.3.

    **`purgeDomain(_:)` is a host-role exception to SCR-0001 R4 and SCR-0001 must expose it as one.**
    R4 confines the sync tables (`items`, `sync_anchors`, `transfers`, `pins`, `conflicts`, `errors`)
    to extension-role handles — but after `removeDomain` there is no extension instance left to do
    the deleting, and clause 2 mints a *fresh* UUID when the same Google account signs in again, so
    without this the old rows become permanently unreachable. A removed-and-re-added 100,000-item
    account otherwise leaves a 100,000-row corpse in the store, and an acceptance criterion that only
    checks the account record stays green over it. Purge is the one host write to those tables, and
    it is scoped by domain identifier.

    **An earlier version of this clause justified the exception with "it happens only after the
    domain is deregistered, so no extension can be racing it". That is false and must not be built
    on.** `removeDomain`'s completion means the domain is unregistered; it does not mean the
    extension process has exited — Apple calls `invalidate()` "just before terminating your extension
    process", and in-flight `createItem` / `modifyItem` / delta-apply callbacks can still commit
    after the host's `removeDomain` returns. A bare `DELETE` racing a dying writer either blocks on
    `BEGIN IMMEDIATE` until that writer commits and then has its rows reinserted behind it, or
    completes and is followed by those inserts. Either way the corpse survives the purge.

    **SCR-0001 owns the safe form and this clause defers to it**: a durable, host-legal tombstone
    written *before* `removeDomain` (so the whole teardown window is covered) and consulted on every
    sync-state write, then batched domain-scoped deletes rather than one 100k-row transaction —
    which would itself be the very large write transaction SCR-0001 R15 exists to prevent. Clause 21a
    (orphan remove) calls `purgeDomain` too, or the orphan path leaves the same corpse. Sign-out
    (clause 16a) never purges.

16a. **Sign-out is not removal.** Signing out of an account that is not being removed leaves the
    domain registered. The host calls `disconnect(reason:options:[])` (non-temporary — "preparation
    of a log-out") on that account's manager, then runs SCR-0002's credential teardown (revoke,
    delete the Keychain item) **without deleting the account record**. The row remains with
    connection state `signed-out` and the domain stays browsable, which is what
    `settings-accounts.html` ("signed out · local files kept" with a Sign in action) and
    `menubar-accounts.html` both draw. Signing back in restores credentials in place and calls
    `reconnect`. This clause deliberately does not follow SCR-0002 R25's "clears the account record"
    for sign-out: deleting the row while the domain is registered makes it an orphan under clause 8,
    and deleting both erases the Settings row the mocks require. Deregistering while keeping the row
    is worse still — clause 8's first arm would then re-add the domain on **every launch**, an
    infinite add loop rather than an orphan. Removal is clauses 12–16; this is not that.
17. The `preservedLocation` URL returned by the removal completion is stored and surfaced as a
    "Reveal in Finder" affordance in the post-removal confirmation, on **both** removal paths. When
    it is `nil`, the affordance is omitted rather than pointing at a guessed path. The parameter is
    `_Nullable_result` in the header, so `nil` is a normal outcome and not an error.
18. When any item in the domain has unsynced local changes, the dialog shows the count and states
    that those items are kept whichever option is chosen (`menubar-accounts.html`,
    `settings-accounts-remove.html`). **Like clause 12's byte total, the count is not computable
    inside this spec** — it needs the pending set or a dirty-item table, which is SCR-0007. Until
    that lands the dialog states the guarantee without the number ("Anything not yet uploaded is
    kept, whichever option you choose"), which is true unconditionally and needs no data; the count
    is a follow-up on SCR-0007.

**Entitlements and build configuration**

19. The App target and the extension target both carry `com.apple.security.app-sandbox`,
    `com.apple.security.network.client`, `com.apple.security.application-groups` and
    `keychain-access-groups`.
20. `com.apple.developer.fileprovider.testing-mode` appears only in a Debug-only entitlements file.
    The Release entitlements file does not contain it. Any assignment to `domain.testingModes` is
    enclosed in `#if DEBUG`, so the Release build contains no such assignment and the property keeps
    its default of `[]` by construction rather than by convention — stated this way because "left at
    its default in any build that is not Debug" quantifies over configurations and cannot be
    asserted, whereas the compile-time guard is greppable (AC12) and enforced by the compiler.

**Repair, disconnect, and status**

21. **Two different broken states, two different actions. They must not share a button.**

    - **21a — Orphan** (a registered domain whose identifier has no live account row). One action:
      `removeDomain(_:mode:.preserveDownloadedUserData)`, and **no re-add**. Re-adding an orphan
      recreates a sidebar entry with no account behind it — still an orphan, plus a second replica
      directory. This matches SCR-0014 R23, which already specifies Remove-only for a stale location.
    - **21b — Unregisterable** (an account row whose `add` failed, typically
      `NSFileWriteFileExistsError` from a leftover replication directory). One action:
      `removeDomain(_:mode:.preserveDownloadedUserData)` followed by one `add` with the same
      identifier.
    - **21c — Interrupted removal** (clause 16 failed partway). The action runs **only the remaining
      suffix** of clause 16 from the recorded step. It is never remove-and-re-add: if `removeDomain`
      already succeeded and the Keychain delete failed, restarting would `add` a domain whose token
      is still present, producing exactly the authentication-failing extension that clause 16's
      ordering exists to prevent.

    Copy names the fix and does not blame the user (`DESIGN.md`).
22. **Mechanism only, not the control.** Per-account pause/resume is implemented as
    `disconnect(reason:options:completionHandler:)` / `reconnect(completionHandler:)` on that
    account's `NSFileProviderManager` and nowhere else — no custom XPC command, no app-level "paused"
    flag — and this spec owns that mechanism because it owns the per-domain manager. **The user-facing
    pause control is not in this spec's scope and is not in the brief**: `settings-accounts.html`
    offers Sign out / Sign in, not pause, and its only mention of pausing is the hint line "They sync
    independently — pausing one does not pause the other". The control itself lives with the menu bar
    (SCR-0008, `menubar-popover-paused.html`). What this spec guarantees is the isolation that hint
    asserts: disconnecting one account's manager has no effect on another's.
23. Settings → Accounts and the menu-bar Accounts popover render the **union** of (a) account rows in
    the shared store and (b) this provider's domains from `getDomainsWithCompletionHandler`. Reading
    only registered domains would make the repair path unreachable: `NSFileWriteFileExistsError` is
    precisely the case where the domain is *not* registered, so `getDomains` never returns it and the
    account row clause 9 retains would be invisible on both surfaces that are supposed to offer the
    repair. A domain matched to an account is the normal row; an account with no domain is the
    unregisterable, signed-out or in-repair row; a domain with no account is the orphan row (21a).
    Neither surface offers an account switcher, a "current account", or any control that unmounts one
    account to view another. Per-account *state* beyond what a `NSFileProviderDomain` carries
    (`displayName`, `identifier`, `isDisconnected`, `userEnabled`) is out of scope here — the mocks'
    item counts and byte totals come from SCR-0005 and SCR-0016, and the rows render without them
    until those land.

24. When a freshly fetched domain has `userEnabled == NO`, the host does not `add`, re-add,
    `removeDomain`, `disconnect` or `reconnect`, and does not mark the account as needing repair. The
    property is `readonly` (`NSFileProviderDomain.h`), so the only response available to us is copy:
    the Settings and menu-bar rows state that the location is turned off in System Settings and that
    turning it on there is what brings it back in Finder. A `userEnabled == NO` domain is **not** an
    orphan and is not clause 21 — treating it as one would run a remove-and-re-add and discard the
    replica the user still has, because they flipped a switch we cannot flip back. Clause 8 treats it
    as a matched pair and does not attempt to "update" it via re-add.

## Acceptance criteria

**Harness preconditions.** The suite runs against a signed Debug build carrying
`com.apple.developer.fileprovider.testing-mode`, and every domain it registers is constructed with
`testingModes = .alwaysEnabled` (`NSFileProviderDomainTestingModeAlwaysEnabled`). Without that mode a
freshly added domain on macOS waits on user approval in System Settings and may report
`userEnabled == NO`, which makes AC1–AC3, AC5 and AC9 flaky in a way that reads as a product bug.
Testing modes are fixed at `add()` (see Risks), so this is set at construction or not at all.

Each test owns its domains: identifiers are minted per test run, "exactly N domains" means N domains
*with this run's identifiers* filtered out of whatever `getDomainsWithCompletionHandler` returns, and
teardown removes only those (clause 15). Every assertion on domain state is made against a freshly
fetched `NSFileProviderDomain` — the class is an immutable snapshot, so a retained instance never
reflects a later `disconnect` or `displayName` update. `addDomain` and `removeDomain` completion
handlers are the sync points; no assertion runs on a timer.

AC6's bytes-intact half and AC7's dirty-item experiment do not gate this spec; they are owned by
SCR-0006 and SCR-0007. Gating this spec on them would be a cycle: SCR-0006 and SCR-0007 both need a
registered domain, which is what this spec builds. What gates this spec is the call-site half of
each, written below.

- **AC1** After completing sign-in for account A, `getDomainsWithCompletionHandler` returns exactly
  one domain bearing this run's identifiers; its `displayName` equals A's email and its `identifier`
  equals the UUID persisted in the shared store. Asserted from the `addDomain` completion handler.
  (R2, R5, R6)
- **AC2** After signing in account B, the filtered set is two domains; both have
  `isDisconnected == false` when re-fetched after B's `addDomain` completion; A's identifier is
  unchanged. (R10)
- **AC3** Relaunching the host app with both domains already registered completes launch with no
  thrown error, and the filtered domain count is still exactly two with unchanged identifiers.
  (R7, R8)
- **AC4** Two assertions, because the first may not be forceable:
  - **AC4a (integration, best-effort)** With the domain's replication directory present on disk but
    the domain deregistered, `add` returns `NSFileWriteFileExistsError`, the app does not crash, and
    the account row reports the repair state. Invoking the repair action leaves exactly one
    registered domain for that account.
  - **AC4b (unit, always runs)** The registration boundary is behind a seam that accepts an injected
    error. Injecting `NSFileWriteFileExistsError` drives the account row to the repair state and
    invoking repair issues exactly one `removeDomain(.preserveDownloadedUserData)` followed by one
    `add` with the same identifier. AC4b is the gate; AC4a is run when the disk fixture can be
    forced and its failure is investigated rather than treated as a product defect.
  (R9, R21)
- **AC5** *This is the experiment that settles the re-registration inference in Context & evidence,
  not merely a regression test.* Changing an account's stored email and reconciling calls `add` with
  the same identifier against a **live registered** domain; the call succeeds, the existing domain's
  `displayName` is updated, its `identifier` is unchanged, and no second domain appears. If instead
  it returns `NSFileWriteFileExistsError`, the inference is wrong, clause 8's update path does not
  exist, and clause 8 and clause 21 must be merged before implementation continues — record the
  outcome in this spec either way. (R8)
- **AC6 — the call site gates this spec; bytes-intact is SCR-0006.** Removal via "Keep downloaded
  files on this Mac" issues exactly one `removeDomain(_:mode:.preserveDownloadedUserData)`, the
  completion returns without error, and the returned `preservedLocation` — when non-`nil` — exists on
  disk and is readable. "Every file that was materialized before removal is readable at that URL with
  its bytes intact" needs `fetchContents`, so it is added to SCR-0006's suite and does not block
  merge here. (R13, R17)
- **AC7 — the call site gates this spec; the dirty-item experiment is SCR-0007 and is not a
  mode-change licence.** "Remove downloaded files too" issues exactly one
  `removeDomain(_:mode:.preserveDirtyUserData)` and never `.removeAll`. The empirical check that a
  dirty item survives that call runs once SCR-0007 can create one; if it fails, that is a framework
  fact and the *copy* changes (A4), not the mode. (R14)
- **AC8** After a removal completes, no Keychain item remains for that account, no account record
  remains, **and a scan of every domain-scoped table (`items`, `sync_anchors`, `transfers`, `pins`,
  `conflicts`, `errors`) returns zero rows for that domain identifier** — the account record alone is
  not the assertion, because deleting only it leaves the sync rows permanently unreachable once
  clause 2 mints a new UUID at the next sign-in. The other account's domain is still registered with
  `isDisconnected == false`. Separately, injecting a failure at each of clause 16's steps in turn
  leaves the account row present, marked as needing repair, and recording the step reached; invoking
  repair then runs **only the remaining suffix** from that step, and specifically a failure after
  `removeDomain` issues no further `add` before the token and rows are gone. The ordering is the
  mitigation for the worst failure state in this feature and nothing else asserts it. (R16, R21c)
- **AC9** `disconnect(reason:options:[], completionHandler:)` on account A's manager, then re-fetching
  domains, shows A's `isDisconnected == true` and B's `isDisconnected == false`; `reconnect` returns A
  to `false`. (R22)
- **AC10** Two reads, because the negative assertion alone passes vacuously — an unsigned or
  ad-hoc-signed binary has no entitlements at all, and this repo injects `DEVELOPMENT_TEAM` from the
  environment (`CLAUDE.md`) so a machine without credentials produces exactly that:
  - **AC10a (source, always runs)** The Release `.entitlements` file for each of the two targets
    contains `com.apple.security.app-sandbox` and `com.apple.security.application-groups` and does
    **not** contain `com.apple.developer.fileprovider.testing-mode`. The positive keys are the
    control: their absence means the file was not found or not parsed, and the test fails rather
    than passing on an empty read.
  - **AC10b (binary, runs where signing credentials exist)** `codesign -d --entitlements - --xml`
    on the Release-configuration app and extension binaries parses to a non-empty plist that
    contains `com.apple.security.app-sandbox` and does not contain the testing-mode key. A read that
    yields no entitlements fails.
  (R19, R20)
- **AC11** A search over **product source** (excluding the test target) finds no call to
  `removeAllDomains` and no call site passing `.removeAll`. The search asserts it matched the file
  set it intended to — a grep over a tree with no Swift in it passes vacuously — by also finding the
  expected `.preserveDownloadedUserData` and `.preserveDirtyUserData` call sites in the same pass.
  Fixture teardown's single `.removeAll` in the test target is the sanctioned exception (R15).
  (R14, R15)
- **AC12** Every assignment to `testingModes` in the repository is lexically inside a `#if DEBUG`
  block, asserted by the same source scan as AC11, with the same positive control. (R20)
- **AC13** No `try!`, `as!` or force-unwrap appears on any path between launch and the
  `addDomain`/`removeDomain` completion handlers, asserted by the source scan. (R9)
- **AC14** Sign-out of account A (not Remove) leaves A's domain registered with
  `isDisconnected == true`, leaves A's account record in the store with connection state
  `signed-out`, deletes A's Keychain item, and does not call `removeDomain`. Account B is unchanged.
  A launch reconciliation run after sign-out and before sign-in issues **no** `add` for A — this is
  the assertion that catches the infinite add loop. Signing A back in calls `reconnect` and a
  subsequent fetch shows `isDisconnected == false`. (R8, R16a)
- **AC15** For a fixture domain whose freshly fetched snapshot has `userEnabled == NO` and a matching
  account row: launch reconciliation issues zero `addDomain`, `removeDomain`, `disconnect` and
  `reconnect` calls for that identifier, the account row is not in the repair state, and the Settings
  row carries the System Settings copy. (R24)
- **AC16** The `NSFileProviderDomainDidChange` observer is registered only after the first
  `getDomainsWithCompletionHandler` call has completed, asserted by ordering the two against a
  recorded call log. An observer registered first receives nothing and fails silently, which the
  header states plainly and no other criterion catches. (R11)
- **AC17** Orphan repair (21a) issues exactly one `removeDomain(_:mode:.preserveDownloadedUserData)`
  for that identifier and **no** `add`; unregisterable repair (21b) issues exactly one
  `removeDomain` followed by exactly one `add` with the same identifier. Asserted separately, because
  a single shared repair action passes whichever one it is tested against. (R21a, R21b)

## Delivery notes (2026-08-15, implementation)

Written by the build, not by review, and kept short: what a later reader needs is the two places
the code answers a question this spec left open, and the one experiment that is still unrun.

- **AC5 is UNRUN.** The re-registration inference — sentence 1 governs a registered domain,
  sentence 2 a leftover directory — is still inference. `Reconciler`'s `.updateDisplayName` arm is
  built on it, and the test is committed and explicitly skipped
  (`Tests/AppCoreTests/Domains/DomainDeviceLaneTests.swift`) naming that. If the experiment shows
  that re-adding a live domain throws, that arm does not exist and collapses into clause 21b, and
  A2's "free later" display-label claim goes with it. Nothing else in the feature depends on it.
- **R14's ban on `.removeAll` is structural rather than grepped.** `DomainRemovalMode` declares two
  cases where the framework enum has three, so no product call site can name the banned mode. AC11's
  scan still runs, with its positive control; the type is what makes it true.
- **R4a's tombstone is a schema trigger.** SCR-0001 asks for the transaction coordinator to consult
  the tombstone on every sync-state write, but the coordinator takes an opaque closure and several
  `ExtensionStoring` members carry no domain identifier at all. A `BEFORE INSERT`/`BEFORE UPDATE`
  trigger keyed on the row's own `domain_id` covers every path, including a raw `db.execute` inside
  a `writeSyncState` block; the coordinator translates the constraint failure into
  `StoreError.domainTombstoned`, which is the runtime rejection the clause asks for.
- **The three cross-spec prerequisites are delivered**, and are recorded as delivered in
  `spec-SCR-0002.md` R16/R25 and `spec-SCR-0001.md` 4a rather than only here.
- **Device lane still open:** AC4a, AC5, AC10b, and R5's rendered sidebar string. All four are
  committed as skipped tests naming their reason.

## Out of scope

Enumeration, sync anchors and `startPageToken` (SCR-0005); item fetch, upload and eviction
(SCR-0006, SCR-0007, SCR-0016); the OAuth flow and Keychain storage themselves (SCR-0002); the
shared store schema (SCR-0001); menu-bar aggregate status beyond the per-account rows (SCR-0008);
badges and decorations (SCR-0009); `claimKnownFolders` / Desktop & Documents replication;
`NSFileProviderDomain(displayName:userInfo:volumeURL:)` external-volume domains; a user-editable
display label; Shared Drives as separate domains.

**Consuming SCR-0002 R24's cleared auth state (`signalErrorResolved` / `signalEnumerator`) is not
this spec's.** R24 assigns it here, but this spec never accepts it, SCR-0006 clause 18 says the
signal is SCR-0018's, and the result is a gap nobody owns: a domain that stays `notAuthenticated`
after a successful Sign in until something unrelated happens to signal. It belongs to SCR-0018
(recovery) and SCR-0006 (the `notAuthenticated` reporting half). This spec owns `disconnect` /
`reconnect` and domain add/remove only — including the `reconnect` that follows sign-in of a
signed-out account (clause 16a), which is a different call from R24's.

Deferred out of this spec but present in the mocks, so the mocks render without them: the removal
dialog's on-disk byte total (clause 12, follow-up on SCR-0016), the unsynced-changes count (clause 18,
follow-up on SCR-0007), and the account rows' item counts and storage figures (clause 23, SCR-0005 /
SCR-0016). `settings-accounts-remove.html` also needs a copy revision before implementation — see
clause 14.

## Assumptions

- **A1** Shared Drives are enumerated as containers beneath the account's `.rootContainer`, not as
  separate domains. One domain per Google account, always. This is a **product decision**, not a
  research finding — the corpus is not unanimous (`openai-gpt56.md` §1.3 allows per-account-plus-root
  domains; `perplexity.md` names a My Drive / Shared Drives split). §1.4's container table is the
  layout adopted; the rationale is in Context & evidence. Reversing it later is expensive: domain
  identity is minted at sign-in and a domain cannot be split without a remove-and-re-add.
- **A2** Display name is the account email, not a user-editable label. The mechanism for a label
  later is *probably* free — `addDomain` is documented to update `displayName` on re-add with the
  same identifier — but that path is unverified until AC5 runs (see Context & evidence), so "free"
  is a forecast, not a guarantee.
- **A3** The host app is the only process that registers or removes domains; the extension never
  calls `add` or `remove`. `NSFileProviderManager.h` permits both processes to use the manager, so
  this is our constraint, not the framework's, and nothing enforces it but code review.
- **A4** `.preserveDirtyUserData` is the user-facing mode that keeps dirty content on macOS. The
  header comment ("keeps the at least all the dirty corresponding user data around") is the contract;
  `.removeAll` is the mode that explicitly refuses it ("Don't keep any files that are current in the
  domain"). **Decided 2026-08-15 by out-of-family review:** clause 14 stands without an empirical
  `.removeAll` trial, because the bet is asymmetric — if `.removeAll` secretly preserved dirty data
  we would leave a small preserved folder we can still clean up, whereas if the header is right and
  we switched, we destroy unsynced edits. AC7 still runs once SCR-0007 lands, as confirmation, never
  as permission to change the mode. Until it runs, user-facing copy must not promise the space is
  fully reclaimed, and must not promise that a dirty-but-never-downloaded change survives the
  keep-downloads path.
- **A5** `supportsSyncingTrash` is left at its documented default of `YES` (`macos(13.0)`, verified in
  `NSFileProviderDomain.h`); trash behaviour is not specified here. Note the consequence: with it
  `YES`, the system reparents trashed files to `NSFileProviderTrashContainerItemIdentifier`, which
  SCR-0005 must handle even though this spec does not.
- **A6** `docs/CODING_PRACTICES.md` has no Swift section; its cross-cutting rules (no force-unwrap on
  a boundary, explicit error handling, CP §7 self-review) apply, and Swift specifics take the
  `docs/NEW_PROJECT_BEST_PRACTICES.md` default.

## Decisions (formerly open questions)

All four were settled on 2026-08-15 by out-of-family review (`docs/reviews/review-SCR-0004.md`);
none was blocked on a human, a later spec, or an experiment we cannot run. Recorded here rather than
deleted, so a later reader sees what was decided and on what grounds.

- **Does `.removeAll` destroy dirty user data?** Immaterial — clause 14's mode stands and `.removeAll`
  is banned on every user path regardless of the answer. The bet is asymmetric (A4). AC7 confirms,
  it does not license a change.
- **Signed-out but not removed: registered or deregistered?** **Registered and disconnected**, account
  record kept (clause 16a). Deregistering while keeping the row makes clause 8 re-add the domain on
  every launch; deregistering and clearing the row deletes the Settings row the mocks require. The
  framing "a deregistered signed-out account looks identical to an orphan" was the wrong picture: it
  is only true if the row is gone too, and then it is a *removal*, not a sign-out.
- **`userEnabled == NO`?** Copy only, no API response (clause 24). The property is `readonly`; running
  clause 21's repair against it would discard the user's replica because they flipped a system switch.
- **Do AC6/AC7 gate this spec?** No — their call-site halves do, and the bytes-intact and dirty-item
  assertions move to SCR-0006 and SCR-0007. Gating here would be a dependency cycle.

## Cross-spec changes this review requires

These land in the specs named, not here, and **must be applied before those items are considered
finished** — each is a contradiction, not a preference:

- **SCR-0002** — `AccountRecordStore` gains a required `domainIdentifier` field (clause 2), and R25's
  "clears the account record" no longer applies to sign-out (clause 16a); credential teardown still
  runs. R24's `signalErrorResolved` / `signalEnumerator` assignment moves to SCR-0018 / SCR-0006.
- **SCR-0001** — expose `purgeDomain(_:)` as a documented host-role exception to R4 (clause 16).
- **SCR-0014** — R23's Remove-only stale-location action is now consistent with clause 21a; no change,
  recorded so the agreement is deliberate rather than coincidental.

## Risks

- **The `NSFileWriteFileExistsError` path is unreproducible without a real disk-state fixture.**
  Getting AC4a to run requires deregistering a domain while leaving its replication artefacts in
  place. The replication directory is understood to live under `~/Library/CloudStorage`, which is
  **observed convention, not documented API** — no Apple source in the corpus states the path, and
  nothing should depend on it beyond building the fixture. AC4b exists so the clause is tested
  regardless.
- **The re-registration inference is the spec's largest single dependency.** If AC5 shows that
  re-adding a live domain throws rather than updates, clauses 8, 9 and 21 collapse into one path and
  A2's "free later" claim goes with them. It is cheap to check first and expensive to discover
  during implementation.
- **Testing mode is fixed at `add()`** (`claude-local.md` §6.1) — a Debug build that registers a
  domain with testing modes and a Release build that does not are not the same domain, so switching
  builds against the same account forces a remove-and-re-add and resets local state. Developers will
  hit this and read it as data loss.
- **Two File Provider domains overlapping user directories is a plausible race class.** `claude-local.md`
  §6.4 reports `fileproviderd` silently reverting shell operations under iCloud Drive's
  Desktop & Documents sync, but marks its own source `[SECONDARY: single-reporter]` — one public
  GitHub issue, not an Apple statement or a reproduction we have run. It is a reason to keep
  `claimKnownFolders` out of scope, not a demonstrated fact; a later feature that turns it on should
  reproduce it before designing around it.
- **A half-completed removal is the worst state in the feature**: domain gone, token present, rows
  present, files orphaned. Clause 16's ordering, its recorded step, and the repair state are the
  mitigation, AC8's injected-failure half is what proves it, and the failure is silent if either is
  skipped.
- **`preservedLocation` may be `nil`** on a path the tests do not cover, and a UI that assumes a URL
  would present a dead "Reveal in Finder". Clause 17 handles it; a regression here is invisible until
  a user removes an account with nothing materialized.
- **This spec has now been reviewed out-of-family.** The in-family pass alone left six defects
  standing, three of them contradictions with other specs that no single-spec reading could catch
  (`docs/reviews/review-SCR-0004.md`). The substitute lane was grok-4.6, not codex `gpt-5.6-sol`
  (rate-limited until 2026-08-20) — a different family, which is the property the pass was buying,
  recorded as a substitution rather than as the original gate. The out-of-family pass independently
  re-derived every SDK-header claim from the headers and confirmed them; what it changed was the
  reasoning built on top of them.
