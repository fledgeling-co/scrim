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
