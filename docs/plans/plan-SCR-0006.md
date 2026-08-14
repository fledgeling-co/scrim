# plan-SCR-0006 — Opening a cloud-only file

**Spec:** `docs/specs/spec-SCR-0006.md` · **Surface:** macos · **Mocks:** `finder-item-states.html`
**Depends on:** SCR-0005 (enumeration — you cannot fetch an item nobody has listed), SCR-0004
(domain), SCR-0001 (store), SCR-0002 (token)

## Shape

The spec has already done the hard structural work in its clause 0: the fetch is a `ContentFetcher`
in `AppCore` taking its staging directory, transport and recovery-notifier injected, with the
extension as a thin adapter. That seam is the plan's spine, because an app extension cannot be hosted
under `swift test` and `temporaryDirectoryURL()` needs a registered domain — without it almost every
criterion here is device-only.

Two things follow, and they are the whole design:

1. **Error classification is the deliverable, not a detail.** `noSuchItem` makes the system **delete
   the local copy**, so misclassifying a transient failure destroys data. The classifier is therefore
   a pure function over `(HTTP status, Drive error body, transport error)` with an exhaustive table
   test, not a chain of `if` statements at the call site.
2. **Nothing is held in memory.** `URLSessionDownloadTask` writing to disk, no `URLSessionDataTask`,
   no `Data(contentsOf:)`, no accumulating buffer. A 5 GB file must cost the same resident memory as
   a 5 MB one, and the extension has no documented memory ceiling to discover it against.

## Files

**Add — `Sources/AppCore/Fetch/`**

| File | Holds |
|---|---|
| `ContentFetcher.swift` | the clause 0 seam: staging dir, transport and notifier injected; returns `Progress` synchronously before the transfer completes |
| `StagingLocation.swift` | `fetch-<fileId>-<uuid>.partial` inside the injected directory; the `fetch-` prefix is load-bearing for clause 12's sweep, so it is a constant here and referenced from the sweep rather than retyped |
| `FetchErrorClassifier.swift` | the pure `(status, body, transportError) -> NSError` table. Domains restricted to `NSCocoaErrorDomain` / `NSFileProviderErrorDomain`; anything else wrapped as `NSXPCConnectionReplyInvalid` with the original under `NSUnderlyingErrorKey` |
| `FetchProgress.swift` | `kind = .file`, `fileOperationKind = .downloading`, `totalUnitCount` from Drive `size` where known, `countOfBytesExpectedToReceive` once the head lands, `-1` in the window before; cancellation handler cancels the task |
| `StagingSweeper.swift` | clause 12's orphan sweep over `fetch-*.partial` |
| `WorkspaceContentProviding.swift` | the protocol clause 15 reserves. **SCR-0011 clause 9 is the real implementation** — it returns the local stub, no network, completion called before return, and an already-finished `Progress`. This file owns only the seam and a no-op double |

**Change:** `Sources/FileProviderExtension/` gains the adapter; `docs/TESTING.md` gains the fetch row.

## Prerequisites

Same schema contract as SCR-0005 — see `docs/specs/spec-SCR-0001.md`'s consolidated table. This item
specifically needs `contentVersion` to be **the value SCR-0005 clause 5 derived and stored**, read
rather than re-derived (clause 8). SCR-0007's review found that spec inverting the same derivation,
and SCR-0017 carries the consequence as its blocker B1: two different orders emit different `NSData`,
so a `baseVersion` minted by the enumerator and one minted here stop being comparable and conflicts
get reported on files that never diverged.

## Order

1. `FetchErrorClassifier` and its table test — **first**, because it is the part that can destroy
   data and everything else is plumbing around it.
2. `StagingLocation` + `StagingSweeper`.
3. `FetchProgress`.
4. `ContentFetcher` against a recording transport.
5. The extension adapter and the `WorkspaceContentProviding` seam.

## Tests (`Tests/AppCoreTests/Fetch/`)

- **The classifier table is the centrepiece.** Every row asserts the resulting domain and code, and
  the table asserts **`noSuchItem` is produced by nothing except a Drive 404 whose body names the
  file as missing** — a transient network failure, a 403, a 429, a 5xx and a dropped connection each
  produce a retryable error and specifically **not** `noSuchItem`. This is the assertion that stops a
  flaky network deleting a user's file.
- **Memory** is asserted structurally rather than by measurement: a source scan proving no
  `URLSessionDataTask`, no `Data(contentsOf:)` and no `Data` accumulation on this path, with a
  positive control that the scan found the fetch file at all. A byte-count assertion would pass on an
  implementation that buffers.
- **Progress** — `totalUnitCount` is `-1` before the head, the Drive size after it where known, and
  `completedUnitCount` tracks written bytes; cancelling the `Progress` cancels the task and the
  completion handler is called exactly once.
- **Staging** — the file lands in the injected directory and nowhere else; a thrown
  `temporaryDirectoryURL()` surfaces unchanged rather than being reclassified or falling back to
  another directory (clause 3); the sweeper removes `fetch-*.partial` and leaves everything else.

## Boundaries stubbed, and why

| Boundary | Protocol | Unverified until |
|---|---|---|
| `temporaryDirectoryURL()` | injected directory | a registered domain (SCR-0004) |
| Drive HTTP | the injected transport | a real account |
| Finder's progress pie | — | device; the spec's own claim is that the pie is a consequence of the fetch being open, not of any property we set |
| Kernel read-pause on a dataless file | — | device |

## Carried decisions

The pie is drawn because `fetchContents` is open, not because of `isDownloaded` / `isDownloading` —
those are ignored on a replicated extension (`NSFileProviderItem.h`), which SCR-0009, SCR-0012 and
SCR-0013 each had to be corrected for. Do not set them expecting an effect.
