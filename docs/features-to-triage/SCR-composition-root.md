# SCR-composition-root — the app that actually mounts

**Surface:** macos
**Pipeline:** native / device-gated
**Priority:** P0
**Source:** owner ask (implied by OVERVIEW.md's core claim), found while merging wave 5

## What

Nothing in `apps/macos/Sources/` ever constructs the objects that make the product run, and
nothing ever registers a File Provider domain. Every engine part is built and tested as a unit,
and no call site assembles them. This item is the composition root: the code that turns a
signed-in account into a mounted Finder location, starts the loops, and takes them down again.

Measured on `main` at `c221f4b`, in `Sources/` only (tests excluded):

| Type | Declared | Constructed in `Sources/` |
|---|---|---|
| `DomainCoordinator` | yes | **0 sites** |
| `DeltaLoop` | yes | **0 sites** |
| `ThumbnailService` | yes | **0 sites** |
| `ConflictCommandExecutor` | yes | **0 sites** |

`OrphanSweep` takes a `DomainCoordinator` in its initialiser, so it is unreachable for the same
reason. `FileProviderDomainManager.add` — the one call that would put a location in Finder — has
no caller; `MenuBarModel` only ever calls `getDomains()`. In `Sources/AppMain/App.swift` the
`MenuBarExtra`'s `onSignIn` and `onOpenInFinder` are both `{}`.

## Why

This is the gap the ledger cannot show. Nineteen items are Merged, every gate is green, and the
app does not mount anything — because "the unit is built and tested" and "the unit is reachable
from `@main`" are independent facts and only the first one was ever gated. `OVERVIEW.md`'s claim
is that Drive appears in Finder; today no code path can produce that.

It is also where two runners' own reports pointed, each having correctly declined to widen its
scope:

- SCR-0012: *"`CompositeDomainPurge` exists and is tested, but nothing in this diff constructs
  `DomainCoordinator` — so whoever assembles it in production must pass
  `CompositeDomainPurge([store, thumbnailCache])` rather than the store alone, or R25's purge
  never reaches the cache on a real removal."*
- SCR-0017: *"Nothing in the repo drains the command queue yet, so `keepMine`/`keepTheirs` are
  executable but not yet scheduled."*

Both are real defects that only exist in the union, which is exactly the class this repo has been
bitten by before (`scripts/plan-collision-check.sh` exists because of the same shape).

## Acceptance sketch

- A **reachability test** asserts that every long-lived coordinator is constructed on a path
  rooted at `@main` or at the extension's `init(domain:)`. This is the gate that would have
  caught the four rows above, and it must fail if a new coordinator is added without a call
  site — otherwise it re-becomes the thing it replaces.
- Signing in adds a domain: `FileProviderDomainManager.add` is called with the account's
  identifier, and `getDomains()` then returns it. Signing out disconnects it.
- The purge passed to `DomainCoordinator` is a `CompositeDomainPurge` over **every** registered
  purge, asserted by identity rather than by count, so adding a cache without registering it
  fails here rather than leaking on removal.
- The command queue is drained: a `keepMine` row written to `commands` reaches
  `ConflictCommandExecutor` and is marked done. Same for `pinRoot`/`unpinRoot` (SCR-0019) and
  `freeUpSpace` (SCR-0016).
- `onOpenInFinder` opens the mounted location; `onSignIn` runs the real sign-in.
- Teardown does **not** stop sync: `App.swift` documents that quitting the agent leaves the
  extension running, so the root must not disconnect or remove a domain on termination.

## Open questions

- **Which process owns which loop.** `DeltaLoop` and `ThumbnailService` plausibly belong to the
  extension, and `DomainCoordinator`/`OrphanSweep` to the host app; the store's role split
  (SCR-0001 R4) constrains this and should decide it rather than taste.
- **Whether the reachability gate can be static.** Grepping for `Type(` is what found this, but a
  grep-based gate is defeated by a factory. A test that builds the real root and asserts the
  graph is stronger and needs the root to be constructible without a signed build.
- **How much of this is device-gated.** Domain registration needs the entitlement, so the mount
  itself cannot be asserted in the SPM lane; the graph assembly can.
- Whether SCR-0016's `freeUpSpace` and SCR-0019's pin commands should land before this, so the
  drain is written once against the final `CommandName` set rather than three times.
