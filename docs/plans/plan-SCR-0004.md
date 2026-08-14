# plan-SCR-0004 — Finder location per Google account

**Spec:** `docs/specs/spec-SCR-0004.md` (revised 2026-08-15 after out-of-family review) · **Surface:** macos ·
**Mocks:** `finder-sidebar-location.html`, `settings-accounts.html`, `settings-accounts-remove.html`, `menubar-accounts.html`
**Depends on:** SCR-0001 (store), SCR-0002 (sign-in + `AccountRecordStore`)

## Shape

The spec is mostly *decision* logic — what to do given a set of account rows and a set of domains —
wrapped around a handful of `NSFileProviderManager` calls. That split is the whole plan:

1. **Reconciliation and repair are pure functions**, not methods on a manager. `reconcile(accounts:
   domains:) -> [DomainAction]` and `repairPlan(for:) -> [RemovalStep]` take snapshots in and return
   actions out, touching no framework type. Clause 8 is four-way, clause 21 has three distinct
   branches, and clause 16a adds a fifth account state — that is a decision table, and a decision
   table wants a table test, not a device.
2. **One seam over the framework: `DomainManaging`.** Every `addDomain` / `removeDomain` /
   `getDomains` / `disconnect` / `reconnect` goes through it. AC4b *requires* injecting
   `NSFileWriteFileExistsError`, so the seam is a spec obligation rather than a preference.
3. **The extension target is created but stays nearly empty.** Clause 1 needs the target to exist,
   be embedded, and carry the right entitlements; item behaviour is SCR-0005/0006/0007. Its
   principal class conforms to `NSFileProviderReplicatedExtension` and returns
   `NSFeatureUnsupportedError` from every item method, so the domain mounts and the sidebar entry
   appears without pretending to enumerate anything.

Same gate rule as SCR-0002: everything that can be covered by `cd apps/macos && swift test` lives in
an SPM target. The extension target and the entitlements-on-a-signed-binary check cannot be, and are
listed as device work rather than quietly dropped.

## Files

**Add — `Sources/AppCore/Domains/`**

| File | Holds |
|---|---|
| `DomainIdentifier.swift` | the `[/:]`-refusing factory (R3). Constructs only from a UUID; `init?` returns nil otherwise, so an identifier from a future non-UUID source cannot reach `addDomain` unchecked |
| `DomainSnapshot.swift` | our own value type mirroring the four `NSFileProviderDomain` fields we read (`identifier`, `displayName`, `isDisconnected`, `userEnabled`). The framework class is an immutable snapshot *and* not constructible with arbitrary state, so tests need this to express `userEnabled == NO` (AC15) |
| `AccountSnapshot.swift` | id, email, `domainIdentifier`, connection state (`active` / `signedOut` / `needsRepair(step:)`) |
| `DomainAction.swift` | `.add`, `.updateDisplayName`, `.leaveAlone(reason:)`, `.orphan`, `.repair(steps:)` — `.leaveAlone` carries its reason so AC15's "zero calls" is expressed as a *positive* assertion rather than the absence of one |
| `Reconciler.swift` | pure `reconcile(accounts:domains:) -> [DomainAction]`; clause 8's four arms plus clause 24's `userEnabled == NO` non-action |
| `RemovalSequence.swift` | clause 16 as an ordered `[RemovalStep]` (`disconnect`, `removeDomain`, `deleteKeychain`, `purgeStore`), plus `remainingSteps(after:)` — this is what makes clause 21c resume rather than restart |
| `RepairPlanner.swift` | the three-way branch: orphan ⇒ remove only; unregisterable ⇒ remove-then-add; interrupted removal ⇒ suffix of `RemovalSequence` |
| `AccountsRowModel.swift` | clause 23's **union** of account rows and domains ⇒ one row list with a case per state. This is the file that makes the repair row reachable when `getDomains` cannot see the domain |
| `DomainManaging.swift` | the protocol + `RecordingDomainManager` double (records every call in order, injectable failure per call) |
| `FileProviderDomainManager.swift` | the real `NSFileProviderManager` implementation; thin, no branching |
| `DomainObserver.swift` | registers for `NSFileProviderDomainDidChange` **only after** the first `getDomains` completes (R11), with the ordering recorded so AC16 can assert it |

**Add — `Sources/AppUI/`:** `AccountsSettingsView.swift` (rows from `AccountsRowModel`; repair,
signed-out and System-Settings-disabled states), `RemoveAccountDialog.swift` (two options, keep-files
default, **no size line and no unsynced count** — clauses 12 and 18 both ship the guarantee without
the number until SCR-0016/SCR-0007 land), `PreservedLocationRow.swift` (Reveal in Finder, rendered
only when the URL is non-`nil`).

**Add — `apps/macos/Sources/FileProviderExtension/`:** `FileProviderExtension.swift` — principal
class, `NSFileProviderReplicatedExtension` conformance, every item method returning
`NSFeatureUnsupportedError`. Compiled by Xcode only.

**Change:** `project.yml` (the extension target, embedded in `Scrim`, deployment 14.0 per R1),
`Signing/Extension.entitlements` (SCR-0002 staged the file; add the four keys),
`Signing/Extension-Debug.entitlements` (**new** — the only file carrying
`com.apple.developer.fileprovider.testing-mode`), `Package.swift` (no new target; `Domains/` joins
`AppCore`), `docs/MARKETING-FEATURES.md` (the two SCR-0004 rows move off `spec'd` only when this
merges), `design/mocks/html/settings-accounts-remove.html` (clause 14's copy revision — the current
hint overstates what is freed).

## Order

1. `DomainIdentifier`, `DomainSnapshot`, `AccountSnapshot`, `DomainAction` — the value types, so
   everything after them is testable without a framework.
2. `Reconciler` + its table test. Clause 8's four arms and clause 24 land together; AC14's
   "reconciliation after sign-out issues no `add`" is a `Reconciler` test, not a device test.
3. `RemovalSequence` + `RepairPlanner` + AC17's two-branch assertion.
4. `AccountsRowModel` (clause 23's union) — before any view, because the repair row's reachability is
   a model property.
5. `DomainManaging` + `RecordingDomainManager`; then `FileProviderDomainManager`.
6. `DomainObserver` with the ordering assertion (AC16).
7. The extension target, entitlements files, `project.yml`.
8. `AppUI` views.
9. Source-scan tests (AC11, AC12, AC13) and the source half of AC10.

## Tests (`Tests/AppCoreTests/Domains/`)

The spec's harness preconditions apply to the *device* lane only. Everything below runs under
`swift test` with no signing, no Keychain and no registered domain, because it runs against
`RecordingDomainManager`.

- **AC1/AC2/AC3** as `Reconciler` cases: one account ⇒ one `.add`; two accounts ⇒ two, with the first
  identifier unchanged; both already present ⇒ zero actions.
- **AC4b** injected `NSFileWriteFileExistsError` on `add` ⇒ account goes to `needsRepair`, and
  invoking repair issues exactly one `removeDomain(.preserveDownloadedUserData)` then one `add` with
  the same identifier. Asserted off the recorder's ordered call log.
- **AC5** is a **device** test and the spec calls it the experiment that settles the re-registration
  inference — it cannot be faked against a double, and a doubled version would assert our own
  assumption back at us. It goes on the device checklist, and its outcome is recorded in the spec
  either way.
- **AC6/AC7** call-site halves: the two removal paths issue exactly their own mode, and a repository
  scan finds `.removeAll` at no product call site.
- **AC8** two halves. The purge half asserts that after a successful removal every domain-scoped
  table returns zero rows for that identifier — this needs SCR-0001's `purgeDomain(_:)`, so if that
  is not yet exposed at implementation time, **stop and add it there** rather than asserting only the
  account record, which is exactly the vacuous pass the review caught. The resume half injects a
  failure at each step of `RemovalSequence` in turn and asserts `remainingSteps(after:)` is the
  suffix, and specifically that a failure after `removeDomain` yields no further `add`.
- **AC9** `disconnect` on A leaves B's snapshot untouched — a `RecordingDomainManager` assertion that
  no call carried B's identifier.
- **AC10a** parses both Release `.entitlements` files: the two positive keys must be present (the
  control against a file that was not found or not parsed) and the testing-mode key absent.
- **AC11/AC12/AC13** one source scanner with a shared positive control: the same pass that asserts
  the absence of `removeAllDomains`, `.removeAll`, un-guarded `testingModes` and force-unwraps must
  also *find* the expected `.preserveDownloadedUserData` and `.preserveDirtyUserData` call sites. A
  scan over a tree with no Swift in it otherwise passes clean.
- **AC14** sign-out leaves the domain registered and the row present; the follow-up reconciliation
  issues no `add`. Both are `Reconciler`/`RemovalSequence` assertions.
- **AC15** a `DomainSnapshot` with `userEnabled == false` and a matching account ⇒ exactly one
  `.leaveAlone(reason: .userDisabled)` and zero of everything else.
- **AC16** the observer registers only after the first `getDomains` completion, asserted against the
  recorder's ordering.
- **AC17** orphan repair issues remove-and-no-add; unregisterable repair issues remove-then-add.
  Separate tests, because one shared repair action passes whichever it is tested against.

## Boundaries stubbed, and why

| Boundary | Protocol | Unverified until |
|---|---|---|
| `NSFileProviderManager` | `DomainManaging` | a signed Debug build with the testing-mode entitlement |
| The replication directory on disk | — | AC4a's fixture; the path under `~/Library/CloudStorage` is observed convention, **not documented API**, and nothing outside the fixture may depend on it |
| `purgeDomain(_:)` | SCR-0001's store protocol | SCR-0001 exposes the host-role exception |
| Sidebar rendering of `displayName` | — | first run, by eye. No corpus or SDK evidence establishes how macOS composes "Scrim — luke@rhodes.gg" from `displayName`; tests assert only `displayName` (R5) |

## Manual checklist (device, signed Debug build, testing-mode entitlement)

- **AC5** — the re-registration experiment. Change a stored email, reconcile, and record whether
  `add` against a **live** domain updates or throws. If it throws, clause 8's update arm does not
  exist and clauses 8 and 21b collapse into one path; that is an implementation-blocking finding, not
  a test failure.
- **AC4a** — deregister a domain while leaving its replication directory, confirm
  `NSFileWriteFileExistsError`, confirm no crash, run the repair.
- **AC10b** — `codesign -d --entitlements - --xml` on both Release binaries; a read yielding no
  entitlements fails rather than passes.
- Confirm both sidebar entries appear simultaneously and neither is a switcher.
- Confirm the removal dialog renders correctly with the size line and unsynced count *absent*.

## Carried decisions

All four of the spec's former open questions are decided and recorded in its Decisions section; none
is re-opened here. Three cross-spec edits are prerequisites rather than preferences, and the spec
lists them: SCR-0002 gains `domainIdentifier` on the account record and stops clearing that record on
sign-out; SCR-0001 exposes host-role `purgeDomain(_:)`; SCR-0002's R24 signal assignment moves to
SCR-0018/SCR-0006. **If any of the three is still unapplied when this item starts, apply it first** —
each is a contradiction between shipped specs, and building over one produces code that satisfies
this spec and violates another.
