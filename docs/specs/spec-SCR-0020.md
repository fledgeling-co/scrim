# spec-SCR-0020 — The app that actually mounts: the durable account and the composition root

**ID:** SCR-0020 · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P0
**Status:** Triaged — ready to plan
**Brief:** `docs/features-to-triage/consumed/SCR-composition-root.md`
**Mocks:** none new. This item wires surfaces that are already drawn and already built.
**Depends on:** SCR-0001 (the shared store and its migrator), SCR-0002 (`AccountRecord`,
`AccountRecordStore`, `AuthCoordinator`), SCR-0004 (`FileProviderDomainManager`,
`DomainCoordinator`), SCR-0016 and SCR-0019 (they are the last two items that widen `CommandName`,
and the queue drain should be written once against the final set)

## Summary

Nineteen items are merged, every gate is green, and the product cannot mount a Google Drive.

Not because a unit is wrong — every unit is built and tested — but because **nothing constructs
them and nothing stores an account durably**. These are two halves of one defect: the composition
root is missing because there is nothing durable for it to compose from.

The measurement, taken on `main` at `2d20c2f`, in `Sources/` only, tests excluded:

| Type | Declared | Constructed in `Sources/` |
|---|---|---|
| `DomainCoordinator` | yes | **0 sites** |
| `DeltaLoop` | yes | **0 sites** |
| `ThumbnailService` | yes | **0 sites** |
| `ConflictCommandExecutor` | yes | **0 sites** |

`OrphanSweep` takes a `DomainCoordinator`, so it is unreachable for the same reason.
`FileProviderDomainManager.add` — the one call that puts a location in Finder — has no caller;
`MenuBarModel` only ever calls `getDomains()`. `App.swift`'s `onSignIn` and `onOpenInFinder` are
both `{}`.

## The root cause, which the code already names

`FileProviderExtension.init(domain:)` — the initialiser **the system itself calls** — sets
`services`, `contentFetcher`, `localChanges`, `thumbnails` and `actionHandlers` to nil/unavailable,
and says why in its own comment:

> *"Nil until an account can be resolved for this domain. Assembling it needs a durable account
> record — SCR-0002's `AccountRecordStore` is in-memory today — so the honest state here is 'not
> yet', reported as `notAuthenticated` rather than as an empty Drive."*

That comment is accurate and it is the whole item. SCR-0002 R16 deliberately depended on the
`AccountRecordStore` **protocol** so the credential layer could be built ahead of SCR-0001's
concrete store. SCR-0001 then shipped the store without ever conforming to it. So:

- `InMemoryAccountRecordStore` is the **only** conformance anywhere in `Sources/`.
- `AppUI.AuthEnvironment` and `AppUI.MenuBarEnvironment` **default** their store parameter to
  `InMemoryAccountRecordStore()`, and `App.swift` constructs both with no arguments.
- There is no `accounts` table in the migrator at all.

Two consequences follow, and neither is a subtle one. **Sign in, quit, relaunch, and you are
signed out** — the record lived in a dictionary in the host process. And **the extension can never
see the account even within one launch**, because it is a separate process and an in-memory
dictionary does not cross a process boundary. The second is why the extension's real initialiser
assembles nothing, and it is why no amount of host-side wiring alone would fix this.

The store is the right home rather than a second mechanism: it already lives in the App Group
container, both processes already open it, its role split (SCR-0001 R4) already distinguishes a
host-role writer from an extension-role reader, and `Migrations` is already the one owner of schema
change. Tokens stay in the Keychain, unchanged — this is the *record*, not the credential.

## Requirements

- **R1** A durable `AccountRecordStore` conformance backed by SCR-0001's store, in a new `accounts`
  table added by a forward-only migration under SCR-0001's rules. The migration is the next free
  version at landing time, and its column set and any CHECK vocabulary are **frozen literals**, not
  derived from a live enum — `registerV1` derived its from `WorkingSetReason.allCases` and
  `StoreLayout.tombstoneGuardedTables`, which made a v1 database accept a reason v1 never shipped
  and try to create a trigger on a table four versions away.
- **R2** Writes go through the host role and reads through the extension role, per SCR-0001 R4. The
  extension never writes an account record.
- **R3** `FileProviderExtension.init(domain:)` resolves the record for its domain and assembles
  `EnumerationServices`, `ContentFetcher`, `LocalChangeCoordinator`, `ThumbnailService` and the
  action handlers from it. With no record it keeps today's behaviour exactly — `notAuthenticated`,
  never an empty Drive.
- **R4** The extension owns the loops that must run without the app: `DeltaLoop` and
  `ThumbnailService`. The host owns `DomainCoordinator`, `OrphanSweep` and the command drain. This
  follows R2 and from `App.swift`'s standing rule that quitting the agent does not stop sync.
- **R5** Signing in adds a domain: `AuthCoordinator` success writes the record, then
  `FileProviderDomainManager.add` runs. Signing out disconnects; it does not remove.
- **R6** The purge handed to `DomainCoordinator` is a `CompositeDomainPurge` over every registered
  purge — today `SyncStoreDomainPurge` and SCR-0012's thumbnail cache. SCR-0012's report is
  explicit that passing the store alone means R25's purge never reaches the cache.
- **R7** The command queue is drained. `ConflictCommandExecutor` (SCR-0017) is executable and
  unscheduled today; SCR-0019's `pinRoot`/`unpinRoot` and SCR-0016's `freeUpSpace` join the same
  drain.
- **R8** `onSignIn` and `onOpenInFinder` do their jobs.
- **R9** Termination does not disconnect, remove or tear down a domain.

## Acceptance criteria

- **AC1 [SPM]** A **reachability test** asserts that every long-lived coordinator named in R4 is
  constructed on a path rooted at the app's composition root or the extension's `init(domain:)`.
  It must fail when a coordinator is added with no call site — otherwise it decays into the state
  it exists to replace. Include a negative control: a deliberately unreferenced fixture type is
  reported.
- **AC2 [SPM]** An account written through the host-role store is read back by a **second store
  instance opened separately** — the cross-process case an in-memory dictionary cannot pass, and
  the one that actually reproduces "sign in, quit, relaunch".
- **AC3 [SPM]** `FileProviderExtension.init(domain:)` against a store holding a matching record
  yields non-nil `services`, `contentFetcher`, `localChanges` and `thumbnails`; against an empty
  store every one stays nil and the callbacks answer `notAuthenticated`. Both arms asserted — the
  second is today's behaviour and must not regress.
- **AC4 [SPM]** The purge passed to `DomainCoordinator` is asserted **by identity over the
  registered set**, not by count: adding a cache without registering it fails here. A count check
  passes forever at two.
- **AC5 [SPM]** A `keepMine` row written to `commands` reaches `ConflictCommandExecutor` and is
  marked done; the same for `pinRoot`/`unpinRoot` and `freeUpSpace` once those merge. An unknown
  command name is left alone rather than consumed, so a newer build's row is not destroyed by an
  older drain.
- **AC6 [SPM]** Termination runs no disconnect, removal or domain mutation — asserted against a
  recording `DomainManaging` double, since R9 is a prohibition and only a recorder can show
  absence.
- **AC7 [ENTITLED]** Sign-in produces a Finder location: `add` is called and `getDomains()` returns
  it. Device-gated — domain registration needs the entitlement and a signed build.
- **AC8 [ENTITLED]** Quit the agent with a transfer in flight; the transfer continues. This is R9's
  real claim and no SPM test can make it.

## Decisions taken at triage, so planning does not reopen them

- **The account record goes in the shared store, not a second file or `UserDefaults`.** The
  extension has its own defaults domain — SCR-0005 clause 22 already rejected `UserDefaults` for
  exactly this reason — and a second file would be a second thing that can disagree with the store
  about which accounts exist.
- **The reachability gate is a test that builds the real graph, not a grep.** Grepping for `Type(`
  is what found this defect, and it is defeated by any factory or generic. A test that constructs
  the root and asserts the object graph cannot be dodged that way. It needs the root to be
  constructible without a signed build, which is a design constraint on the root.
- **The root does not live in `AppMain`.** There is no `AppMain` target in `Package.swift` at all — not merely no test target — so `swift build` never compiles it and `swift test` cannot reach it; `App.swift` says as much in its own header. Putting the composition root there would leave the one file that makes nineteen items reachable outside the only gate this project runs, which is the same shape as the defect being fixed. It goes in a new `AppComposition` package target, as `AppUI` is one.
- **This lands after SCR-0016 and SCR-0019**, so R7's drain is written once against the final
  `CommandName` set rather than three times. It is not blocked on them for R1–R4, which is the
  larger half; a plan may split on that line.
- **Tokens are not touched.** They stay in the Keychain under SCR-0002's rules. This item stores
  the *record* — which accounts exist, their domain state, their connection state — and nothing
  secret. `docs/CODING_PRACTICES.md` and the repo's 1Password rule both stay satisfied because no
  new secret is introduced.

## What this spec does not claim

It does not claim the product works once this lands. AC7 and AC8 are device-gated, and roughly 60
skipped tests across the fleet are waiting on the same signed, entitled, domain-registered build.
What it claims is narrower and checkable: that the parts are reachable and the account survives a
relaunch, which are today both false.
