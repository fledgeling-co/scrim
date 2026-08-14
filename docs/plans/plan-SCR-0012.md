# plan-SCR-0012 — Previews without downloading

**Spec:** `docs/specs/spec-SCR-0012.md` (corrected 2026-08-15 by `docs/reviews/review-SCR-0012.md`,
out-of-family) · **Surface:** macos · **Mocks:** none named
**Depends on:** SCR-0001 (three `items` columns), SCR-0005 (the field mask that fills them, and
`DriveListing`), SCR-0002 (token refresh, `Backoff`), SCR-0004 (`purgeDomain`), SCR-0006 (the
in-flight interactive-fetch count), SCR-0011 (Workspace `contentVersion`)

## Shape

**This reads like a self-contained scheduler and cannot be built self-contained.** Three of the facts
it runs on are owned elsewhere, and the spec was nearly shipped without two of them while every
criterion stayed green:

1. `thumbnail_link` / `thumbnail_version` / `has_thumbnail` on the `items` row — SCR-0001's
   consolidated table and SCR-0005's field mask. Without them every enumerated row has a nil link,
   R3's old "no cached metadata" fallback never fires, and Finder is blank at zero quota cost.
2. The count of in-flight **interactive** `fetchContents` — SCR-0006's. This is the only one still
   unlanded (see Prerequisites).
3. Workspace `contentVersion` including `thumbnailVersion` — SCR-0011 clause 10, already amended.

Against that, the one direction of coupling this feature must *never* acquire is the reverse: nothing
here may be able to cause a download. R2/AC1 and R14 pull opposite ways — one forbids all contact with
the content path, the other requires a channel to it. **The resolution is that the channel carries a
scalar, not a capability.** `InteractiveFetchCounting` vends an `Int`; the thumbnail module holds no
type that can start, resume or read a content fetch, and the extension-side conformance holds no
branch at all (R24). That is why AC1's "zero calls" and R14's "knows what is downloading" are not in
tension in the build even though they are in the prose.

**Two smaller structural facts decide most of the file list.**

- **The repo's only HTTP seam buffers.** `HTTPPerforming` (SCR-0002) returns an `HTTPResponse`
  carrying `Data`; R10 and R11 forbid exactly that — the body must be streamed to a cache file and
  abandoned mid-body over `maxThumbnailBytes`. So this feature adds a second, streaming transport
  protocol. That is a deliberate non-reuse, not an oversight.
- **Two transports on one path, on purpose.** The `files.get` fallback goes through SCR-0005's
  `DriveListing`, which is where `supportsAllDrives`, the field mask and `X-Goog-Drive-Resource-Keys`
  are applied once (SCR-0005's review found `supportsAllDrives` missing at four separate call sites
  when they were not centralised — and the spec's R3 text dropped the resource-key header the review
  had put in it, so routing through `DriveListing` is what quietly restores it). The image GET goes
  through our own `URLSession`, because R13 requires a connection pool nothing else shares.

**Where the spec contradicts itself, and how this plan resolves it.** R7 keys the disk cache on
`{driveFileId, thumbnailVersion, requestedSize}` and AC3's last clause asserts that changing only
`requestedSize` produces a second request. The spec's own Decisions section says the opposite —
do **not** put `requestedSize` in the key until a documented size parameter exists. The Decisions
section is later, is the reviewed position, and is right: under R3a every size fetches the same URL
and stores identical bytes, so a size component multiplies the 200 MB budget by a number nobody can
predict. **Built to the two-component key.** The strongest available form of AC3 is structural rather
than behavioural: the URL builder's signature takes no size, so it cannot vary by one. `requestedSize`
consequently has no consumer inside `AppCore` — the extension accepts it and discards it, and one
named site is where a future documented size parameter lands.

## Prerequisites — not cleanup

1. **SCR-0001 / SCR-0005 — the three columns and the field mask.** Already written into
   `spec-SCR-0001.md`'s consolidated table and `plan-SCR-0005.md`'s field-mask table. The mask must be
   on **`changes.list` as well as `files.list`**: a mask on list alone leaves `thumbnail_version`
   frozen at its first value, and our disk cache (R7) then serves the stale image forever on every
   later system request. Nothing in this plan can substitute for it.
2. **SCR-0006 — expose the interactive-fetch count.** `fetchContents(for:version:request:…)` carries
   an `NSFileProviderRequest`; `isSystemRequest` is documented as valid on exactly that method
   (`NSFileProviderRequest.h:19–38`) and does not exist on the thumbnail method at all. SCR-0006's
   extension adapter is the only place that value is observable, so **this extends `ContentFetcher`
   (owned by SCR-0006)** with an increment/decrement around non-system fetches. Until it lands, the
   double returns zero and R14 is inert — which is a visible, testable state, not a silent one.

## Files

**Add — `Sources/AppCore/Thumbnails/`**

| File | Holds |
|---|---|
| `ThumbnailPolicy.swift` | the pure decision over one store row + config → `.cached(key)` / `.needsMetadata` / `.fetch(URL)` / `.none`. **R3's correction lives here**: a nil `thumbnail_link` on an existing row is *unknown*, and only `has_thumbnail == false` or a `files.get` that returns no link is *no thumbnail*. No network, no disk — a table test |
| `ThumbnailKey.swift` | `{driveFileId, thumbnailVersion}` → filename; the only constructor of a cache path. `requestedSize` is deliberately absent, and this file is where it returns if Google ever documents one |
| `ThumbnailHostPolicy.swift` | the allowlist as a named constant (`googleusercontent.com`, `google.com`, `googleapis.com`), matched on label boundaries, plus the redirect refusal. Never a substring or a regex on "google" |
| `ImageSignature.swift` | container detection from leading bytes only; `Content-Type` is never consulted |
| `ThumbnailCache.swift` | the App Group directory via `AppGroupLocating` (SCR-0001), LRU to `maxCacheBytes`, eviction that **skips** leased entries and is permitted to leave the cache over bound; purge-by-domain |
| `ThumbnailReadLease.swift` | the lease handle. Taken before bytes are opened, released on finish *or* failure — released from `deinit`, because a leaked lease is an entry that can never be evicted again |
| `ThumbnailTransport.swift` | the streaming seam — `stream(request:to:chunkLimit:byteCap:)` reporting bytes read and whether the cap tripped. Separate from `HTTPPerforming` for the reason in Shape; ships with a recording double that reports peak resident bytes per fetch |
| `ThumbnailScheduler.swift` | `maxInFlightThumbnails` at `.utility`, its own token bucket and its own `URLSession`; the R14 admission gate; 429 backoff through SCR-0002's `Backoff` |
| `ThumbnailBatch.swift` | the per-batch state machine: exactly-one terminal per identifier, the per-item/completion ordering, `NSProgress` unit counting, cancellation, and the **hard cap of two image GETs and one `files.get` per item per batch regardless of failure-class sequence** |
| `ThumbnailService.swift` | the entry point the extension calls; assembles the above and owns no policy of its own |
| `ThumbnailConfiguration.swift` | A4's injected bounds — `maxInFlightThumbnails`, `maxThumbnailBytes`, `maxCacheBytes`, chunk size. Every test reads from here, never from a literal |
| `InteractiveFetchCounting.swift` | the one-way read (`var interactiveFetchesInFlight: Int`) plus a settable double. This file owns the protocol only; production conformance is SCR-0006's |

**Change:** `Sources/FileProviderExtension/FileProviderExtension.swift` gains
`NSFileProviderThumbnailing` conformance — forward four parameters, return the `NSProgress`, install
the progress's **cancellation handler** (the header requires the completion handler be called *from*
it, so polling `isCancelled` is not the contract). No `@available` gate:
`FILEPROVIDER_API_AVAILABILITY_V3_IOS` is `macos(11.0)`, below the 14.0 floor in `project.yml`.
`docs/TESTING.md` gains the thumbnail row.

**Extends, does not declare:** `items` columns (SCR-0001), the `files.list` / `changes.list` field
mask and `DriveListing` (SCR-0005), `ContentFetcher` (SCR-0006), `contentVersion` digest (SCR-0011),
`purgeDomain` (SCR-0004), `Backoff` and `TokenProvider` (SCR-0002), `AppGroupLocating` (SCR-0001).

## Order

1. **`ThumbnailPolicy` + `ThumbnailKey`, driven from store-row fixtures — first, and not for the
   usual reason.** This is the exact seam where the feature previously read as complete while showing
   nothing: a Drive fake that injects links passes AC1 over a domain that would be blank in
   production. Deciding the outcome from a row rather than from a fake is what makes every later test
   honest, so it comes before any transport exists to make it convenient.
2. `ImageSignature` and `ThumbnailHostPolicy` — pure, and they are the two security boundaries.
3. `ThumbnailCache` + `ThumbnailReadLease`.
4. `ThumbnailTransport` and the size cap.
5. `ThumbnailBatch` — protocol mechanics, cancellation, progress.
6. `ThumbnailScheduler` — concurrency, the token bucket, admission, backoff.
7. The extension conformance and the `docs/TESTING.md` row.

## Tests (`Tests/AppCoreTests/Thumbnails/`)

- **The row fixture is the criterion that matters (R3, AC3b, and the review's AC3c — which the spec
  never added to its list).** Three rows: all thumbnail columns NULL → exactly one `files.get` then an
  image request; `has_thumbnail = 0` → `(nil, nil)` and **zero** Drive calls; a populated link → an
  image request and no `files.get`. *Would pass while broken:* AC1 and AC2 as the spec writes them —
  a fake Drive client that supplies links never touches the store, and AC2's `hasThumbnail: true,
  thumbnailLink: nil` fixture is the shape of every enumerated row today, so asserting `(nil, nil)`
  on it freezes the blank Finder as correct.
- **No route to content (R2, AC1).** A recording content collaborator sees zero calls across a batch
  — **with a positive control**: the same recorder, driven by a fixture that does call it, records
  non-zero. *Would pass while broken:* a module that never references the collaborator, and a recorder
  that silently records nothing, are indistinguishable from a passing feature without the control.
- **Mixed failure classes (R6, and the review's AC4c — absent from the spec).** 401 → refresh → GET →
  403 → `files.get` → GET is three image GETs; assert **two**. *Would pass while broken:* a
  per-class cap, which satisfies AC4 and AC4b individually and is the reading the spec's prose used
  to allow.
- **Host policy (R5, AC15).** `googleusercontent.com.attacker.test` and `notgoogle.com` are refused;
  an allowlisted link that 302s to a foreign host issues no request to it; an allowlisted link carries
  the bearer on the wire. *Would pass while broken:* a `contains("google")` test passes the first
  hostile host, which is the one that receives the token.
- **Oversize (R11, AC16).** Assert **bytes read from the transport**, not only the outcome, and assert
  no surviving cache file; a declared `Content-Length` over the cap reads zero body bytes. Outcome is
  `(nil, nil)`, not an error. *Would pass while broken:* an outcome-only assertion is satisfied by an
  implementation that reads all 4 MB and then discards it — which is the failure R10 exists to stop.
- **Peak bytes (R10, AC17)** through the recording sink's per-fetch figure, never process RSS, and at
  most `maxInFlightThumbnails` streaming at once.
- **Scheduler separation (R13, AC6, AC6b).** Saturating the thumbnail scheduler leaves the content
  scheduler's admitted count unchanged, and the reverse. *Would pass while broken:* asserting that two
  scheduler objects exist — which a design sharing one `URLSession` also satisfies.
- **Admission (R14, AC7, and the review's AC7b — absent from the spec).** One non-system
  `fetchContents` in flight blocks new thumbnail requests while a cached item in the same batch is
  still served; one **system** `fetchContents` in flight blocks nothing.
- **Protocol mechanics (R18–R22, AC9, AC9b, AC10, AC11, AC11b).** 200 items from 8 threads, out-of-order
  completion: 200 distinct callbacks, `completedUnitCount == 200`, run again under
  `--sanitize=thread`. Cancellation asserts one `completionHandler` with `NSUserCancelledError` **and**
  that `completedUnitCount` equals the number of per-item handlers that actually landed — the review's
  R20-on-cancellation gap, which AC10 alone does not close.
- **Cache lifecycle (R25, AC19a/b) — split, because the two paths behave oppositely.** `purgeDomain`
  leaves zero entries and none returns after a store reopen; sign-out leaves every entry present and
  still served, and issues zero thumbnail HTTP until credentials return. *Would pass while broken:* the
  spec's earlier combined "removal / sign-out" assertion, which is satisfied by purging on both and
  blanks a domain SCR-0004 clause 16a promised stays browsable.
- **Eviction under lease (R12, AC12)** — a leased entry is skipped, the cache is allowed over bound,
  and progress resumes when the lease closes.
- **Extension is inert (R24, AC18).** A source scan over the conformance file finds no branch on HTTP
  status, size, host, cache state or concurrency, **with a positive control that the scan read the
  file**; and AC1–AC13, AC15–AC17 pass with only `AppCore` built.

## Boundaries stubbed, and why

| Boundary | Seam | What stays unverified until a device |
|---|---|---|
| The system calling `fetchThumbnails` at all | — | whether Finder requests thumbnails for our domain, its batch sizes, and which `requestedSize` values it asks for |
| Drive `thumbnailLink` CDN | `ThumbnailTransport` | actual link lifetime, whether expiry presents as 403 or 404, and what hosts a real redirect chain traverses |
| System-side thumbnail cache | — | whether `(nil, nil)` is negatively cached (spec's OQ3, deliberately unresolved) and whether `contentVersion` invalidation behaves as the header states |
| Datalessness (AC14 [D]) | — | `SF_DATALESS` via `getattrlist` **and** absence from `enumeratorForMaterializedItems()`. Not `isDownloaded` — `NSFileProviderItem.h:526–527` says downloaded and downloading "are ignored" on a replicated extension; not `brctl`, which reports on CloudDocs |
| The "few tens seconds" batch timeout | `NSProgress` | whether 2 concurrent fetches over a 200-item batch trips it — the number A4 is most likely to have to raise |
| App Group container | `AppGroupLocating` (SCR-0001) | a signed, entitled build |
| `isSystemRequest` on a pin-queue download | `InteractiveFetchCounting` | whether `requestDownloadForItem` arrives as a system request; if not, SCR-0015 must expose a pin-queue count |

## Carried decisions

**R14 is settled here, because the spec asked the plan to settle it.** The freeze applies only while
an in-flight `fetchContents` has `isSystemRequest == false` — a Finder open, or a `cat` on a dataless
file. System-initiated refetches and SCR-0015's pin-queue downloads do not freeze previews. The spec's
literal form freezes on *every* download, and every pin download is a `fetchContents`, so a Keep
Offline of 10,000 blobs would blank gallery view for its entire duration — a worse product than the
one the brief asked for. Cost if wrong: if `requestDownloadForItem` arrives as non-system, pin jobs
freeze previews and SCR-0015 adds an explicit signal. That is a flag to add; the alternative failure is
a day of blank icons.

Small widening, stated rather than discovered in the diff: the thumbnail scheduler's admission gate
covers the `files.get` fallback as well as the image GET. A `thumbnailLink` GET is not a priced Drive
method (settled), but a `files.get` is 5 units, and a cold gallery scroll during a user download is
exactly the burst R14 exists to prevent.

`requestedSize` is out of the disk-cache key and out of the URL, so AC3's final clause is unsatisfiable
as the spec writes it and is built to the Decisions section instead. Oversize is `(nil, nil)`, never an
error — a retry reads the same bytes and hits the same cap. `isDownloaded` / `isDownloading` are used
nowhere in this feature. The Workspace staleness fix is SCR-0011 clause 10's amended digest and is
already landed there; nothing in this plan manipulates `contentVersion` for a binary item, where doing
so would trigger a content re-download.
