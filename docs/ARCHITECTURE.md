# Scrim — Architecture & Repo Shape

Mount Google Drive natively into macOS Finder — dataless files, real progress, and offline pinning that survives a reboot. A pnpm + Turborepo monorepo (BP §17). This doc is the durable map of the surfaces and their boundary rules — update it in the same change as any architecture shift.

## Surfaces and governance

| Surface | Path | Stack | Governed by | Ships to |
|---|---|---|---|---|
| Web app | `apps/web` | Next.js App Router, React, TS strict | `docs/CODING_PRACTICES.md` + `docs/NEW_PROJECT_BEST_PRACTICES.md` | Vercel (syd1) |
| macOS app | `apps/macos` | Swift/SwiftUI via XcodeGen (SPM `AppCore` holds logic, SPM `SyncStore` holds the shared durable store) | Apple platform conventions + CP cross-cutting rules | Developer ID DMG / TestFlight (fastlane) |
| macOS File Provider extension | `apps/macos/Sources/FileProviderExtension` | Swift, `NSFileProviderReplicatedExtension`; an SPM target as well as an Xcode `app-extension` target, embedded in the app | Apple platform conventions + CP cross-cutting rules | inside the app bundle (`Contents/PlugIns`) |
| Design tokens | `packages/design-tokens` | Generated `tokens.css` from one source, drift-gated | BP §22 | consumed by every UI surface |

## Boundary rules (the ones that don't move)

- **The browser calls only its own BFF** — client HTTP goes through `apps/web` route handlers, which attach auth/tenant context server-side; the API is never called from the browser directly (BP §24).
- **The server is the single authority for env- and tenant-gated behaviour** — never branch on `NODE_ENV` or a public env var in client code (BP §24).
- **Trust boundaries are Zod-validated, never cast** — including AI/model output (CP §1, BP §6).
- **Secrets live in 1Password** (`.env.local` op:// references; see CLAUDE.md § Secrets), never in source or chat.
- **Cross-surface logic lives once**: shared business logic belongs in `crates/core` (when present) or a shared package — never duplicated per platform.

## The macOS shared store (SCR-0001)

The host app and the File Provider extension are **independent processes with independent
lifetimes**, and the extension runs as one instance *per domain* — so a two-account install is one
host plus two extension processes, not two processes. Neither may hold essential state only in
memory.

- **`apps/macos/Sources/SyncStore`** is the SPM target holding that state: one SQLite database (GRDB,
  WAL) in the App Group container `group.app.scrim.mac`, carrying item metadata,
  Drive page tokens, the transfer queue, the pin set, conflict records, error rows and the host's
  command queue. One file for every domain, with a `domain_id` column where a row is domain-scoped.
- **Ownership is by role, not process.** `ExtensionStore` is the sole writer of sync state.
  `HostStore` writes only the command queue and reaches everything else through reads — enforced in
  the type system (there is no sync-state write member to call) with a runtime check behind it.
  Adding a sync-state write member to the host surface is a build failure, by design.
- **`purgeDomain(_:)` is the one documented exception to that rule** (SCR-0001 R4a, SCR-0004
  clause 16), because after `removeDomain` there is no extension instance left to delete the
  removed domain's rows and the next sign-in mints a fresh identifier — so without it a
  removed-and-re-added account leaks every sync row it ever had. It writes a durable tombstone
  *before* the domain is deregistered, and deletes in short chunks afterwards: `removeDomain`
  returning does not mean the extension process has exited, and one `DELETE` across a large domain
  is the very large write transaction the WAL bound exists to prevent.
- **No credential material lands here.** OAuth tokens live only in the Keychain (SCR-0002). The
  schema carries no name from the credential denylist, and a byte-scan test proves the store holds
  only what was written to it.
- **The database, its `-wal`, its `-shm` and the migration lock all live in one directory**, because
  WAL across sandboxed processes needs write access to the directory, not just the file. Every target
  that opens the store must carry `com.apple.security.application-groups`;
  `AppGroupLocator` refuses to hand back a path when the process does not, because macOS otherwise
  returns a *private* container path that looks shared.
- **Change notification is a hint, never truth.** A coalesced Darwin notification says "refresh now";
  it is lossy by design and delivered on the main runloop, so every consumer must be correct under a
  polling fallback. No correctness decision may rest on a notification alone.
- **The transfer queue is bookkeeping, not a work list** (SCR-0007). `claimNextTransfer` is a
  pull-based drainer, which is the right shape for a download and the wrong one for a local write:
  the system is already the retry engine for `createItem` / `modifyItem`, and it replays the
  callback with the same item identifier after a crash. So an upload row is *attached to* by the
  replayed callback — `claimTransfer(domainId:itemIdentifier:owner:)` — and a relaunch scanner that
  started every non-terminal row would be a second driver for a file the system is already driving.
- **A confirmed offset and a progress figure are different columns for a reason.** `bytes_transferred`
  may count bytes we believe we wrote; `confirmed_offset` moves only from a server-reported `Range`.
  Folding them together is how a resume comes to start after bytes Drive never received, which Drive
  then answers `200` over with no local signal.
- **Whether shared WAL across the sandbox boundary is safe is still open** —
  `docs/spikes/SCR-0001-wal-spike.md` carries the state and what would close it. The access-layer API
  is handle-first so the fallback (per-process store + XPC control plane) would change only the
  implementation.

## How recursive offline works (SCR-0015 → SCR-0019)

**`docs/decisions/recursive-offline.md` is the record**, and it currently names no winner: the
measurement is device-gated and has not been performed. Read it before assuming either shape.

The question is whether "Keep Offline" over a folder tree is a *policy* the system drives
(`.downloadEagerlyAndKeepDownloaded` on the pinned root, `.inherited` below, our own store holding
the authoritative pin set) or an *application-level durable scheduler* issuing
`requestDownloadForItem` per blob. The panel split on it; the SDK leans declarative and does not
settle it. What the header actually documents is automatic scheduling on a **move-in** of an
`.inherited` item, not on a policy change over a subtree that is already enumerated — so SCR-0019
ships its own fill regardless, and SCR-0015's measurement does not gate it.

Three things from that work are load-bearing outside the spike:

- **Materialization is witnessed by the system, host-side.** `enumeratorForMaterializedItems` plus
  `NSNotification.Name.fileProviderMaterializedSetDidChange` — not `isDownloading`/`isDownloaded`,
  which are ignored on a replicated extension, and not a metrics export, which is CloudKit-console
  telemetry rather than a runtime call. A count read from our own store cannot witness a failed
  evict.
- **The pin set stays ours.** Apple's own pinning lives in a `com.apple.fileprovider.pinned` xattr
  and cannot answer "what is pinned and how large" without an exhaustive scan, so both shapes keep a
  queryable pin set and answer the byte total with a `SUM`.
- **Rate limiting is normal operation.** 403/429 is a recorded metric, never a pass/fail and never a
  reason to pick an implementation.

The spike's code lives in the `PinSpike` SPM target, `#if SCRIM_PIN_SPIKE`-gated and depended on by
nothing that ships; `apps/macos/scripts/check-release-excludes-spike.sh` asserts the built Release
product carries neither its symbols nor the testing-mode entitlement.

### What SCR-0019 shipped

Both halves, because they answer different questions (D1). **Retention** is the content policy and
nothing else — `ContentPolicyResolver` is one pure function over three cases (domain root → lazy,
pin root → eager, everything else → `.inherited`), and a descendant is never written individually
because the framework resolves inheritance nearest-ancestor-wins. **Fill** is ours, in
`Sources/AppCore/Pins/`: non-terminal `pin_membership` rows *are* the queue, so resume is a query
and there is no second representation to disagree with the first.

Three boundary rules follow from the framework rather than from taste, and each is enforced by a
type rather than by a call-site convention:

- **`materialized` comes from the system's own materialized set.** `PinTransitionOrigin.fill` has no
  legal edge into it, so a download whose completion reported success cannot write the state that
  claims local bytes. Reconciliation is bidirectional: an item the system evicts while its pin
  stands returns to the queue and writes **no error record**, because automatic eviction is a
  non-fault.
- **The working set is the only channel.** A pin commits its `pins` row, its membership row and the
  `pinned` working-set reason in one transaction, then signals
  `NSFileProviderWorkingSetContainerItemIdentifier` — the only identifier a replicated extension's
  signal reaches; "other container identifiers are ignored".
- **Nothing is requested that the system has not enumerated.** Discovery goes *through*
  `requestDownloadForItem` on a folder, whose documented effect is one level of enumeration, and the
  children come back through our own enumerator before they become members.

The pre-flight's figures cross the process boundary through the extension's vended
`NSFileProviderServicing` source (caller → extension, the direction this needs); an unreachable
service falls back to a store-only **floor** marked `isExact == false`, which never softens a block.

### What SCR-0016 shipped

The eviction engine (`Sources/AppCore/Eviction/`), and it is a **pass structure rather than a
call-and-check loop**: enumerate the materialized set, issue `evictItem`, re-enumerate, diff. That
shape is forced by three properties of the shipping framework, not chosen:

- `evictItem` on a directory recurses and **stops at the first child it cannot evict, having
  possibly already evicted others** — so one call is neither a success nor a failure.
- the failure names its offenders **by URL, not by item identifier**, and the list is documented as
  "capped to an implementation-defined number" — so an error is a *sample* of the blockers, which is
  why the re-drive loop is the only way a blocker past the cap is ever seen.
- `isDownloaded` / `isDownloading` are ignored on a replicated extension, so the call cannot say
  what it removed; materialization comes only from `enumeratorForMaterializedItems`.

So the error supplies the **reasons** and the enumeration supplies the **counts**, and `bytesFreed`
is a diff of two enumerations priced from our own recorded sizes — never a return value and never a
free-disk delta, which moves for unrelated reasons.

Two boundaries are load-bearing:

- **Unpinning ends a commitment; it does not free disk.** Clause 11 runs SCR-0019's ordered
  `clearPin(root:)` → (signal, `waitForStabilization`) → `evictItem`, in that order and to
  completion, and the run records which roots it cleared. Conflating the two is how a repair button
  deletes a user's offline files.
- **Automatic eviction is not a fault.** `AutomaticEvictionAttributor` subtracts this feature's own
  runs, the sync engine's applied removals and local deletes, and hands the residual to SCR-0018's
  `EvictionReporter` — which produces `localDiskPressure(.automaticEviction)`, whose `isFault` is
  false. No error row and no decoration is written on that path.

Both entry points — the Finder custom action and the storage panel's `freeUpSpace` command row —
meet at one `EvictionEngine`, which is an actor so clause 2's single-flight is a property of the
type. The control plane is the `commands` table, not XPC: the host has no other channel into the
extension, and the run's outcome reaches the host as a row in the shared store.
