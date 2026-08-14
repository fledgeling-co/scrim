# spec-SCR-0006 — Opening a cloud-only file

**Status:** In Review · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P0
**Brief:** `docs/features-to-triage/consumed/SCR-fetch-contents-materialization.md`
**Mock:** `design/mocks/html/finder-item-states.html` (states row 2, "Downloading — the pie fills")
**Adversarial review:** 2026-08-15 in-family (Claude reviewing Claude), then 2026-08-15
**out-of-family** — grok-4.6 via the Grok CLI, recorded verbatim in
`docs/reviews/review-SCR-0006.md` and dispositioned below. Logged as a substitution, not the
original gate: codex `gpt-5.6-sol` is rate-limited until 2026-08-20, but grok is outside Claude's
family, which is the property the gate was buying. Findings from that review changed clauses 8, 9,
10, 12, 18, Assumption 3 and acceptance 1, 2, 4, 9, 10, and added acceptance 13 and open question 5.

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
- **Three contract terms** (volume placement, version fidelity, non-uniform error semantics) —
  `claude-local.md` §2.1, `SYNTHESIS.md`. **Correction to the brief and to `SYNTHESIS.md`:** both say
  the staging URL must be on "the same volume as `temporaryDirectoryURL()`". The header says
  something stricter and different — "must be a regular file **on the same volume as the
  user-visible URL**. A suitable location can be retrieved using
  `-[NSFileProviderManager temporaryDirectoryURLWithError:]`" (L345–346). `temporaryDirectoryURL()`
  is a *documented-suitable* location, not the normative anchor. Clause 2 uses it because it is the
  only location Apple guarantees satisfies the real contract without the extension resolving the
  user-visible URL itself; the distinction matters because a volume-identity assertion against
  `temporaryDirectoryURL()` is a tautology, not a test (see acceptance 2).
- **SDK-verified on this machine** (Xcode `MacOSX.sdk`, header dated 19 Apr, read 2026-08-15),
  `System/Library/Frameworks/FileProvider.framework/Headers/NSFileProviderReplicatedExtension.h`:
  - "The system clones and unlinks the received `fileContents`. The extension should not mutate the
    corresponding file after calling the completion handler" (L347–350); a crash between completion
    and unlink can strand the staging file and "the extension is then responsible for deleting that
    file" (L351–353).
  - "`requestedVersion` is currently always set to nil" for the non-partial method (**L334**). The
    surrounding wording is weaker than a contract: "Except for the error case, the version of the
    returned item is **assumed** to be identical to what was requested" (L331–332). The system does
    not exercise it today and the header states no consequence for the non-partial path.
  - Concurrency is per-domain and configurable via `NSExtensionFileProviderDownloadPipelineDepth`
    in the extension `Info.plist`, "between 1 and 128, inclusive" (L339–341); "honored starting in
    macOS 11.0 and iOS 16.0" (L236).
  - Error taxonomy verbatim (**L372–395**): `noSuchItem` → system deletes the local copy and
    re-creates via `createItemBasedOnTemplate` with `NSFileProviderCreateItemDeletionConflicted` if
    there are local changes; `NSFileReadNoPermissionError` for no access; `notAuthenticated` /
    `serverUnreachable` present an error and back off "until the next time it is signalled";
    "any other error, including crashes of the extension process, will be considered to be
    transient" **and retried**. Errors must be in `NSCocoaErrorDomain` or
    `NSFileProviderErrorDomain` (L390); anything else must be constructed as `NSCocoaErrorDomain` /
    `NSXPCConnectionReplyInvalid` with `NSUnderlyingErrorKey`.
    **Consequence the brief does not draw:** the taxonomy is closed. Exactly four outcomes are
    *not* retried forever — `noSuchItem`, `NSFileReadNoPermissionError`, `notAuthenticated`,
    `serverUnreachable`. Every other error is a retry loop. Any state this feature wants to surface
    as "we cannot do this" must be expressed as one of those four or it becomes an invisible loop.
  - Cancellation contract (L397–401): on `Progress` cancellation the extension calls the completion
    handler with `(nil, nil, NSUserCancelledError)`.
  - Execution time (L405–411): the system interrupts a fetch that "stops making progress" and calls
    `cancel` on the progress; "the extension is then expected to quickly call the completion
    handler."
  - `NSFileProviderPartialContentFetching` **does exist** at `macos(12.3)`
    (`FILEPROVIDER_API_AVAILABILITY_V4_1`, `NSFileProviderDefines.h` L29; protocol at L1219). This
    resolves the brief's first open question as an availability fact; the scope decision is below.
  - `NSFileProviderItem` (`NSFileProviderItem.h`) has **no `contentVersion` property**. It has
    `itemVersion` (L562), an `NSFileProviderItemVersion` whose `contentVersion` is `NSData` (L103),
    and `documentSize` is an `NSNumber *` (L397). Clause 8 is written against those names.
- **Memory.** No documented macOS memory ceiling for File Provider extensions exists, and no basis
  for asserting its absence — `claude-local.md` §6.3 (`<CONFLICTING_EVIDENCE>`). Design as though one
  exists: `URLSessionDownloadTask` writes to disk, never buffer bodies (§6.3, §5.4). §6.3 also
  carries a `<MISSING_DATA>` marker for throughput, so no number in this spec's memory or
  concurrency budget is measured — every one is a declared starting value.
- **Drive economics.** Download costs 200 quota units against a 325,000 units/min/user ceiling —
  `claude-local.md` §5.3. The backoff formula there is
  `min(((2^n)+random_ms), maximum_backoff)` with `maximum_backoff` "typically 32 or 64 seconds" —
  which is longer than the system's tolerance for a stalled fetch, and is why clause 14 caps
  in-extension retry rather than adopting the client's full ladder.
- **Content version identity is SCR-0005's, not this feature's.** `claude-local.md` §5.4 maps
  `headRevisionId` (or `md5Checksum`) to `contentVersion` and `version` to `metadataVersion`, and
  **SCR-0005 clause 5 settles the order**: "`contentVersion` derives from `md5Checksum` where Drive
  supplies one, else `headRevisionId`; for Workspace-native files, which have neither, from
  `version + modifiedTime`". SCR-0006 reads that derived value out of the metadata store and does
  not restate the rule — an earlier draft of clause 8 named `headRevisionId` alone, which
  contradicted SCR-0005 for every checksummed blob. Note also that §5.4 is a *stored-metadata*
  mapping: an `alt=media` response is a bare byte stream and carries neither field, so no version
  of "the bytes actually downloaded" is observable on this path (clause 8).
- **Workspace-native files are not blobs.** No `md5Checksum` (binary content only) —
  `claude-local.md` §2.4, §5.4. They are SCR-0011's problem, not this one — which means they are
  also not evidence for any decision *inside* this feature — Assumption 3 previously leaned on their
  missing checksum and no longer does.
- **`DESIGN.md`** (repo root): "materialization is the only place the interface is allowed to be
  dramatic" (L14); "The lamp is reserved for materialization" (L62); "Three of the four failure
  classes are not faults. Rate limiting, automatic eviction and offline are normal operation" (L91);
  "Never blame the user; name the fix" (L94).

## Requirements

0. **Testability seam.** The fetch is implemented as a `ContentFetcher` type in the SPM `AppCore`
   library (the only macOS harness `docs/TESTING.md` declares), taking its staging directory, its
   HTTP transport and its recovery-notifier (clause 18) as injected dependencies.
   `ScrimFileProviderExtension` is a thin adapter that
   supplies the real `NSFileProviderManager` directory and the real transport and forwards the
   completion handler. This exists because an app extension cannot be hosted under `swift test` and
   `temporaryDirectoryURL()` requires a registered domain — without the seam, most criteria below
   are assertable only by hand on a device.
1. `ScrimFileProviderExtension` conforms to `NSFileProviderReplicatedExtension` and implements
   `fetchContents(for:version:request:completionHandler:)`, returning an `NSProgress` synchronously
   from the method body — before the transfer completes.
2. The staging file is created inside the directory returned by
   `NSFileProviderManager(for: domain)?.temporaryDirectoryURL()`. `NSTemporaryDirectory()`,
   `FileManager.default.temporaryDirectory` and any App Group container path are prohibited as
   staging locations for this call. The staging filename is
   `fetch-<fileId>-<uuid>.partial` — the `fetch-` prefix is load-bearing for clause 12.
3. If `temporaryDirectoryURL()` throws, the fetch fails with the thrown error: returned unchanged if
   it is already in `NSCocoaErrorDomain` or `NSFileProviderErrorDomain`, otherwise wrapped per the
   last row of clause 9. It is never reclassified as `noSuchItem` and never falls back to another
   directory.
4. The blob is fetched with Drive v3 `files.get` (`alt=media`, `supportsAllDrives=true`) through a
   `URLSessionDownloadTask` writing to disk. No response body is held in memory: the implementation
   uses no `URLSessionDataTask`, no `Data(contentsOf:)` and no accumulating `Data` buffer on this
   path. (`supportsAllDrives` is asserted here without a citation in the corpus — see Assumption 5.)
5. The returned `Progress` has `kind = .file`, `fileOperationKind = .downloading`, and
   `totalUnitCount` set from the item's known Drive `size` before the first byte arrives; where size
   is unknown it is set from `countOfBytesExpectedToReceive` once the response head is received, and
   `-1` in the window before that. `completedUnitCount` tracks bytes written.
6. The returned `Progress` has a cancellation handler that cancels the `URLSessionDownloadTask` and
   calls the completion handler with `(nil, nil, NSUserCancelledError)` — `NSCocoaErrorDomain`,
   code `NSUserCancelledError` — exactly once.
7. The completion handler is called exactly once per invocation on every path — success, error,
   cancellation, and system-initiated `cancel()` after a stall.
8. The `NSFileProviderItem` passed to the completion handler carries an `itemVersion` whose
   `contentVersion` is **the value SCR-0005 clause 5 derives for this item** (`md5Checksum` where
   Drive supplies one, else `headRevisionId`), read from the metadata store record (Assumption 1)
   captured once at the start of the invocation — the same record this spec's clause 5 takes `size`
   from. SCR-0006 does not restate or re-derive that rule. The `alt=media` response is a byte stream and
   carries no version field, so a version *of the bytes actually downloaded* is not obtainable on
   this path: if the blob changed on the server between the record being written and the bytes
   arriving, the returned `contentVersion` is the record's and SCR-0005's next delta tick corrects
   it. Clause 16's length check is the only in-band consistency gate. When `requestedVersion` is
   non-nil and the record's `contentVersion` differs from it, the fetch fails with the clause-9
   version-mismatch row rather than returning mismatched content. `documentSize` is an `NSNumber`
   equal to the byte length of the staged file.
9. Drive/transport failures map to File Provider errors as follows, and no other mapping is used.
   Every returned error is in `NSCocoaErrorDomain` or `NSFileProviderErrorDomain` — no error is
   returned "as-is" from `NSURLErrorDomain`, which the header forbids (L390):

   | Condition | Returned error |
   |---|---|
   | HTTP 404 or 410 on `files.get?alt=media` | `NSFileProviderError.noSuchItem` |
   | HTTP 403, reason `cannotDownloadAbusiveFile` | `NSCocoaErrorDomain` / `NSFileReadNoPermissionError` |
   | HTTP 403 with any other permission reason (not a rate-limit reason) | `NSCocoaErrorDomain` / `NSFileReadNoPermissionError` |
   | HTTP 401 after a refresh attempt fails | `NSFileProviderError.notAuthenticated` |
   | Offline, DNS failure, host unreachable (`NSURLError` connectivity codes) | `NSFileProviderError.serverUnreachable` |
   | Drive MIME type prefixed `application/vnd.google-apps.` | `NSCocoaErrorDomain` / `NSFileReadNoPermissionError`, `NSLocalizedDescriptionKey` naming the browser as the way to open it (clause 15) |
   | HTTP 429, HTTP 403 with a rate-limit reason, HTTP 5xx, truncated transfer, length mismatch | `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid`, `NSUnderlyingErrorKey` set to the source error — the system's transient class, retried |
   | `requestedVersion` non-nil and the record's `contentVersion` differs (clause 8) | `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid`, `NSUnderlyingErrorKey` describing both versions — transient, so the system re-requests once the store has caught up (see Open question 5 for the unbounded case) |
   | Anything else, including an `NSURLError` not in the connectivity set | `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid` with `NSUnderlyingErrorKey` set |

   The version-mismatch row exists because the taxonomy is closed: left to the last row's
   catch-all it is indistinguishable from any other transient failure, and a `requestedVersion`
   Drive can no longer produce would retry forever with nothing in the log naming why.

10. Classification never infers `noSuchItem` from a transport-level failure: only an explicit Drive
    404 or 410 on the media request produces it. A file that is merely *trashed* is not detected on
    this path — `alt=media` is a byte stream with no `trashed` field, and reading it would cost a
    second metadata request per fetch; trashed-state detection is SCR-0005's delta sync, which
    removes the item from the domain before a fetch is issued.
11. The staged file is not mutated, moved or deleted by the extension after the completion handler is
    called with success. On every non-success path — error, cancellation, system `cancel()` — the
    extension deletes its own staging file before calling the completion handler.
12. On `init(domain:)` the extension deletes stranded staging files left by a prior crash: files in
    the domain's temporary directory whose name matches the clause-2 `fetch-` prefix **and on which
    an exclusive `flock` succeeds**. Every in-flight fetch holds an exclusive `flock` on its staging
    file from creation until the completion handler returns, so a live transfer is never deletable
    however long it runs. A modification-date threshold cannot express that: a ≥5 GB fetch
    (acceptance 4) stays in flight for far longer than any age a sweep could safely use, and a
    `URLSessionDownloadTask` writes to its own private location, so the staging path need not be
    touched at all while the transfer runs. A file that cannot be locked is left alone. Nothing
    outside the `fetch-` prefix is touched, so SCR-0007's upload staging and anything the system
    places there are out of range.
13. The extension `Info.plist` sets `NSExtensionFileProviderDownloadPipelineDepth` to `4` (see
    Assumption 4). Concurrent invocations of `fetchContents` are safe: no shared mutable state is
    written without synchronisation, and each invocation stages to a distinct filename per clause 2.
14. In-extension retry is minimal, because the system already retries the transient class itself
    (L387–388) and expects a prompt completion after `cancel` (L405–411). At most **2** retries per
    invocation, with a **total in-extension retry budget of 10 seconds**; the `claude-local.md` §5.3
    ladder's 32–64 s `maximum_backoff` is explicitly not adopted here. On exhausting the budget the
    fetch returns the transient error and lets the system schedule the next attempt.
15. Items whose Drive MIME type has the `application/vnd.google-apps.` prefix are routed to a
    `WorkspaceContentProviding` seam declared by this feature; SCR-0006 ships the seam and a default
    implementation, and SCR-0011 supplies the real one. **The default fails with
    `NSCocoaErrorDomain` / `NSFileReadNoPermissionError`, not a transient error** — the header's
    transient class is retried indefinitely, so a transient default would put every Google Doc in
    Finder into a silent permanent download loop. `NSFileReadNoPermissionError` is one of only four
    outcomes the system presents and stops on; its `NSLocalizedDescriptionKey` names the browser as
    the way to open the file, per `DESIGN.md` L94 ("Never blame the user; name the fix").
    *Interface note:* `WorkspaceContentProviding` is a cross-spec seam — SCR-0011 conforms to it, so
    changing its shape is a change to SCR-0011.
16. Integrity gate: on completion the staged file's byte length is compared against the Drive `size`
    field where present; a mismatch is a transient error per clause 9. Content hashing is not
    performed (see Assumptions).
17. This path logs only through a redacting logger whose record type carries exactly `fileId`, a byte
    count, and the clause-9 error classification. File contents, access tokens and refresh tokens are
    not fields of that type, so they cannot be emitted — the rule is structural rather than a
    prohibition on strings, because "no token ever appears in any log line" is not assertable.
18. `notAuthenticated` and `serverUnreachable` stop the system retrying: it "will present an
    appropriate error message and back off until the next time it is signalled" (**L383–384**; an
    earlier draft cited L378–379, which is the `NSFileReadNoPermissionError` sentence). "Signalled"
    there means the *domain* is signalled through `NSFileProviderManager` —
    `signalErrorResolved(_:)` and/or `signalEnumerator(_:)` — so something must make that call when
    auth or reachability recovers, or the file stays cloud-only until a user re-opens it by hand.
    **Owning and emitting that signal is SCR-0018's**, whose Q3 ("does `signalErrorResolved(_:)`
    alone restart work after `notAuthenticated`…") is explicitly unsettled. SCR-0005 §25 is not that
    signal: it resumes SCR-0005's own poll loop on reachability and re-triggers nothing in this
    path. What SCR-0006 owns is the reporting half: on either error the fetch records the item
    identifier and the clause-9 classification through an injected recovery-notifier seam
    (acceptance 13), so SCR-0018's recovery path has the set to re-signal.

## Acceptance criteria

1. **Device-gated, manual — no harness exists for it.** `docs/TESTING.md` declares Playwright for
   `apps/web` and XCTest over SPM `AppCore` for `apps/macos`; neither hosts Finder, `cat` against a
   registered domain, or a sandboxed third-party app. On a registered domain, opening a cloud-only
   file from Finder, from `cat`, and from a sandboxed app each block until the download completes
   and then return bytes byte-identical to the Drive blob, recorded in the device-test log with the
   file id and a `shasum` of both sides. The blocking itself is the kernel's dataless pause
   (WWDC21 10182), not code this feature writes — but it is still this feature's criterion, because
   a `fetchContents` that never completes or hands back the wrong bytes fails it. The automatable
   half is separate: under `swift test`, `ContentFetcher` driven against a fake transport serving a
   known fixture produces a staged file byte-identical to that fixture.
2. `ContentFetcher` stages into the directory it is injected with and nowhere else. The test injects
   a staging directory **on a different volume from `NSTemporaryDirectory()`** (a disk image mounted
   by the test) and asserts the staged file's parent is exactly that directory and its
   `URLResourceKey.volumeIdentifierKey` equals that directory's — an assertion that fails if the
   implementation stages anywhere else, unlike a comparison against `temporaryDirectoryURL()` itself,
   which is a tautology. A grep gate asserts `NSTemporaryDirectory` and
   `FileManager.default.temporaryDirectory` do not appear in the extension target's sources. Not
   covered by any test here: that `temporaryDirectoryURL()` sits on the same volume as the
   user-visible URL (header L345) is Apple's guarantee, and clause 2 rests on it.
3. `fetchContents` returns a non-nil `Progress` whose `completedUnitCount` has advanced before the
   completion handler is called, observed by KVO in a test with a throttled fake transport.
4. Streaming a ≥5 GB body through `ContentFetcher` — synthesised by the fake transport, so no
   multi-gigabyte fixture is committed — keeps the test process's peak resident footprint no more
   than **64 MB above its pre-fetch baseline**, measured from resident pages (`footprint` /
   `task_info`), not Instruments' allocations view (`claude-local.md` §6.3). Repeating at ≥10 GB
   holds that delta within **±10%**. Both numbers are declared starting values rather than
   measurements — §6.3 carries `<CONFLICTING_EVIDENCE>` for any memory ceiling and `<MISSING_DATA>`
   for throughput — and are to be retuned on first measurement, like the pipeline depth in
   Assumption 4; what the criterion actually pins is that the footprint is flat in file size, which
   is the property clause 4 exists to protect. This runs in the on-demand suite, not the default
   `swift test` gate (`docs/TESTING.md`: e2e/device suites run on demand), and needs ~10 GB free
   disk. It measures the harness process hosting `ContentFetcher`; footprinting the real extension
   process is device-only and is not claimed here.
5. Cancelling the `Progress` cancels the `URLSessionDownloadTask` (`task.state == .canceling` or
   `.completed` with `NSURLErrorCancelled`) and completes with `NSUserCancelledError`; the staged
   partial file is removed.
6. Each row of the clause-9 table has a test driving a stubbed transport and asserting the exact
   returned error domain and code.
7. A transport error (`NSURLErrorTimedOut`, `NSURLErrorNetworkConnectionLost`) never produces
   `noSuchItem`.
8. The completion handler is invoked exactly once under: success, each error row, cancellation, and a
   double-cancel race — asserted with a call counter.
9. On success the returned item's `contentVersion` equals the derived value on the metadata store
   record the invocation captured (clause 8) and `documentSize` equals the staged file's length.
   Mismatch is assertable only through the clause-0 seam, because the system passes
   `requestedVersion == nil` on a device (L334): a test invokes `ContentFetcher` with a non-nil
   `requestedVersion` whose `contentVersion` differs from the record's and asserts the clause-9
   version-mismatch row's exact domain and code, that no item is returned, and that no staged file
   is left behind.
10. Constructing the extension against a staging directory holding three planted files — an
    unlocked `fetch-…​.partial`, a `fetch-…​.partial` the test holds under an exclusive `flock`, and
    an `upload-…` file — removes the first and leaves the other two. Modification dates are
    irrelevant to the outcome and the test plants all three with a current mtime.
11. Concurrent `fetchContents` calls for distinct identifiers complete independently with correct
    bytes and no filename collision, run at the configured pipeline depth.
12. An item with MIME `application/vnd.google-apps.document` reaches the `WorkspaceContentProviding`
    seam and does not issue a `files.get?alt=media` request.
13. A fetch returning `serverUnreachable` or `notAuthenticated` posts exactly one entry — the item
    identifier and the clause-9 classification — to the injected recovery-notifier seam (clause 18);
    a fetch returning any other error, or succeeding, posts none.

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
3. `md5Checksum` verification is **off** by default: verifying costs a second full pass over a
   multi-gigabyte file for an integrity property TLS already provides, and length checking
   (clause 16) is the shipped gate. The earlier rationale also argued that the checksum is absent
   for the file class most likely to be corrupted by our own code path (Workspace docs) — that
   argument is struck. Workspace-native items never reach this fetch path at all (clause 15 routes
   them to `WorkspaceContentProviding` before a byte is requested), so their missing checksum is
   not evidence about the binary path, exactly as the Context section says. Nothing testable is
   lost: the cost argument carries the default on its own.
4. `NSExtensionFileProviderDownloadPipelineDepth` ships at 4 — inside the 1–128 legal range, matched
   to the 4–8 concurrency band the research recommends for Drive work (`claude-local.md` §2.2), and
   cheap to retune since it is a plist value.
5. Drive `files.get?alt=media` streams a complete body for binary files without additional consent
   parameters for the files a normal user owns or has been shared.
6. The macOS deployment target for the extension is macOS 14, per the project's stated floor.

## Decisions (formerly open questions)

Settled 2026-08-15 (`docs/reviews/decisions-SCR-0006.md`). **Four of the five were the wrong
question**, and the pass answered the right one instead — the pattern is worth noticing, because
each of them had been left open on the grounds that a measurement was missing when no measurement
could have changed the architecture.

- **Partial / incremental content fetching.** **Do not implement
  `NSFileProviderPartialContentFetching` or `NSFileProviderIncrementalContentFetching`; both stay out
  of scope, and no `Range` header goes on this path.** The question asked which Drive MIME types are
  read partially and whether `alt=media` honours `Range` well enough for Apple's alignment contract.
  The question that decides the architecture is whether `fetchContents` needs either optional
  protocol to ship. It does not. **Cost if wrong:** a large file that a reader touches at one offset
  is fetched whole — a bandwidth cost, not a correctness one, and reversible behind the same seam.
- **`md5Checksum` verification stays off.** Assumption 3 is the decision, not a default waiting on
  telemetry that nobody scheduled. No streaming hash on this path; clause 16's length check remains
  the only in-band consistency gate. `fetchContents` does not need a content hash to be correct —
  the system already re-fetches on a `contentVersion` change, which is the mechanism that catches a
  stale or truncated copy.
- **`NSExtensionFileProviderDownloadPipelineDepth` ships at 4.** Not a starting guess pending a
  sustained-throughput benchmark: the benchmark cannot change the architecture, and this is the same
  "do not block on an unmeasurable default" settlement SCR-0012 used for its scheduler.
- **QuickLook on a dataless item.** Do not block. Already settled by SCR-0012 on the same day; this
  spec's copy of the question is a leftover. A QuickLook-driven fetch storm would not require a
  different `fetchContents`.
- **The version-mismatch outcome.** Keep clause 9's row as written —
  `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid` with both versions under
  `NSUnderlyingErrorKey`, treated as transient. The question treated the four non-retry outcomes as a
  closed menu and asked which misdescription to pick for a version Drive can never produce; this
  feature needs no terminal mapping for a version the system never asks for.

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
   partial-fetch wording). Because the system currently passes `requestedVersion == nil` (**L334**),
   this fault will not surface in testing and will surface if Apple starts populating it. Clause 9's
   version-mismatch row and acceptance 9 make the classification explicit and assertable at the
   clause-0 seam instead of leaving it to the catch-all; Open question 5 records what is unsettled.
5. **Quota exhaustion under materialization storms.** Downloads cost 200 units each against
   325,000/min/user (`claude-local.md` §5.3); a folder opened in column view can issue many. Depth
   capping (clause 13) bounds it but does not price it.
6. **Held-open completion handler.** The system interrupts a fetch that stops making progress and
   calls `cancel` on the progress, expecting a prompt completion (`NSFileProviderReplicatedExtension.h`
   L405–411). An unbounded internal retry loop violates that; clause 14 bounds it.

## Progress — built 2026-08-15

**Status:** In Review · branch `scr-0006-fetch` · gate green
(`pnpm install --frozen-lockfile` + `turbo run typecheck build --force`, 0 cached of 5;
`swift build` + `swift test` → **Executed 421 tests, with 20 tests skipped and 0 failures**,
against a `main` baseline of 375 / 16 / 0 — 46 tests added, none removed or weakened, and the four
new skips are the device/on-demand lane below).

### Where it lives

| Layer | Files |
|---|---|
| Classification | `apps/macos/Sources/AppCore/Fetch/FetchErrorClassifier.swift` — the clause-9 table as a pure function over `FetchCondition` |
| Staging | `Fetch/StagingLocation.swift` (the `fetch-` prefix, the `flock`), `Fetch/StagingSweeper.swift` (clause 12) |
| Progress | `Fetch/FetchProgress.swift` |
| Transport | `Fetch/ContentDownloading.swift` — the streaming seam plus `URLSessionContentDownloader` |
| Orchestration | `Fetch/ContentFetcher.swift` |
| Seams | `Fetch/WorkspaceContentProviding.swift` (SCR-0011 clause 9 implements it), `Fetch/FetchRecoveryNotifying.swift` (SCR-0018 consumes it), `Fetch/FetchLog.swift` |
| Extension | `Sources/FileProviderExtension/FileProviderExtension.swift` — `fetchContents` and the construction-time sweep |
| Plist | `apps/macos/Signing/Info-Extension.plist` — `NSExtensionFileProviderDownloadPipelineDepth` = 4 |

**No SCR-0001 migration was needed.** Every column this feature reads — `content_version`,
`remote_size`, `mime_type`, `is_workspace_doc`, `resource_key`, `drive_id` — is already in the head
schema, shipped with SCR-0005; `contentVersion` is read from the row and not re-derived (clause 8).

### Acceptance criteria

| AC | State | Where |
|---|---|---|
| 1 Finder / `cat` / sandboxed app | **partial — device** | the automatable half is `ContentFetcherTests.testTheStagedFileIsByteIdenticalToWhatTheTransportServed`; the three-reader half needs a registered domain and is skipped with its reason in `FetchDeviceLaneTests` |
| 2 stages into the injected directory only | met | `StagingTests` mounts a RAM disk and compares `st_dev`, so the assertion is about a volume rather than a path; the grep gate is `FetchSourceScanTests`. Skips with a named reason if `diskutil` refuses |
| 3 progress advances before completion | met | `ContentFetcherTests` — KVO's **intermediate** counts, see the note below |
| 4 ≥5 GB footprint flat | **partial — on demand** | `FetchDeviceLaneTests`, `SCRIM_FETCH_MEMORY=1`; needs ~16 GB free disk. The structural half (nothing on the path can buffer) runs in the default gate |
| 5 cancel cancels and cleans up | met | `ContentFetcherTests.testCancellingTheProgressCancelsTheTransferAndRemovesThePartialFile` |
| 6 every clause-9 row | met | `FetchErrorClassifierTests` — 16 rows, exact domain and code each |
| 7 no transport error yields `noSuchItem` | met | `FetchErrorClassifierTests` — every status 100–599 except 404/410, plus 6 transport errors, with a positive control that 404/410 still reach it |
| 8 exactly one completion, incl. double cancel | met | `ContentFetcherTests` — 8 concurrent `cancel()` calls, plus the error rows |
| 9 version fidelity and mismatch | met | `ContentFetcherTests` — the matching case fetches, the mismatching one returns no item, leaves no staged file, and issues no request |
| 10 construction sweeps only unlocked staging | met | `ExtensionFetchWiringTests` — through the principal class, with all three files planted at a current mtime |
| 11 concurrent fetches | **partial** | independence and filename distinctness are met (`ContentFetcherTests`, 8 in parallel); "at the configured pipeline depth" is device-gated — nothing here hosts an extension. The plist value is asserted |
| 12 Workspace-native reaches the seam | met | `ContentFetcherTests` — and the transport recorded zero requests |
| 13 recovery notifier | met | `ContentFetcherTests` — 6 outcomes, exactly one entry for the two that stop the system and none for the other four |

### Decisions taken during the build

- **A missing store row is transient, not `noSuchItem`.** Clause 10 only names the transport case,
  but the same reasoning covers an identifier we cannot resolve: SCR-0005's delta removes an item
  from the domain before a fetch is issued, so a missing row means the delta has not caught up —
  and `noSuchItem` on that race deletes the local copy of a file that still exists.
- **A 403 with no recognised reason is `NSFileReadNoPermissionError`.** The table names exactly two
  403 outcomes; routing the remainder to the transient catch-all instead would put the file into a
  permanent invisible retry loop, which is the failure mode clause 15 exists to avoid. Drive's
  enumeration classifier (`DriveErrorClassifier`) takes the opposite default on purpose — there,
  transient means "retry and touch nothing", which is the safe direction for a page token.
- **The connectivity set is narrow.** `serverUnreachable` stops the system until the domain is
  signalled, so only genuine "the network is not there" codes are in it. `NSURLErrorTimedOut` and
  `NSURLErrorNetworkConnectionLost` are transient and retried.
- **The transport seam is new, not `HTTPPerforming`.** That protocol returns `Data`, which clause 4
  forbids. `ContentDownloading` streams to disk; the only bytes it ever returns are a bounded
  8 KiB prefix of a *failing* response, which is what lets the classifier read Drive's `reason`.
- **Progress is created with an explicit `nil` parent.** `Progress()` adopts whatever is current on
  the calling thread, and a fetch parented to an unrelated operation reports its bytes into
  someone else's total.
- **The interactive-fetch count ships now**, as `ContentFetcher.interactiveFetchesInFlight`, even
  though SCR-0012 is not merged: a count that does not exist is a thumbnail scheduler that never
  yields. SCR-0012's `InteractiveFetchCounting` conforms to this property; that protocol is its
  file, not this one's.

### One gate that was nearly vacuous

Acceptance 3's obvious form — read `completedUnitCount` inside the completion handler — **passes
with the byte callback disconnected**, because the success path sets the final count on its way
out. Measured by mutation, 2026-08-15: with `advance(toBytesWritten:)` removed, the completion-time
reading was still the full 4,096. The assertion that actually fails is the one over the
intermediate counts KVO saw during the transfer, and that is what the test asserts.
