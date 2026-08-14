# SCR-0012 — Previews without downloading

**Status:** Triaged · **Surface:** macos · **Pipeline:** native / logic-only · **Priority:** P2
**Brief:** `docs/features-to-triage/consumed/SCR-thumbnails.md`

> **Adversarial review, 2026-08-15 — in-family (logged downgrade).** This spec was refuted by a
> Claude reviewer, the same model family that wrote it, because the out-of-family lane
> (`codex gpt-5.6-sol`) is rate-limited until 2026-08-20. An in-family review shares the writer's
> blind spots by construction: treat the clauses it left standing as less checked than the ones it
> changed, and re-run out-of-family before this ships if the lane returns first. Findings applied
> in place. **Three source claims were re-verified first-party during the review** — the SDK header
> at `NSFileProviderReplicatedExtension.h:1067` (confirmed, SDK 26.5), the Drive `files` field
> semantics (confirmed against the vendor page; the whole block turned out to have no corpus
> backing), and the quota figures against `SYNTHESIS.md` (confirmed). **One open decision is left
> for a human: the R14 trade-off** (see "Where this spec goes beyond the brief").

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

**[L]** = verifiable off-device via `swift test` over `AppCore` fakes (`docs/TESTING.md` harness
map). **[D]** = requires a real domain on a device; delivered as a tracked on-device check, not a
blocker for this spec's logic. **[B]** = build-time, asserted by the compiler or a structural
check rather than a runtime test.

Every clause below is written so that a single named observation decides it, and every clause
carries an acceptance criterion. Where a property is real but not decidable at the `AppCore`
seam — process memory, the URLSession connection pool, on-disk datalessness — the clause names
the proxy that is decidable and the tier that observes it, rather than asserting the
undecidable form.

1. The replicated extension declares conformance to `NSFileProviderThumbnailing` and implements
   `fetchThumbnails(for:requestedSize:perThumbnailCompletionHandler:completionHandler:)`, with no
   `@available` gate (the availability macro is `macos(11.0)`, below the project's macOS 14
   deployment target in `apps/macos/project.yml`). **[B]** + on-device behaviour in AC14. **[D]**
2. The thumbnail path never triggers materialization. Decidable form: over the batch, the injected
   content collaborator records zero calls — no `fetchContents`, no content-download request, no
   read of any item's replicated-storage URL — where that collaborator is the *only* route from
   `AppCore` to item content. **[L]** That the on-disk items stay dataless is the [D] half (AC14).
3. For each requested identifier the provider reads the item's store row (SCR-0001 / SCR-0005).
   `thumbnailLink` is the only image source. **A missing `thumbnailLink` on an existing row means
   *unknown*, not "no thumbnail"**: the provider issues exactly one `files.get`
   (`supportsAllDrives=true`, `fields` limited to `thumbnailLink,thumbnailVersion,hasThumbnail`) and
   caches the result — including a negative result, so the call is not repeated per keystroke of
   scrolling. Only `hasThumbnail == false`, or a `files.get` that returns no link, means the item has
   no thumbnail.

   **This is a correction, and the earlier wording produced a blank Finder that passed its own
   tests.** The old clause fired the `files.get` fallback only where an identifier had "no cached
   metadata". But after SCR-0005 enumerates a folder, every identifier Finder can ask about *has* a
   row — and SCR-0001's row carries no `thumbnailLink`, no `thumbnailVersion` and no `hasThumbnail`,
   because SCR-0005's field mask never requested them. So "no cached metadata" was a rare race rather
   than the common case, the fallback effectively never fired, every item was "treated as having no
   thumbnail", and AC1 and AC3b stayed green over a Finder window with no previews in it at all.
4. Access is decided by presence of `thumbnailLink`, never by `hasThumbnail`. An item whose
   metadata carries `hasThumbnail == true` but no `thumbnailLink` is treated as having no
   thumbnail. **[L]**
5. `thumbnailLink` GETs carry the account's OAuth bearer credential (credentialed request per the
   Drive reference) and are issued only to a host whose name equals, or ends with a dot followed
   by, one of an explicit allowlist — initially `googleusercontent.com`, `google.com`,
   `googleapis.com`. A URL or redirect target outside that list is not requested, is not followed,
   and completes that item as a transient failure. The allowlist is a named constant, not a
   substring or regex test on the word "google". **[L]**
6. A `thumbnailLink` is treated as short-lived and is never persisted as a durable cache key.
   Failure handling splits by cause, because they are different faults:
   - **401** — the bearer credential, not the link, is stale. The provider refreshes the token
     through the existing auth collaborator (SCR-0002) and retries the same URL at most once; it
     issues no `files.get` for a 401.
   - **403 / 404** — the link itself has expired or the file moved. The provider refreshes the
     item's metadata (`files.get`, 5 units) once and retries the fetch at most once.
   In both cases a second failure of the same class ends that item's attempt for this request.
    **The bound is a hard cap, not a per-class one: at most two image GETs and at most one
    `files.get` per item per batch, regardless of the sequence of classes.** Stated that way because
    the class machine and the prose disagreed — a `401` followed by a `403` is two different classes,
    so a literal reading allowed GET (401) → refresh → GET (403) → `files.get` → GET, which is three
    image GETs against a cap that says two.
7. Every fetched image is written to a disk cache in the shared App Group container, keyed by
   **`{driveFileId, thumbnailVersion}`** — two components, not three — never inside the File Provider
   replicated storage path. `requestedSize` is deliberately **not** a key component: no documented
   parameter exists for requesting a thumbnail at a chosen size (R3a fetches the link unmodified), so
   keying on it would fragment the cache by a value we can neither predict nor control while every
   entry held identical bytes. The research corpus proposes a three-component key; it was written
   assuming a size parameter that does not exist. **[L]**
8. A cache hit is served without any network call. **[L]**
9. Response bytes are validated as a decodable image (Image I/O-supported container, verified
   from the leading bytes, not from the declared content type) before being cached or returned;
   a non-image response is a transient failure for that item. **[L]**
10. Image bytes are streamed to the cache file rather than accumulated in a single buffer.
    Decidable form: for a response of size N, the peak bytes held by any one in-flight fetch does
    not exceed the injected stream chunk size (default 64 KB) plus a constant, and at most
    `maxInFlightThumbnails` (default 2) fetches are streaming at once. Asserted through a
    recording sink that reports peak resident bytes per fetch, not through process RSS. **[L]**
11. A per-item response larger than `maxThumbnailBytes` (default 2 MB) is abandoned mid-stream —
    the transport is cancelled before the whole body is read, the partial cache file is removed,
    and the item is reported as no thumbnail. A declared `Content-Length` over the cap short-cuts
    the same outcome without opening the body. **[L]**
12. The disk cache is bounded (default `maxCacheBytes`, 200 MB) with LRU eviction. An entry is
    protected from eviction while its **read lease** is open — a lease is taken before the entry's
    bytes are opened and released when the read finishes or fails — and eviction skips leased
    entries rather than blocking on them. Where every candidate is leased, eviction makes no
    progress and the cache is permitted to exceed the bound until a lease closes. **[L]**
13. Thumbnail fetches run on a dedicated scheduler with `maxInFlightThumbnails` concurrency
    (default 2, `.utility` QoS), constructed with its own token bucket and its own
    `URLSession` (hence its own connection pool), and sharing no object with the content-transfer
    scheduler. Decidable form: the two schedulers are separate injected instances, and saturating
    one leaves the other's admitted-request count unchanged. **[L]**
14. **Admission control, strict form.** While the count of in-flight *user-initiated* content
    downloads is greater than zero, the thumbnail scheduler admits no new network request. It
    resumes when that count reaches zero. Cache hits (R8) are still served while downloads are in
    flight — they issue no request. This deliberately yields a visible behaviour: during a
    download, previews not already cached do not appear until it finishes. See the scope note
    below; it is stronger than the brief's "do not compete for bandwidth" and was chosen because
    bandwidth sharing is not observable at the `AppCore` seam and so could not be asserted. **[L]**
15. An item with no thumbnail available in Drive completes with `perThumbnailCompletionHandler(id,
    nil, nil)` — no substitute image, no placeholder render, no error. **[L]**
16. A transient failure (429, 5xx, offline, timeout, invalid image, host rejection)
    completes that item with an `NSError`, not with `(nil, nil)`. The intent is to avoid handing
    the system a result it may read as "no thumbnail exists"; **whether the system caches a
    `(nil, nil)` result at all is unknown** (Open question 3), so this is the low-cost safer
    reading rather than an established mechanism. Rationale in A3. **[L]**

    **`oversize` is deliberately not on this list, and an earlier draft had it there — contradicting
    R11 outright.** R11 says an oversize response is abandoned mid-stream and the item is reported as
    *no thumbnail*, which is the header's `(nil, nil)`; R16 said the same input completes with an
    `NSError`. The same input cannot produce both, and AC16 could only ever assert one of them. A3's
    reason for preferring an error — that `(nil, nil)` may be cached by the system until
    `contentVersion` moves — is a good argument about a `429`, where a later attempt may succeed. It
    is not an argument about oversize: the next attempt reads the same bytes and hits the same cap,
    so reporting it as transient puts the system in the closed retry loop SCR-0006 already documents.
    R11 and AC16 stand; oversize is `(nil, nil)`, the partial file is removed, and a declared
    `Content-Length` over the cap does not open the body at all.
17. A 429 or `userRateLimitExceeded` applies exponential backoff with jitter to the thumbnail
    scheduler only, does not pause content transfers, and raises no user-visible error state
    (`DESIGN.md`: rate limiting is normal operation). If Open question 2 resolves to "metered
    against the same 325,000 units/min budget", this clause is revisited — a shared budget makes
    "does not pause content transfers" a choice about which work loses, not a free win. **[L]**
18. Each requested identifier reaches exactly one terminal outcome per batch, and
    `perThumbnailCompletionHandler` is called exactly once for each identifier that reaches one,
    as its result lands and before `completionHandler` is called. The two cases where an
    identifier reaches no terminal outcome — a global error (R19) and cancellation (R21) — are
    the only ones in which its per-item handler is never called, and no identifier may be both
    handled and skipped. **[L]**
19. `completionHandler` is called exactly once, after every per-item handler that will be called,
    with `nil` on success or an error that applies to the identifiers whose per-item handler was
    skipped. **[L]**
20. The returned `NSProgress` reports `totalUnitCount == itemIdentifiers.count` and increments
    `completedUnitCount` by exactly one **per per-item handler call** — so a no-thumbnail
    `(nil, nil)` and a failed item each count as one, and only skipped identifiers (R19, R21)
    leave the counter short of the total. **[L]**
21. On `NSProgress.cancel()` the provider cancels every in-flight request for that batch, calls no
    further per-item handlers, and calls `completionHandler` with `NSUserCancelledError`. A
    per-item handler already in flight at the moment of cancellation may still land; the guarantee
    is that no *new* one is started after cancellation is observed. **[L]**
22. The provider is correct under concurrent per-item completion from multiple threads: the cache,
    the in-flight registry and the progress counter are synchronised. Decidable form: AC11 run
    under `swift test --sanitize=thread` reports no data race, and its per-item callback count and
    `completedUnitCount` are exact on every run. **[L]**
23. Google Workspace items (`application/vnd.google-apps.*`) follow the same path with no special
    case; no `files.export` call is made from the thumbnail path (`files.export` is capped at
    10 MB and is out of scope here). **[L]**
24. All thumbnail policy lives in `AppCore` behind injected collaborators (Drive client, cache,
    clock, scheduler, auth). Decidable form: the extension-side conformance type contains no
    branch on HTTP status, size, host, cache state or concurrency — it forwards its four
    parameters to an `AppCore` type and forwards results back — and the whole of AC1–AC13 passes
    without the extension target being built. **[L]** + **[B]**
25. Thumbnail cache entries for an account are deleted when that account's domain is **removed**
    (SCR-0004 clauses 16 and 21a), via the same `purgeDomain` signal, and the deletion is durable
    across a relaunch. **Sign-out does not purge the cache.** SCR-0004 clause 16a leaves a signed-out
    domain registered and browsable — "signed out · local files kept" in `settings-accounts.html`,
    and its AC14 asserts it — so cache hits still serve (R8), and uncached items simply cannot be
    fetched until sign-in restores a token.

    An earlier draft purged on sign-out too. That would blank a still-mounted domain in icon view the
    moment the user signed out, which reads as "signing out deleted my files" — the support load
    `DESIGN.md` exists to prevent, and the opposite of what SCR-0004 spent a clause and a criterion
    establishing. A5's privacy argument ("a thumbnail is a legible rendering of a private document")
    applies to **removal**, where `purgeDomain` has already deleted the account's rows and the replica
    is gone; it does not apply to a domain the product has just promised to keep browsable.
    "Disconnected" here means removed, never signed-out. **[L]**

## Acceptance criteria

Every requirement is covered. Configurable bounds are asserted against the injected configuration
value, never against its default literal (A4), so a retune does not falsify a test.

- **AC1** — Given a folder of dataless items and a fake content collaborator that records every
  call, a `fetchThumbnails` batch over all of them yields images and the collaborator records zero
  calls of any kind. (R2)
- **AC2** — Given a fake Drive client returning `hasThumbnail: true, thumbnailLink: nil`, the
  item completes `(nil, nil)` and no HTTP request is made. (R4, R15)
- **AC3** — Two batches for the same `{fileId, thumbnailVersion}` produce one HTTP request; changing
  only `thumbnailVersion` produces a second. **Changing only `requestedSize` produces no new request
  at all** — it is a cache hit, because the size is not a key component (R7) and not a URL parameter
  (R3a). The structural half of this is what makes it hard to fake: the URL builder's signature takes
  no size argument, so no code path can put one in a request. An earlier form of this criterion
  asserted that changing `requestedSize` produced a *second* request whose URL was byte-identical to
  the first — two requests for the same bytes, which contradicts both R7 and the Decisions section
  and would have enforced a cache that fragments on a value Finder chooses and we cannot influence.
  (R3a, R7, R8)
- **AC3c** — A fetch that returns bytes which fail R9's image validation writes **no** cache entry
  and leaves the item's thumbnail columns empty in the store, and the per-item handler reports the
  failure. Positive control in the same test: a valid image in the same batch does write both. Without
  the control this passes over an empty batch. (R9)
- **AC3b** — An identifier with no cached metadata produces exactly one `files.get` before its
  fetch; an identifier whose `files.get` returns no `thumbnailLink` completes `(nil, nil)` with no
  image request. (R3)
- **AC4** — A link returning 403 triggers exactly one `files.get` refresh and one retry; a second
  403 completes that item with an error and issues no third request. (R6, R16)
- **AC4b** — A link returning 401 triggers exactly one token refresh through the auth collaborator
  and one retry of the same URL, and issues **zero** `files.get` calls. (R6)
- **AC4c** — **The bound is a hard cap, not a per-class one.** A 401 followed by a 403 on the retry
  ends the item's attempt: at most **two** image GETs and at most **one** `files.get` for that item
  in that batch. AC4 and AC4b are each satisfied by a per-class counter, which permits
  GET(401) → refresh → GET(403) → `files.get` → GET — three GETs against a cap of two — so only the
  mixed sequence tests the rule R6 actually states. (R6)
- **AC5** — A response whose leading bytes are not a supported image container is not written to
  the cache and completes with an error, even when its `Content-Type` claims `image/png`. (R9)
- **AC6** — With `maxInFlightThumbnails = 2` and a 50-item batch against a blocking transport,
  the transport observes at most 2 concurrent requests. (R13)
- **AC6b** — The thumbnail and content schedulers are distinct injected instances holding distinct
  `URLSession` and token-bucket objects; saturating the thumbnail scheduler to its cap leaves the
  content scheduler's admitted-request count unchanged, and the reverse. (R13)
- **AC7** — With one simulated user-initiated content download in flight, the thumbnail scheduler
  issues no new request until the in-flight download count reaches zero, while a cached item in
  the same batch is still served from disk; the download's own scheduler is never blocked by
  thumbnail work. (R14, R8)
- **AC7b** — **A *system*-initiated `fetchContents` does not freeze the scheduler.** With
  `isSystemRequest == true` on the in-flight fetch, thumbnail requests continue to be issued.
  Without this, R14's freeze is satisfiable by an implementation that halts on any fetch at all,
  which would stall previews for the whole of a background fill — the system fetches constantly, and
  a scheduler that yields to all of them never runs. `isSystemRequest` is valid on `fetchContents`
  only, which is why the distinction is available here and nowhere else. (R14)
- **AC8** — A 429 with `Retry-After` delays the next thumbnail request by at least that interval,
  emits no event on the injected error-state collaborator (the surface specified in SCR-0018), and
  leaves the content scheduler untouched. (R17)
- **AC9** — For a 10-item batch that completes normally, exactly 10 per-item callbacks fire, one
  per identifier, all before a single `completionHandler` call. (R18, R19)
- **AC9b** — On a global transport failure after 3 of 10 items have landed, exactly 3 per-item
  callbacks fired, `completionHandler` is called once with an error, and the 7 skipped identifiers
  received no callback — no identifier is both handled and skipped. (R18, R19)
- **AC10** — Cancelling the returned `NSProgress` mid-batch starts no further per-item callbacks
  and produces exactly one `completionHandler` call carrying `NSUserCancelledError`. **The counter is
  asserted too**: `completedUnitCount` equals the number of per-item handlers that did run, and stays
  short of `totalUnitCount`. R20 makes the counter a per-handler count, and cancellation is the one
  path where it legitimately ends short — leaving it unasserted lets an implementation complete the
  progress to full on cancel, which reports a finished batch that never finished. (R20, R21)
- **AC11** — A 200-item batch driven from 8 threads with a transport that completes out of order
  produces 200 distinct per-item callbacks, a consistent cache, and `completedUnitCount == 200`;
  the same test run under `--sanitize=thread` reports no data race. (R20, R22)
- **AC11b** — A 10-item batch in which 4 succeed, 3 return `(nil, nil)` and 3 fail transiently
  reports `completedUnitCount == 10`. (R20)
- **AC12** — A cache seeded past its configured `maxCacheBytes` evicts least-recently-used entries
  down to that bound; an entry holding an open read lease is skipped rather than evicted, and the
  cache is permitted to exceed the bound while every candidate is leased. (R12)
- **AC13** — A Google Doc item produces a thumbnail through the same path with zero `files.export`
  calls recorded. (R23)
- **AC15** — A `thumbnailLink` pointing at a non-allowlisted host, and an allowlisted link that
  302s to a non-allowlisted host, each complete as a transient failure with no request issued to
  the foreign host; an allowlisted link carries the bearer credential on the wire. Host matching
  rejects `googleusercontent.com.attacker.test` and `notgoogle.com`. (R5)
- **AC16** — For a 4 MB response with `maxThumbnailBytes = 2 MB`, the transport is cancelled
  before the body is fully read, no cache file survives, and the item completes as no thumbnail; a
  declared `Content-Length` of 4 MB produces the same outcome with zero body bytes read. (R11)
- **AC17** — Across a 20-item batch, the recording sink reports peak resident bytes per fetch no
  greater than the configured chunk size plus a constant, and at most `maxInFlightThumbnails`
  fetches streaming concurrently. (R10)
- **AC18** — AC1–AC13 and AC15–AC17 all pass with only the `AppCore` target built; the extension
  conformance type contains no branch on HTTP status, size, host, cache state or concurrency.
  (R24)
- **AC19** — Split, because the two paths must behave *oppositely* and a combined assertion hid that.
  (a) **Removal:** after a `purgeDomain` signal for an account, no cache entry for any of its file ids
  remains, and none reappears after a store reopen. (b) **Sign-out:** after a sign-out signal, every
  existing cache entry for that account is **still present** and still served, and the feature issues
  **zero** thumbnail HTTP requests until credentials return. (R25)
- **AC14 [D]** — On a real domain, browsing a cloud-only folder in icon view shows previews while
  every item still reports dataless — asserted **two independent ways**: the `SF_DATALESS` flag via
  `getattrlist` / `stat -f %Xf`, **and** the identifier being absent from
  `enumeratorForMaterializedItems()`. They fail differently — the flag is the kernel's view of the
  file, the enumerator is the system's view of the domain — which is why both are required rather
  than either.

  **Not `NSFileProviderItem.isDownloaded`**, which an earlier form offered as an alternative: the
  header says downloaded and downloading "are ignored" on a replicated extension, and SCR-0004
  clause 1 requires one, so that branch asserted a property the system does not consume. This is the
  third criterion in the project to lean on it, after SCR-0009 clause 5 and SCR-0013 AC1.

  **Not `brctl`** either, which manages iCloud CloudDocs and reports nothing about a third-party File
  Provider domain. And the account's byte counters show no content download. (R1, R2)

## Out of scope

QuickLook preview behaviour and any custom QuickLook extension; Spotlight indexing (SCR-0013);
Finder badges and decorations (SCR-0009); content materialization and `fetchContents`
(SCR-0006); Workspace export (SCR-0011); locally rendering thumbnails from materialized content;
thumbnail prefetching or speculative warming ahead of a system request; any menu-bar UI for
thumbnail state.

### Where this spec goes beyond the brief

The brief (`SCR-thumbnails.md`) asks for three things: previews without downloading, a cache keyed
by `{id, version, size}`, and no competition with a user-initiated download. Everything else here
is a deliberate widening, listed so a reviewer can cut it rather than discover it in the diff:

| Clause | Beyond the brief | Why it stays |
|---|---|---|
| R5 | Host allowlist, redirect policy | A credentialed GET that follows an unvetted redirect leaks the account's bearer token. Not in any source; standard practice. |
| R9 | Magic-byte validation | Untrusted bytes decoded in a sandboxed extension; cheap to assert. |
| R10, R11 | Streaming, per-image cap | `SYNTHESIS.md` "What nobody knows": no documented extension memory limit, and its explicit instruction to *"stream to disk, never buffer file bodies"*. Cited. |
| R12 | 200 MB bound, LRU, read leases | Unbounded growth in a shared container. No source; our judgement. |
| R25 | Purge on sign-out | Nothing in the brief covers cache lifecycle; leaving a disconnected account's previews on disk is a defect nobody would have specified. |
| R14 | Strict admission control | **Stronger than the brief.** See below. |

**R14 is a product decision, not a translation.** The brief says thumbnail fetches "do not compete
with a user-initiated download for bandwidth". Bandwidth sharing is not observable at the
`AppCore` seam, so it cannot be asserted; the strict form — no new thumbnail request at all while
any download is in flight — is assertable, and it is what R14 specifies. The cost is real: during
a long download, uncached previews in a gallery view do not appear. If that is the wrong trade,
the alternative is a weighted share (thumbnails admitted at a lower rate rather than zero), which
needs a measurable definition of "lower rate" before it can be a requirement. Flagged for the
plan rather than settled here.

## Assumptions

- **A1** — Drive item metadata (including `thumbnailLink`, `thumbnailVersion`, `hasThumbnail`) is
  already in the local store from enumeration (SCR-0005), so the thumbnail path normally makes no
  metadata call. The `files.get` fallback for an uncached identifier is specified in R3, not left
  to this assumption. **Depends on SCR-0005 persisting these three fields** — they are not part of
  a minimal Drive `files.list` field mask, so if SCR-0005 ships without them this feature makes one
  `files.get` per item and the quota risk below becomes the normal case, not the cold-batch case.
- **A2** — The system's thumbnail cache invalidates **only** on `itemVersion.contentVersion` (SDK
  header), while Drive's invalidation token is `thumbnailVersion`; our disk cache keys on the latter.

  For **binary** items the two move together, because SCR-0005 clause 5 derives `contentVersion` from
  `md5Checksum` / `headRevisionId`. For **Workspace-native** items they do not, and an earlier draft
  wrote that off as a mismatch we "accept". It is not acceptable, because under R23 it is the steady
  state rather than a rare case: SCR-0011 clause 10 derives a Doc's `contentVersion` from the **stub
  bytes alone**, and a browser edit moves Drive `version`, `modifiedTime` and almost always
  `thumbnailVersion` — but not the stub. So the system holds the *first* preview of every Google
  Doc **forever**, never asks us again, and our disk cache can sit on correct new bytes that Finder
  will never request.

  The fix belongs to SCR-0011, which owns Workspace `contentVersion`: its clause 10 digest includes
  `thumbnailVersion` alongside the stub-bearing fields. A `thumbnailVersion` change then moves
  `contentVersion`, the system invalidates its thumbnail cache, and the `fetchContents` that follows
  is SCR-0011 clause 9 — local stub, no network, no progress pie. It still must not incorporate
  `modifiedTime` or Drive `version` on their own, which is what clause 10 was protecting against.
  We continue not to manipulate `contentVersion` for binary items, where forcing a refresh would
  trigger a content re-download.
- **A3** — Reporting an `NSError` rather than `(nil, nil)` for transient failures is the safer
  reading: the header documents `(nil, nil)` as "no thumbnail exists" and documents a system-side
  cache, so using it for a temporary failure risks a blank that persists until content changes.
  This is an argument from the header's wording, not from observed behaviour — Open question 3 is
  what would confirm or kill it.
- **A4** — Concurrency and size defaults (`maxInFlightThumbnails` 2, `maxThumbnailBytes` 2 MB,
  `maxCacheBytes` 200 MB, chunk size 64 KB) are configuration, not measured targets, and are
  settable without a code change. The 2-concurrent figure traces to `openai-gpt56.md`'s scheduler
  table, which self-tags `<CONFIDENCE:LOW>`; the other three have no source at all and are our
  judgement. Tests assert against the injected value, never the literal.
- **A5** — Thumbnail bytes are non-sensitive relative to the file content already synced; the cache
  inherits the App Group container's protection and gets no extra encryption. This holds only
  because R25 purges on sign-out — a thumbnail is a legible rendering of a private document, and
  one left behind after an account is disconnected is a disclosure the file content itself would
  not have made.

## Decisions (formerly open questions)

Settled 2026-08-15 by out-of-family review (`docs/reviews/review-SCR-0012.md`). Several resolve to
"do not block on this", which is a decision — the alternative was holding a P1 surface on measurements
that cannot change its architecture.

- **Does QuickLook on a dataless item force materialization?** Out of scope here, and not a blocker.
  If a device check later shows Space-bar or column-view preview calling `fetchContents`, that is a
  SCR-0006 load-profile fact, not a thumbnail-scheduler one.
- **Does a `thumbnailLink` GET count against the 325,000 units/min budget?** **No — it is not a Drive
  API method.** R17's "does not pause content transfers" stands. A `429` from the thumbnail host
  backs off the thumbnail scheduler alone.
- **Does the system cache a `(nil, nil)` result?** Unknown, and we do not need to know to ship. R16
  (transient → `NSError`) and R15 (genuine absence → `(nil, nil)`) both stand, and oversize moves to
  R15's outcome — a retry reads the same bytes and hits the same cap, so it is not transient.
- **How many distinct `requestedSize` values does Finder request?** Do not block, and **do not put
  `requestedSize` in the disk-cache key** until a documented size parameter exists. Keying on an
  undocumented value would fragment the cache by something we cannot predict or control.
- **Does Drive populate `thumbnailLink` for every Workspace type?** **Do not claim it does.** Same
  path for every `vnd.google-apps.*` item (R23); absence is R15's outcome. AC13 is a fixture that
  *has* a link, deliberately not a survey of live MIME types — a survey would assert something about
  Drive's coverage that we cannot keep true.
- **Can a thumbnail be requested at a chosen size?** **No documented parameter exists.** R3a stands:
  fetch the link unmodified and hand the bytes to the system even where the pixel size differs from
  `requestedSize`.
- **Does SCR-0005 persist the thumbnail fields?** **It does not, and R3 as written did not cover
  that** — which is finding 1, the defect that would have shown Finder no previews at all while the
  criteria stayed green. It is a cross-spec dependency on SCR-0005's field mask (now carried in
  `docs/specs/spec-SCR-0001.md`'s consolidated table), not work inside this scheduler.

## Risks

- **Negative caching blanks an item.** If Open question 3 resolves badly, a transient failure
  reported as an error could still leave the system holding an empty preview until
  `contentVersion` moves. Mitigation: R16 plus a device check that a recovered network repopulates
  previews without a content change.
- **Expired links produce 403 storms.** `thumbnailLink` lasts hours; a large cold batch after a
  long idle period could turn into one `files.get` per item. Mitigation: R6's single-refresh cap
  bounds it to one per item per batch. **No requirement batches those refreshes** — the earlier
  draft claimed batching as a mitigation that nothing in the spec provides. If Open question 7's
  answer stands (SCR-0005 does not persist the thumbnail fields), this is not an edge case but the
  steady state, and a `files.get` batching path becomes worth specifying.
- **Thumbnail traffic competes with real work.** A gallery-view scroll over thousands of items is
  a burst the sync engine never asked for. Mitigation: R13, R14, R17 — separate scheduler,
  admission control, own backoff. Counter-risk: R14's strict form means previews visibly stall
  during any download (see the scope note).
- **Extension memory.** No documented macOS memory limit exists for File Provider extensions
  (`SYNTHESIS.md`, "What nobody knows"), and an unattributable crash is the failure mode.
  Mitigation: R10, R11 — stream to disk, cap in-flight and per-image size. Note the mitigation is
  asserted at the `AppCore` seam (peak bytes per fetch), not against process RSS; a leak elsewhere
  in the extension would not be caught by AC17.
- **Untrusted bytes decoded in the extension process.** Image data arrives over the network into a
  sandboxed extension. Mitigation: R5 host allowlist, R9 magic-byte validation, R11 size cap; we
  hand `NSData` to the system rather than decoding it ourselves. Residual: the system decodes it,
  so we have moved the decode out of our process, not out of the machine.
- **The system may cancel slow batches.** The header warns the system cancels operations taking
  "more than a few tens seconds"; `maxInFlightThumbnails = 2` over a large batch will hit that —
  at 2 concurrent fetches, a 200-item icon-view batch cannot plausibly finish inside the window.
  Mitigation: R18's per-item completion as each result lands means partial results still land and
  are cached, and R21 guarantees a clean cancellation, so the next batch starts warm. This is the
  clause most likely to force the default up from 2 once measured (A4).
