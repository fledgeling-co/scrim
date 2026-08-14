# plan-SCR-0020 — The app that actually mounts: the durable account and the composition root

**Spec:** `docs/specs/spec-SCR-0020.md` · **Surface:** macos · **Mocks:** none new
**Depends on:** SCR-0001 (store, migrator, role split), SCR-0002 (`AccountRecord`,
`AccountRecordStore`, `AuthCoordinator`), SCR-0004 (`FileProviderDomainManager`,
`DomainCoordinator`, `CompositeDomainPurge`), SCR-0016 and SCR-0019 for the drain only

## Shape

Two halves, and the order between them is the whole plan: **the account first, the wiring second.**
Every attempt to wire this up before the record is durable produces a composition root that
assembles nothing, because the extension is a separate process and the only `AccountRecordStore`
conformance in `Sources/` is a dictionary in the host's memory.

So the first commit is a migration and a store conformance, and it is testable on its own with no
composition root anywhere: write a record through a host-role handle, open a **second** store
instance, read it back. That single test is the one that would have caught this defect at any point
in the last nineteen items, and it does not need an entitlement, a domain or a signed build.

The second half is then mechanical and mostly deletion of defaults. `AuthEnvironment` and
`MenuBarEnvironment` each default their store parameter to `InMemoryAccountRecordStore()`, and
`App.swift` takes the default. Those defaults are the bug wearing the costume of a convenience:
they make an unwired app compile and run and look fine. They go, and the root passes the real store
explicitly — which is also what makes AC1's reachability test possible, because a graph assembled
from defaults has no single place to assert about.

The third piece is the drain, and it is deliberately last and deliberately dumb: a loop over
non-terminal `commands` rows dispatching by name. It is written once, after SCR-0016 and SCR-0019
have added their cases, and it **leaves an unknown name alone** rather than consuming it — an older
build draining a newer build's row is a row destroyed, and both processes share this table.

**What this plan does not do.** It does not make the product work; AC7 and AC8 are device-gated and
say so. It does not touch tokens — the Keychain layer is SCR-0002's and stays exactly as it is.
And it does not add a second persistence mechanism: the record goes in the store both processes
already open, for the same reason SCR-0005 clause 22 refused `UserDefaults` (the extension has its
own defaults domain).

## Files

**Add — `Sources/SyncStore/`**

| File | Holds |
|---|---|
| `AccountRecordTable.swift` | the `accounts` row model and its GRDB mapping, keyed on `account_id` |
| `StoreAccountRecords.swift` | the durable `AccountRecordStore` conformance. Host-role writes, extension-role reads (SCR-0001 R4); it consumes the role types, it does not declare one |

**Edit — `Sources/SyncStore/Migrations.swift`**

One migration, at the next free version **at landing time** — not at authoring time. Four items in
this fleet each wrote "the next migration" against a number that was free when they started, and
the number is decided by landing order. Its column set and any CHECK vocabulary are **frozen
literals**: `registerV1` derived its from `WorkingSetReason.allCases` and its trigger list from
`StoreLayout.tombstoneGuardedTables`, which made a v1 database accept a reason v1 never shipped and
try to create a trigger on a table four versions away. Add the table's tombstone triggers in the
same migration that creates it.

**Add — a new `AppComposition` SPM target, NOT `Sources/AppMain/`**

| File | Holds |
|---|---|
| `CompositionRoot.swift` | the one place the host's object graph is built: store handle, durable account store, `DomainCoordinator` with a `CompositeDomainPurge` over the registered set, `OrphanSweep`, the command drain |
| `CommandDrain.swift` | R7. Polls non-terminal `commands`, dispatches by name, marks done. Unknown name → left alone |

**Why not `AppMain`.** Checked against `Package.swift`: there is no `AppMain` target at all — not
merely no test target. `Sources/AppMain/App.swift` is compiled **only by Xcode**, and says so
itself: *"Anything written here is only ever built by Xcode and would ship outside the gate."* So
`swift build` never compiles it and `swift test` can never reach it. Putting the composition root
there would place the one file that makes nineteen items reachable outside the only gate this
project runs, which is the same shape as the defect this item exists to fix. It goes in a package
target for the reason `AppUI` is one (SCR-0002 made that move for views, for this reason).

**Edit — `Sources/AppMain/App.swift`** — stay a thin shell: call `AppComposition`'s root, hand its
graph to the existing environments, implement `onSignIn` and `onOpenInFinder`, add nothing to
termination.

**Edit — `Sources/AppUI/AuthEnvironment.swift`, `Sources/AppUI/MenuBar/MenuBarEnvironment.swift`**
— remove the `= InMemoryAccountRecordStore()` defaults. `InMemoryAccountRecordStore` itself stays:
it is the right double for the many tests that use it, and it is only dangerous as a default.

**Edit — `Sources/FileProviderExtension/FileProviderExtension.swift`** — `init(domain:)` resolves
the record for its domain from the extension-role store and assembles `EnumerationServices`,
`ContentFetcher`, `LocalChangeCoordinator`, `ThumbnailService` and the action handlers. The
no-record arm keeps today's behaviour byte for byte.

**Add — tests**

| File | Covers |
|---|---|
| `Tests/SyncStoreTests/AccountRecordDurabilityTests.swift` | AC2, across two separately-opened store instances |
| `Tests/AppCompositionTests/ReachabilityTests.swift` | AC1, including the negative control |
| `Tests/AppCompositionTests/CompositionRootTests.swift` | AC4 (purge set by identity), AC6 (recording `DomainManaging`, asserting absence) |
| `Tests/AppCompositionTests/CommandDrainTests.swift` | AC5, including the unknown-name row surviving |
| `Tests/FileProviderExtensionTests/ExtensionAssemblyTests.swift` | AC3, both arms |
| `Tests/.../DeviceLaneTests.swift` | AC7, AC8 as explicit skips naming their reason |

`AppMain` is Xcode-only, which is exactly why nothing there was ever gated — and it is why the root
does not live there. `AppComposition` and its test target are part of this item; without them AC1
cannot run in the lane that matters.

## Risks

- **The reachability test is the deliverable most likely to be built so it cannot fail.** It must
  assert over a *discovered* set — the coordinators the module declares — not a hand-written list,
  or it silently stops covering the next one added. The negative control is what proves it reads
  anything at all.
- **The migration collides.** SCR-0019 authored v6 and SCR-0017 landed v6 first; this one will meet
  the same thing. Expect to renumber at rebase, and do not restructure to avoid it.
- **`init(domain:)` doing I/O.** The system calls it; opening a store there must not throw or block
  on a missing container. The no-record path already exists and is the fallback — keep it as the
  failure mode rather than inventing a new one.
