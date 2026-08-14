# SCR-0012 — Previews without downloading

**Status:** Triaged · **Surface:** macos · **Pipeline:** native / logic-only · **Priority:** P2
**Brief:** `docs/features-to-triage/consumed/SCR-thumbnails.md`

## Summary

Adopt `NSFileProviderThumbnailing` on the replicated extension and serve every Finder thumbnail
from Drive's `thumbnailLink`, never from local file content. Browsing a cloud-only folder in
icon or gallery view must produce previews and materialize nothing. Thumbnail traffic runs on
its own bounded, low-priority queue with its own disk cache, so visual browsing can never
starve or delay a user-initiated download.

## Context & evidence

**The protocol.** Verified directly in the shipping SDK
(`MacOSX.sdk` 26.5, `FileProvider.framework/Headers/NSFileProviderReplicatedExtension.h:1067`),
which is the authority over any report:

- `@protocol NSFileProviderThumbnailing`, one method:
  `fetchThumbnailsForItemIdentifiers:requestedSize:perThumbnailCompletionHandler:completionHandler:`,
  Swift `fetchThumbnails(for:requestedSize:perThumbnailCompletionHandler:completionHandler:)`,
  returning `NSProgress`. Availability macro `FILEPROVIDER_API_AVAILABILITY_V3_IOS` =
  `API_AVAILABLE(macos(11.0), ios(16.0))` — below our macOS 14 floor, so no `@available` gate.
- `requestedSize` is a single `CGSize` for the whole batch; `itemIdentifiers` is an array.
- Header, verbatim: *"If there is no thumbnail for a given item, the
  `perThumbnailCompletionHandler` should be called with its `imageData` and `error` parameters
  both set to nil."*
- Header, verbatim: *"The system will cache the thumbnail for the item, and the cache will be
  invalidated when `itemVersion.contentVersion` changes."*
- Header: `perThumbnailCompletionHandler` *"may be called from multiple threads concurrently"*;
  `completionHandler` only after all per-thumbnail blocks; on a global error the implementation
  may skip per-item handlers and the `completionHandler` error covers the remainder; if the
  returned `NSProgress` is cancelled the extension completes with `NSUserCancelledError`; the
  system cancels the operation if it *"takes more than a few tens seconds"*.
- **Two limits of that header, recorded so the plan does not over-read it.** (a) The
  execution-time sentence reads verbatim *"…to complete the retrieval of the services exposed on
  the item"* — Apple copy-pasted it from the `NSFileProviderServicing` block directly above, so
  the *"few tens seconds"* number is the only part of it that is about thumbnails at all; treat it
  as an order of magnitude, not a contract. (b) On cancellation the header says only that the
  implementation *"should clean up any held resources"* and call the completion handler with
  `NSUserCancelledError`. It does **not** say per-item handlers must stop. R21's stop-calling
  behaviour is our choice (it keeps the per-item contract in R18 decidable), not a header rule.

**Why remote, not local.** `docs/deep-research/claude-local.md` §3.4: map the protocol onto
Drive's `thumbnailLink` *"rather than downloading and rendering — the per-thumbnail completion
handler is designed for exactly this streaming-batch shape, and rendering locally would force
materialization of dataless files."*

**Cache key and separate rate limiting.** `docs/deep-research/openai-gpt56.md` §1.9: return image
data in a format supported by Image I/O; *"Thumbnails should be disk-cached by
`{fileID, thumbnailVersion, requestedSize}` and rate-limited separately from content transfer."*
Its scheduler table (§ recommended initial scheduler limits) proposes *2 concurrent thumbnail
fetches, low priority* — explicitly tagged `<CONFIDENCE:LOW>` as *"engineering starting points,
not Apple- or Google-published performance targets"*, so treat it as a tunable default.

**Drive fields.** Source: <https://developers.google.com/workspace/drive/api/reference/rest/v3/files>,
fetched first-party 2026-08-15. **This block is not in the deep-research corpus** — the corpus
mentions `thumbnailLink` exactly once (`claude-local.md` §3.4, one clause) and never mentions
`thumbnailVersion` or `hasThumbnail`. R4, R5, R6 and R7 rest entirely on this block, so it was
re-verified against the vendor page rather than the corpus during adversarial review:

- `thumbnailLink` (string, output only) — *"A short-lived link to the file's thumbnail, if
  available. Typically lasts on the order of hours."* *"Only populated when the requesting app
  can access the file's content."* For non-public files it *"must be fetched using a credentialed
  request."*
- `thumbnailVersion` — *"The thumbnail version for use in thumbnail cache invalidation."*
  **Wire type is `string` with `int64` format**, not a JSON number; decode it as `String` and key
  the cache on the string, or a numeric decode fails on the first response.
- `hasThumbnail` (boolean, output only) — *"Whether this file has a thumbnail"*, and it
  *"doesn't indicate whether the requesting app has access to the thumbnail"*; to test access
  *"look for the presence of the thumbnailLink field."*
- The page also warns `thumbnailLink` is *"Not intended for direct usage on web applications"*
  because of CORS. Not binding on a native `URLSession` client; recorded so nobody re-derives it.
- **The page documents no parameter for requesting a thumbnail at a chosen size.** See R3a and
  Open question 6 — this is the one gap in the feature that no source closes.

**Quota context.** `docs/deep-research/SYNTHESIS.md`: 325,000 units/min/user; `files.get` = 5
units, download = 200, `files.list` = 100. Whether a `thumbnailLink` GET is metered at all is
unresolved (Open question 2).

**Design authority.** `DESIGN.md`, verbatim: *"Rate limiting, automatic eviction and offline are
normal operation. Presenting them as errors generates support load for a system working
correctly."* R17 follows directly from that line. **Inference, not a `DESIGN.md` clause:** that a
missing thumbnail is therefore not an error surface, and that a thumbnail gives a Google Doc a
real preview without implying it is an editable offline blob. `DESIGN.md` says nothing about
thumbnails; the Workspace half is our reading of its *"never imply … a Google Doc is a file you
can edit offline"* rule, and nothing in this spec should be planned as if `DESIGN.md` had ruled
on previews.

## Requirements

Each clause is testable. **[L]** = verifiable off-device via `swift test` over `AppCore` fakes
(`docs/TESTING.md` harness map). **[D]** = requires a real domain on a device; delivered as a
tracked on-device check, not a blocker for this spec's logic.

1. The replicated extension conforms to `NSFileProviderThumbnailing` and implements
   `fetchThumbnails(for:requestedSize:perThumbnailCompletionHandler:completionHandler:)`. **[D]**
2. The thumbnail path never reads local item content and never triggers materialization: it must
   not call `fetchContents`, must not open the item's replicated storage URL, and must not
   request a content download for any identifier. **[L]**
3. For each requested identifier the provider resolves the item's cached Drive metadata and uses
   `thumbnailLink` as the only image source. **[L]**
4. Access is decided by presence of `thumbnailLink`, never by `hasThumbnail`. An item whose
   metadata carries `hasThumbnail == true` but no `thumbnailLink` is treated as having no
   thumbnail. **[L]**
5. `thumbnailLink` GETs carry the account's OAuth bearer credential (credentialed request per the
   Drive reference) and are issued only to Google-owned hosts; a redirect to any other host is
   not followed and the item completes as a transient failure. **[L]**
6. A `thumbnailLink` is treated as short-lived and is never persisted as a durable cache key. On
   a 401/403/404 from the link, the provider refreshes the item's metadata (`files.get`, 5 units)
   once and retries the fetch at most once before giving up for that request. **[L]**
7. Every fetched image is written to a disk cache in the shared App Group container, keyed by
   `{driveFileId, thumbnailVersion, requestedSize}`, never inside the File Provider replicated
   storage path. **[L]**
8. A cache hit is served without any network call. **[L]**
9. Response bytes are validated as a decodable image (Image I/O-supported container, verified
   from the leading bytes, not from the declared content type) before being cached or returned;
   a non-image response is a transient failure for that item. **[L]**
10. Image bytes are streamed to the cache file and only the finished thumbnail is held in memory;
    at most `maxInFlightThumbnails` (default 2) response bodies are resident at once. **[L]**
11. A per-item response larger than `maxThumbnailBytes` (default 2 MB) is abandoned mid-stream and
    reported as no thumbnail. **[L]**
12. The disk cache is bounded (default 200 MB) with LRU eviction, and eviction never removes an
    entry with an in-flight reader. **[L]**
13. Thumbnail fetches run on a dedicated queue with `maxInFlightThumbnails` concurrency
    (default 2, `.utility` QoS) that is separate from the content-transfer scheduler and shares no
    concurrency budget, connection pool, or token bucket with it. **[L]**
14. While any user-initiated content download is in flight, the thumbnail queue admits no new
    network request until that download completes or the count of in-flight content transfers
    drops below its own cap. **[L]**
15. An item with no thumbnail available in Drive completes with `perThumbnailCompletionHandler(id,
    nil, nil)` — no substitute image, no placeholder render, no error. **[L]**
16. A transient failure (429, 5xx, offline, timeout, oversize, invalid image, host rejection)
    completes that item with an `NSError`, not with `(nil, nil)`, so the system does not cache a
    negative result. Rationale and residual doubt in Assumption A3 / Open question 3. **[L]**
17. A 429 or `userRateLimitExceeded` applies exponential backoff with jitter to the thumbnail
    queue only, does not pause content transfers, and does not raise a user-visible error state
    (`DESIGN.md`: rate limiting is normal operation). **[L]**
18. `perThumbnailCompletionHandler` is called once and only once per requested identifier, as each
    result lands, before `completionHandler` is called. **[L]**
19. `completionHandler` is called exactly once, after every per-item handler, with `nil` on success
    or an error that applies to the identifiers whose per-item handler was skipped. **[L]**
20. The returned `NSProgress` reports the batch as `totalUnitCount == itemIdentifiers.count`,
    incrementing by one per completed item. **[L]**
21. On `NSProgress.cancel()` the provider cancels every in-flight request for that batch, calls no
    further per-item handlers, and calls `completionHandler` with `NSUserCancelledError`. **[L]**
22. The provider is safe under concurrent per-item completion from multiple threads: the cache,
    the in-flight registry, and the progress counter are synchronised. **[L]**
23. Google Workspace items (`application/vnd.google-apps.*`) follow the same path with no special
    case; no `files.export` call is made from the thumbnail path (`files.export` is capped at
    10 MB and is out of scope here). **[L]**
24. All thumbnail logic lives in `AppCore` behind injected collaborators (Drive client, cache,
    clock, scheduler); the extension-side conformance is a thin adapter with no policy in it. **[L]**

## Acceptance criteria

- **AC1** — Given a folder of dataless items and a fake content-fetcher that records every call,
  a `fetchThumbnails` batch over all of them yields images and the content-fetcher records zero
  calls. (R2)
- **AC2** — Given a fake Drive client returning `hasThumbnail: true, thumbnailLink: nil`, the
  item completes `(nil, nil)` and no HTTP request is made. (R4, R15)
- **AC3** — Two batches for the same `{fileId, thumbnailVersion, requestedSize}` produce one HTTP
  request; changing only `thumbnailVersion` produces a second; changing only `requestedSize`
  produces a second. (R7, R8)
- **AC4** — A link returning 403 triggers exactly one `files.get` refresh and one retry; a second
  403 completes that item with an error and issues no third request. (R6, R16)
- **AC5** — A response whose leading bytes are not a supported image container is not written to
  the cache and completes with an error. (R9)
- **AC6** — With `maxInFlightThumbnails = 2` and a 50-item batch against a blocking transport,
  the transport observes at most 2 concurrent requests. (R13)
- **AC7** — With one simulated user-initiated content download in flight, the thumbnail queue
  issues no new request until it finishes; the download's own scheduler is never blocked by
  thumbnail work. (R14)
- **AC8** — A 429 with `Retry-After` delays the next thumbnail request by at least that interval,
  raises no error state on the error surface, and leaves the content scheduler untouched. (R17)
- **AC9** — For a 10-item batch, exactly 10 per-item callbacks fire, all before a single
  `completionHandler` call. (R18, R19)
- **AC10** — Cancelling the returned `NSProgress` mid-batch stops further per-item callbacks and
  produces exactly one `completionHandler` call carrying `NSUserCancelledError`. (R21)
- **AC11** — A 200-item batch driven from 8 threads with a transport that completes out of order
  produces 200 distinct per-item callbacks, a consistent cache, and `completedUnitCount == 200`.
  (R20, R22)
- **AC12** — A cache seeded past its 200 MB bound evicts least-recently-used entries down to the
  bound and never evicts an entry currently being read. (R12)
- **AC13** — A Google Doc item produces a thumbnail through the same path with zero `files.export`
  calls recorded. (R23)
- **AC14 [D]** — On a real domain, browsing a cloud-only folder in icon view shows previews while
  `brctl`/Finder reports every item still dataless and the account's byte counters show no content
  download. (R1, R2)

## Out of scope

QuickLook preview behaviour and any custom QuickLook extension; Spotlight indexing (SCR-0013);
Finder badges and decorations (SCR-0009); content materialization and `fetchContents`
(SCR-0006); Workspace export (SCR-0011); locally rendering thumbnails from materialized content;
thumbnail prefetching or speculative warming ahead of a system request; any menu-bar UI for
thumbnail state.

## Assumptions

- **A1** — Drive item metadata (including `thumbnailLink`, `thumbnailVersion`, `hasThumbnail`) is
  already in the local store from enumeration (SCR-0005), so the thumbnail path normally makes no
  metadata call. Where a requested identifier has no cached metadata, one `files.get` is issued.
- **A2** — The system's own thumbnail cache invalidates on `itemVersion.contentVersion` (SDK
  header), while Drive's invalidation token is `thumbnailVersion`. Our disk cache keys on
  `thumbnailVersion`; we accept that the system may hold a stale thumbnail until `contentVersion`
  changes, and do not manipulate `contentVersion` to force a refresh (that would trigger content
  re-download).
- **A3** — Reporting an `NSError` rather than `(nil, nil)` for transient failures is the safer
  reading: the header documents `(nil, nil)` as "no thumbnail exists" and documents a system-side
  cache, so using it for a temporary failure risks a blank that persists until content changes.
- **A4** — Concurrency defaults (2 in flight, 2 MB per image, 200 MB cache) are configuration, not
  measured targets, and are settable without a code change.
- **A5** — Thumbnail bytes are non-sensitive relative to the file content already synced; the cache
  inherits the App Group container's protection and gets no extra encryption.

## Open questions

1. Does QuickLook on a dataless item force materialization? Unknown in every source
   (`claude-local.md` §3.4 `<MISSING_DATA>`); if it does, column/gallery browsing downloads
   content regardless of this feature. Measure on a real domain — carried from the brief.
2. Does a `thumbnailLink` GET count against the 325,000 units/min/user quota, or is it unmetered
   `googleusercontent` traffic? Undocumented in the corpus; determines whether R17's backoff needs
   to share a budget with the sync engine.
3. Does the system cache a `(nil, nil)` result, and if so for how long and against what key? The
   header states only that it caches *thumbnails*, invalidated on `contentVersion`.
4. How many distinct `requestedSize` values does Finder actually request across icon, gallery,
   list and column views? Drives cache cardinality and disk-bound sizing.
5. Does Drive populate `thumbnailLink` for every Workspace doc type, or only some? Affects whether
   AC13 holds for Sheets and Slides as well as Docs.

## Risks

- **Negative caching blanks an item.** If Open question 3 resolves badly, a transient failure
  reported as an error could still leave the system holding an empty preview until
  `contentVersion` moves. Mitigation: R16 plus a device check that a recovered network repopulates
  previews without a content change.
- **Expired links produce 403 storms.** `thumbnailLink` lasts hours; a large cold batch after a
  long idle period could turn into one `files.get` per item. Mitigation: R6's single-refresh cap
  plus batching refreshes through the existing metadata path.
- **Thumbnail traffic competes with real work.** A gallery-view scroll over thousands of items is
  a burst the sync engine never asked for. Mitigation: R13, R14, R17 — separate queue, admission
  control, own backoff.
- **Extension memory.** No documented macOS memory limit exists for File Provider extensions
  (`SYNTHESIS.md`, "What nobody knows"), and an unattributable crash is the failure mode.
  Mitigation: R10, R11 — stream to disk, cap in-flight and per-image size.
- **Untrusted bytes decoded in the extension process.** Image data arrives over the network into a
  sandboxed extension. Mitigation: R5 host restriction, R9 magic-byte validation, R11 size cap; we
  hand `NSData` to the system rather than decoding it ourselves.
- **The system may cancel slow batches.** The header warns the system cancels operations taking
  "more than a few tens seconds"; a low concurrency cap over a large batch can hit that.
  Mitigation: R18's streaming per-item completion means partial results still land, and R21
  guarantees a clean cancellation.
