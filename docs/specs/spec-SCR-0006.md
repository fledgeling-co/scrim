# spec-SCR-0006 — Opening a cloud-only file

**Status:** Triaged · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P0
**Brief:** `docs/features-to-triage/consumed/SCR-fetch-contents-materialization.md`
**Mock:** `design/mocks/html/finder-item-states.html` (states row 2, "Downloading — the pie fills")

## Summary

Implement `fetchContents(for:version:request:completionHandler:)` on the replicated extension so
that a read of a dataless file pauses in the kernel, streams the Drive blob to a staging file on the
provider's own temporary volume, and resumes with the correct bytes. The returned `NSProgress` is
wired to the `URLSessionDownloadTask` so Finder's pie fills rather than spins, and cancelling in
Finder cancels the HTTP request. Error classification is part of the deliverable, not a detail:
`noSuchItem` makes the system delete the local copy, so misclassifying a transient failure destroys
data.

## Context & evidence

- **The kernel does the pausing.** "Dataless objects are fully transparent to processes who happen
  upon them unprepared. Reads trigger downloads, and files lose their dataless property before the
  reads are allowed to resume" — WWDC21 10182, quoted in `deep-research/claude-local.md` §2.1.
- **The pie is free; the movement is not.** The cloud glyph is replaced by a progress indicator
  purely because `fetchContents` has not called its completion handler; it only advances if a live
  `Progress` is returned — `claude-local.md` §3.1, `SYNTHESIS.md` "Facts to design against".
- **Three contract terms** (same volume as `temporaryDirectoryURL()`, version fidelity, non-uniform
  error semantics) — `claude-local.md` §2.1, `SYNTHESIS.md`.
- **SDK-verified on this machine**, `MacOSX.sdk/System/Library/Frameworks/FileProvider.framework/Headers/NSFileProviderReplicatedExtension.h`:
  - "The system clones and unlinks the received `fileContents`. The extension should not mutate the
    corresponding file after calling the completion handler" (L345–348); a crash between completion
    and unlink can strand the staging file and "the extension is then responsible for deleting that
    file" (L350–354).
  - "`requestedVersion` is currently always set to nil" for the non-partial method (L332). The
    version-match contract still binds; the system simply does not exercise it today.
  - Concurrency is per-domain and configurable via `NSExtensionFileProviderDownloadPipelineDepth`
    in the extension `Info.plist`, "between 1 and 128, inclusive" (L336–341); honoured since
    macOS 11.0 (L236).
  - Error taxonomy verbatim (L374–395): `noSuchItem` → system deletes the local copy and re-creates
    via `createItemBasedOnTemplate` with `NSFileProviderCreateItemDeletionConflicted` if there are
    local changes; `NSFileReadNoPermissionError` for no access; `notAuthenticated` /
    `serverUnreachable` present an error and back off until re-signalled; "any other error,
    including crashes of the extension process, will be considered to be transient". Errors must be
    in `NSCocoaErrorDomain` or `NSFileProviderErrorDomain`; anything else is wrapped as
    `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid` with `NSUnderlyingErrorKey`.
  - Cancellation contract (L397–403): on `Progress` cancellation the extension calls the completion
    handler with `(nil, nil, NSUserCancelledError)`.
  - `NSFileProviderPartialContentFetching` **does exist** at `macos(12.3)`
    (`FILEPROVIDER_API_AVAILABILITY_V4_1`, `NSFileProviderDefines.h` L29; protocol at L1219). This
    resolves the brief's first open question as an availability fact; the scope decision is below.
- **Memory.** No documented macOS memory ceiling for File Provider extensions exists, and no basis
  for asserting its absence — `claude-local.md` §6.3 (`<CONFLICTING_EVIDENCE>`). Design as though one
  exists: `URLSessionDownloadTask` writes to disk, never buffer bodies (§6.3, §5.4).
- **Drive economics.** Download costs 200 quota units against a 325,000 units/min/user ceiling —
  `claude-local.md` §5.3.
- **Workspace-native files are not blobs.** No `md5Checksum` (binary content only) —
  `claude-local.md` §2.4, §5.4. They are SCR-0011's problem, not this one.
- **DESIGN.md:** materialization is the one moment the interface may be dramatic; the lamp accent is
  reserved for it. Failure copy says what the system did and never blames the user; rate limiting and
  offline are normal operation, not faults.

## Requirements

1. `ScrimFileProviderExtension` conforms to `NSFileProviderReplicatedExtension` and implements
   `fetchContents(for:version:request:completionHandler:)`, returning an `NSProgress` synchronously
   from the method body — before the transfer completes.
2. The staging file is created inside the directory returned by
   `NSFileProviderManager(for: domain)?.temporaryDirectoryURL()`. `NSTemporaryDirectory()`,
   `FileManager.default.temporaryDirectory` and any App Group container path are prohibited as
   staging locations for this call.
3. If `temporaryDirectoryURL()` throws, the fetch fails with the thrown error mapped per clause 9
   rather than falling back to another directory.
4. The blob is fetched with Drive v3 `files.get` (`alt=media`, `supportsAllDrives=true`) through a
   `URLSessionDownloadTask`. No response body is held in memory; resident memory during a fetch does
   not scale with file size.
5. The returned `Progress` has `kind = .file`, `fileOperationKind = .downloading`, and
   `totalUnitCount` set from the item's known Drive `size` before the first byte arrives; where size
   is unknown it is set from `countOfBytesExpectedToReceive` once the response head is received.
   `completedUnitCount` tracks bytes written.
6. The returned `Progress` has a cancellation handler that cancels the `URLSessionDownloadTask` and
   calls the completion handler with `(nil, nil, NSUserCancelledError)` exactly once.
7. The completion handler is called exactly once per invocation on every path — success, error,
   cancellation, and system-initiated `cancel()` after a stall.
8. The `NSFileProviderItem` passed to the completion handler carries a `contentVersion` equal to the
   requested version when `requestedVersion` is non-nil, and to the version actually downloaded when
   it is nil. The item's `documentSize` equals the byte length of the staged file.
9. Drive/transport failures map to File Provider errors as follows, and no other mapping is used:

   | Condition | Returned error |
   |---|---|
   | HTTP 404, or `files.get` reports the file trashed/removed | `NSFileProviderError.noSuchItem` |
   | HTTP 403 with a permission reason (not a rate-limit reason) | `NSCocoaErrorDomain` / `NSFileReadNoPermissionError` |
   | HTTP 401 after a refresh attempt fails | `NSFileProviderError.notAuthenticated` |
   | Offline, DNS failure, host unreachable (`NSURLError` connectivity codes) | `NSFileProviderError.serverUnreachable` |
   | HTTP 429, HTTP 403 with a rate-limit reason, HTTP 5xx, truncated transfer, checksum/length mismatch | a transient error — returned as-is for system retry |
   | Anything not representable in the two permitted domains | `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid` with `NSUnderlyingErrorKey` set |

10. Classification never infers `noSuchItem` from a transport-level failure: only an explicit Drive
    404 or a trashed/removed reading of the file resource produces it.
11. The staged file is not mutated, moved or deleted by the extension after the completion handler is
    called with success.
12. On `init(domain:)` the extension deletes any stranded staging file left in its temporary
    directory by a prior crash, before serving requests.
13. The extension `Info.plist` sets `NSExtensionFileProviderDownloadPipelineDepth`. Concurrent
    invocations of `fetchContents` are safe: no shared mutable state is written without
    synchronisation, and each invocation stages to a distinct filename.
14. A retry inside the extension for a transient Drive failure uses the exponential-backoff formula
    already specified for the Drive client (`claude-local.md` §5.3) and is bounded, so a stalled fetch
    surfaces as an error rather than holding the completion handler open indefinitely.
15. Items whose Drive MIME type has the `application/vnd.google-apps.` prefix are routed to a
    `WorkspaceContentProviding` seam declared by this feature; SCR-0006 ships the seam and a default
    implementation that fails with a transient error, and SCR-0011 supplies the real one.
16. Integrity gate: on completion the staged file's byte length is compared against the Drive `size`
    field where present; a mismatch is a transient error per clause 9. Content hashing is not
    performed (see Assumptions).
17. No file contents, access tokens or refresh tokens appear in any log line emitted by this path;
    log records carry `fileId`, byte counts, and the error classification only.

## Acceptance criteria

1. Opening a cloud-only file from Finder, `cat`, and a sandboxed app each block until the download
   completes and then return bytes byte-identical to the Drive blob.
2. A unit test asserts the staging URL's volume identifier (`URLResourceKey.volumeIdentifierKey`)
   equals that of `temporaryDirectoryURL()`; a grep gate asserts `NSTemporaryDirectory` and
   `FileManager.default.temporaryDirectory` do not appear in the extension target's sources.
3. `fetchContents` returns a non-nil `Progress` whose `completedUnitCount` has advanced before the
   completion handler is called, observed by KVO in a test with a throttled fake transport.
4. Materializing a ≥5 GB fixture keeps the extension's peak resident footprint under a fixed ceiling
   asserted by the test (measured with `footprint`, not Instruments allocations — `claude-local.md`
   §6.3), and that ceiling does not change when the fixture doubles in size.
5. Cancelling the `Progress` cancels the `URLSessionDownloadTask` (`task.state == .canceling` or
   `.completed` with `NSURLErrorCancelled`) and completes with `NSUserCancelledError`; the staged
   partial file is removed.
6. Each row of the clause-9 table has a test driving a stubbed transport and asserting the exact
   returned error domain and code.
7. A transport error (`NSURLErrorTimedOut`, `NSURLErrorNetworkConnectionLost`) never produces
   `noSuchItem`.
8. The completion handler is invoked exactly once under: success, each error row, cancellation, and a
   double-cancel race — asserted with a call counter.
9. The item returned on success has `contentVersion` equal to the requested version when one was
   supplied, and `documentSize` equal to the staged file's length.
10. With a stranded file planted in the temporary directory, constructing the extension removes it.
11. Concurrent `fetchContents` calls for distinct identifiers complete independently with correct
    bytes and no filename collision, run at the configured pipeline depth.
12. An item with MIME `application/vnd.google-apps.document` reaches the `WorkspaceContentProviding`
    seam and does not issue a `files.get?alt=media` request.

## Out of scope

- `NSFileProviderPartialContentFetching` and `NSFileProviderIncrementalContentFetching` — deferred
  (see Open questions); the system falls back to `fetchContents` when they are not implemented
  (`NSFileProviderReplicatedExtension.h` L1222–1223).
- Workspace-native export, stub authoring and the 10 MB export cap — SCR-0011.
- Recursive offline pinning, `contentPolicy` and `requestDownloadForItem` — SCR-0015 / SCR-0016.
- Eviction and Free Up Space — SCR-0016.
- Upload paths (`createItemBasedOnTemplate`, `modifyItem`) — SCR-0007.
- Menu bar aggregate progress via `globalProgress(for:)` — SCR-0008.
- Custom badges and decorations — SCR-0009. The downloading pie is drawn by macOS.
- Thumbnails and QuickLook — SCR-0012.
- `NSFileProviderExtensionNonMaterializingProcessNames` gating.

## Assumptions

1. The item metadata store (SCR-0001) already holds `fileId`, `size`, `mimeType` and the version
   fields needed to build the returned `NSFileProviderItem`; SCR-0006 reads it and does not define it.
2. An authenticated Drive HTTP client with token refresh and backoff (SCR-0002/SCR-0005) is available
   to the extension process; SCR-0006 consumes it.
3. `md5Checksum` verification is **off** by default. Verifying costs a second full pass over a
   multi-gigabyte file for an integrity property TLS already provides, and the checksum is absent for
   the file class most likely to be corrupted by our own code path (Workspace docs —
   `claude-local.md` §2.4). Length checking (clause 16) is the shipped gate.
4. `NSExtensionFileProviderDownloadPipelineDepth` ships at 4 — inside the 1–128 legal range, matched
   to the 4–8 concurrency band the research recommends for Drive work (`claude-local.md` §2.2), and
   cheap to retune since it is a plist value.
5. Drive `files.get?alt=media` streams a complete body for binary files without additional consent
   parameters for the files a normal user owns or has been shared.
6. The macOS deployment target for the extension is macOS 14, per the project's stated floor.

## Open questions

1. **Partial content fetching.** The protocol exists at `macos(12.3)`, but it only pays off when the
   consumer issues POSIX reads for part of a file — cloning or reading through file coordination
   requests the whole file (`openai-gpt56.md` §"Fetch partial blob"). Which MIME types in a real Drive
   corpus are actually read partially, and does Drive's `alt=media` honour HTTP `Range` reliably
   enough to satisfy the alignment contract? Needs the corpus audit before it is worth building.
2. **Checksum verification.** Assumption 3 is a default, not a measurement. If field telemetry shows
   corrupted materializations, revisit — including the option of a streaming hash computed during the
   download rather than a second pass.
3. **Pipeline depth.** No public benchmark exists for sustained `fetchContents` throughput
   (`claude-local.md` §6.3 `<MISSING_DATA>`). 4 is a starting value to be measured against the
   325,000 units/min/user ceiling on a real account.
4. **QuickLook.** Whether a Space-bar preview forces materialization is unresolved
   (`SYNTHESIS.md` "What nobody knows"). If it does, column-view browsing silently drives this code
   path at volume; the finding belongs to SCR-0012 but changes this feature's load profile.

## Risks

1. **Same-volume trap.** `NSTemporaryDirectory()` works on a single-volume Mac and fails on an
   external-volume domain (`claude-local.md` §2.1) — a bug that passes every developer machine.
   Mitigated by clause 2 plus the grep gate in acceptance 2.
2. **`noSuchItem` is destructive.** It makes the system delete the local copy
   (`NSFileProviderReplicatedExtension.h` L374–380). A too-eager mapping of a 404-shaped proxy error
   or an offline failure to `noSuchItem` deletes user data. Clause 10 and acceptance 7 are the guard.
3. **Unattributable extension crash.** With no documented macOS memory ceiling and no way to assert
   its absence (`claude-local.md` §6.3), a buffered body on a large file fails as a crash with no
   diagnosis. Clause 4 and acceptance 4 are the guard.
4. **Version mismatch loops.** Returning content whose `contentVersion` does not match makes the
   reading application fail with `ESTALE` and retry (`NSFileProviderReplicatedExtension.h` L1301–1307,
   partial-fetch wording). Because the system currently passes `requestedVersion == nil` (L332), this
   fault will not surface in testing and will surface if Apple starts populating it.
5. **Quota exhaustion under materialization storms.** Downloads cost 200 units each against
   325,000/min/user (`claude-local.md` §5.3); a folder opened in column view can issue many. Depth
   capping (clause 13) bounds it but does not price it.
6. **Held-open completion handler.** The system interrupts a fetch that stops making progress and
   calls `cancel` on the progress, expecting a prompt completion (`NSFileProviderReplicatedExtension.h`
   L405–411). An unbounded internal retry loop violates that; clause 14 bounds it.
