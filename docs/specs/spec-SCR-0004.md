# spec-SCR-0004 — Finder location per Google account

**Status:** Triaged · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P0
**Brief:** `docs/features-to-triage/consumed/SCR-fileprovider-domain-lifecycle.md`
**Depends on:** SCR-0001 (shared durable store), SCR-0002 (Google sign-in + shared token storage)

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
- **Recommended lifecycle ordering** — OAuth → domain create → extension init from App Group →
  root enumeration → token validation; removal pauses scheduling, clears auth, then removes with an
  explicit preservation policy — is `openai-gpt56.md` §1.3 step list, adopted here.
- **Re-registration semantics, verified against the shipping SDK** (`MacOSX.sdk/System/Library/
  Frameworks/FileProvider.framework/Headers/NSFileProviderManager.h`, read 2026-08-15). The
  `addDomain` doc comment carries two statements that the research reports each capture only half of:
  1. "If a domain with the same identifier already exists, `addDomain` will update the display name
     and hidden state of the domain and succeed."
  2. "When the domain is backed by a `NSFileProviderReplicatedExtension`, the system will create a
     disk location where the domain will be replicated. **If that location already exists on disk
     this call will fail with the code `NSFileWriteFileExistsError`.**"

  So `gemini.md` §1 and `perplexity.md` are right that `NSFileWriteFileExistsError` is a real
  production failure, but wrong about the trigger: a plain app update over a live domain is an
  *update-and-succeed*, while a stale replication directory left by a reinstall or an interrupted
  removal is the case that throws. Both paths are specified below.
- **Removal modes** are `NSFileProviderManager.DomainRemovalMode` with exactly three cases, verified
  in `NSFileProviderManager.h`: `removeAll` (0), `preserveDirtyUserData` (1),
  `preserveDownloadedUserData` (2). `removeDomain(_:mode:completionHandler:)` is `macos(12.0)`
  (`FILEPROVIDER_API_AVAILABILITY_V4_0_IOS`) and returns a `preservedLocation: URL?` in its
  completion. `gemini.md` §1 flags `.preserveDirtyUserData` as the macOS preservation strategy that
  keeps locally-modified files rather than purging them.
- **Testing-mode entitlement.** `claude-local.md` §6.1 quotes Apple: "you must remove it before you
  submit your app to TestFlight or the Mac App Store", and "The system registers the domain's testing
  mode when you add the domain… You can't change the test mode after you add the domain."
- **Shared Drives are containers, not domains.** `openai-gpt56.md` §1.4 places "My Drive, Shared
  Drives, Shared with me" under the account's `.rootContainer`. That settles the brief's first open
  question and keeps one domain per account.
- **Design authority.** `DESIGN.md` — copy is about Drive and this Mac, never our sync engine;
  headings are claims; never blame the user. Mocks: `design/mocks/html/finder-sidebar-location.html`
  (two always-mounted entries, never a switcher), `settings-accounts.html`,
  `settings-accounts-remove.html`, `menubar-accounts.html`.

## Requirements

**Extension target and identity**

1. `apps/macos/project.yml` gains a File Provider extension target whose principal class adopts
   `NSFileProviderReplicatedExtension`, bundle id `app.scrim.mac.fileprovider`, deployment target
   macOS 14.0, embedded in the `Scrim` app target.
2. The domain identifier is a stable per-account UUID minted at first sign-in and persisted in the
   shared store (SCR-0001). It is never the email address, never a Drive user id, and never derived
   from anything the user can change.
3. The identifier must contain no character from the set `[/:]` (`NSFileProviderDomain.h`). A UUID
   string satisfies this; the constructor enforces it and rejects otherwise.
4. Domains are constructed with `NSFileProviderDomain(identifier:displayName:)` — the replicated
   initialiser. The non-replicated `pathRelativeToDocumentStorage` initialiser is not used.
5. `displayName` is the account email address (e.g. `luke@rhodes.gg`); macOS renders it under
   Locations prefixed by the app name, matching `finder-sidebar-location.html`.

**Registration and launch reconciliation**

6. Adding an account calls `NSFileProviderManager.add(_:)` exactly once, after OAuth has completed
   and the refresh token is readable from the shared Keychain group (SCR-0002 ordering, per
   `openai-gpt56.md` §1.3).
7. On every host-app launch the app calls `NSFileProviderManager.getDomainsWithCompletionHandler(_:)`
   and reconciles against the account list in the shared store before any `add`. It never calls
   `add` unconditionally.
8. Reconciliation is three-way: an account with no domain is added; a domain whose `displayName`
   differs from the account's is re-added with the same identifier to update it; a domain with no
   corresponding account is surfaced as an orphan (clause 21), never silently removed.
9. `add` failing with `NSFileWriteFileExistsError` is handled as a recoverable state, not a crash or
   a user-facing error: the app logs it, retains the account row, and presents the repair path in
   clause 21. No launch path may `try!` or force-unwrap around domain registration.
10. Adding a second account produces a second domain; both remain registered and mounted
    simultaneously. No code path deregisters one domain as a side effect of adding another.
11. The app observes `NSFileProviderDomainDidChange` and re-reads domains on it, rather than caching
    a domain list in memory. Neither process's in-memory list is authoritative.

**Removal**

12. Removing an account presents the dialog in `settings-accounts-remove.html` with two options,
    "Keep downloaded files on this Mac" (default) and "Remove downloaded files too", and shows the
    on-disk byte total for the domain.
13. "Keep downloaded files on this Mac" calls `removeDomain(_:mode:.preserveDownloadedUserData)`.
14. "Remove downloaded files too" calls `removeDomain(_:mode:.preserveDirtyUserData)`.
    `.removeAll` is never called from any user-initiated path, because items with unsynced local
    changes must survive both choices.
15. `removeAllDomainsWithCompletionHandler` is not called anywhere in the product.
16. Removal sequence is: pause transfer scheduling for the domain → remove the domain → delete the
    account's refresh token from the Keychain → delete its rows from the shared store. A failure at
    any step leaves the account row present and marked as needing repair rather than half-deleted.
17. The `preservedLocation` URL returned by the removal completion is stored and surfaced as a
    "Reveal in Finder" affordance in the post-removal confirmation. When it is `nil`, the affordance
    is omitted rather than pointing at a guessed path.
18. When any item in the domain has unsynced local changes, the dialog shows the count and states
    that those items are kept whichever option is chosen (`menubar-accounts.html`,
    `settings-accounts-remove.html`).

**Entitlements and build configuration**

19. The App target and the extension target both carry `com.apple.security.app-sandbox`,
    `com.apple.security.network.client`, `com.apple.security.application-groups` and
    `keychain-access-groups`.
20. `com.apple.developer.fileprovider.testing-mode` appears only in a Debug-only entitlements file.
    The Release entitlements file does not contain it, and `domain.testingModes` is left at its
    default (empty) in any build that is not Debug.

**Repair, disconnect, and status**

21. An orphaned or unregisterable domain is presented as one repair row in Settings → Accounts with a
    single action that removes the stale domain (`.preserveDownloadedUserData`) and re-adds it. Copy
    names the fix and does not blame the user (`DESIGN.md`).
22. Pause/resume for an account uses `disconnect(reason:options:)` / `reconnect()` on that account's
    manager only. Pausing one account leaves the other syncing, as stated in `settings-accounts.html`.
23. Settings → Accounts and the menu-bar Accounts popover render one row per registered domain, read
    from `getDomainsWithCompletionHandler`, with per-account state. Neither surface offers an
    account switcher, a "current account", or any control that unmounts one account to view another.

## Acceptance criteria

An XCTest suite against a signed Debug build with the testing-mode entitlement, plus one
release-configuration inspection, can assert all of the following.

- **AC1** After completing sign-in for account A, `getDomainsWithCompletionHandler` returns exactly
  one domain whose `displayName` equals A's email and whose `identifier` equals the UUID persisted
  in the shared store. (R2, R5, R6)
- **AC2** After signing in account B, the call returns two domains; both have `isDisconnected == false`;
  A's identifier is unchanged. (R10)
- **AC3** Relaunching the host app with both domains already registered completes launch with no
  thrown error, and the domain count is still exactly two with unchanged identifiers. (R7, R8)
- **AC4** With the domain's replication directory present on disk but the domain deregistered,
  `add` returns `NSFileWriteFileExistsError`, the app does not crash, and the account row reports the
  repair state. Invoking the repair action leaves exactly one registered domain for that account.
  (R9, R21)
- **AC5** Changing an account's stored email and reconciling updates the existing domain's
  `displayName` without changing its `identifier` and without a second domain appearing. (R8)
- **AC6** Removing an account via "Keep downloaded files on this Mac" removes the domain, and every
  file that was materialized before removal is readable at the returned `preservedLocation` with its
  bytes intact. (R13, R17)
- **AC7** With at least one item carrying unsynced local changes, removal via "Remove downloaded
  files too" still leaves that item's local content readable. (R14)
- **AC8** After a removal completes, no Keychain item and no shared-store row remains for that
  account, and the other account's domain is still registered and connected. (R16)
- **AC9** `disconnect(reason:)` on account A leaves A's domain with `isDisconnected == true` and B's
  with `isDisconnected == false`. (R22)
- **AC10** A build produced in the Release configuration has no
  `com.apple.developer.fileprovider.testing-mode` key in the entitlements of either the app or the
  extension binary (`codesign -d --entitlements`). (R20)
- **AC11** A repository-wide search finds no call to `removeAllDomains` and no call site passing
  `.removeAll`. (R14, R15)

## Out of scope

Enumeration, sync anchors and `startPageToken` (SCR-0005); item fetch, upload and eviction
(SCR-0006, SCR-0007, SCR-0016); the OAuth flow and Keychain storage themselves (SCR-0002); the
shared store schema (SCR-0001); menu-bar aggregate status beyond the per-account rows (SCR-0008);
badges and decorations (SCR-0009); `claimKnownFolders` / Desktop & Documents replication;
`NSFileProviderDomain(displayName:userInfo:volumeURL:)` external-volume domains; a user-editable
display label; Shared Drives as separate domains.

## Assumptions

- **A1** Shared Drives are enumerated as containers beneath the account's `.rootContainer`, not as
  separate domains (`openai-gpt56.md` §1.4). One domain per Google account, always.
- **A2** Display name is the account email, not a user-editable label. The mechanism for a label
  later is free — `addDomain` updates `displayName` on re-add with the same identifier — so this is
  deferrable without rework.
- **A3** The host app is the only process that registers or removes domains; the extension never
  calls `add` or `remove`.
- **A4** `.preserveDirtyUserData` preserves locally-modified content on macOS. The header comment
  ("keeps the at least all the dirty corresponding user data around") supports this; the exact
  boundary between "dirty" and "current" is untested and is why `.removeAll` is banned rather than
  merely discouraged.
- **A5** `supportsSyncingTrash` is left at its documented default of `YES` (`macos(13.0)`); trash
  behaviour is not specified here.
- **A6** `docs/CODING_PRACTICES.md` has no Swift section; its cross-cutting rules (no force-unwrap on
  a boundary, explicit error handling, CP §7 self-review) apply, and Swift specifics take the
  `docs/NEW_PROJECT_BEST_PRACTICES.md` default.

## Open questions

- Does `.removeAll` in fact destroy dirty user data, or does the framework preserve it regardless?
  Answering it empirically would let the "Remove downloaded files too" path use the mode its name
  implies; until then clause 14 stands.
- Should a signed-out-but-not-removed account keep its domain registered (browsable but
  disconnected) or deregister it? `settings-accounts.html` shows "signed out · local files kept",
  which reads as *registered and disconnected*, but the mock does not settle it.
- What is the correct behaviour when the user disables the domain in System Settings
  (`NSFileProviderDomain.userEnabled == NO`)? It is readable but not writable by us.

## Risks

- **The `NSFileWriteFileExistsError` path is unreproducible without a real disk-state fixture.**
  Getting AC4 to run requires deregistering a domain while leaving `~/Library/CloudStorage`
  artefacts in place; if that cannot be forced, the highest-value clause in the spec ships untested.
- **Testing mode is fixed at `add()`** (`claude-local.md` §6.1) — a Debug build that registers a
  domain with testing modes and a Release build that does not are not the same domain, so switching
  builds against the same account forces a remove-and-re-add and resets local state. Developers will
  hit this and read it as data loss.
- **Two File Provider domains overlapping user directories is a known race class** — `claude-local.md`
  §6.4 reports `fileproviderd` silently reverting shell operations under iCloud Drive's
  Desktop & Documents sync. It is the reason `claimKnownFolders` is out of scope; a later feature that
  turns it on inherits this risk.
- **A half-completed removal is the worst state in the feature**: domain gone, token present, rows
  present, files orphaned. Clause 16's ordering and repair state are the mitigation, and the failure
  is silent if that ordering is not respected.
- **`preservedLocation` may be `nil`** on a path the tests do not cover, and a UI that assumes a URL
  would present a dead "Reveal in Finder". Clause 17 handles it; a regression here is invisible until
  a user removes an account with nothing materialized.
