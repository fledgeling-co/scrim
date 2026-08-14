# plan-SCR-0013 — Finding cloud-only files

**Spec:** `docs/specs/spec-SCR-0013.md` (out-of-family review: `docs/reviews/review-SCR-0013.md`) ·
**Surface:** macos · **Mocks:** none, and none required — the feature has no surface of its own
**Depends on:** SCR-0004 (extension target, principal class, domain factory), SCR-0005 (Drive client,
identifier, item mapping, page cursor), SCR-0002 (per-domain token), SCR-0001 (the rows), SCR-0018
(the rate-limit class)

## Shape

**Every way this feature can be wrong is silent — except the one way that kills the extension
process.** That asymmetry is the whole design.

The silent set is long and none of its members raises anything: the domain flag unset (search is
never invoked), `and` where `or` belongs (every single-side match vanishes), the default Drive
corpus (Shared-with-me appears with no Finder location, shared drives disappear), a long page token
ending the enumeration after page one, an exhausted budget, a rate-limited page. Each of those is
indistinguishable from "Drive had no matches". The loud one is a single sentence in
`NSFileProviderSearch.h`: returning more than `maximumNumberOfResultsPerPage` in one page
enumeration *crashes the extension process*.

So:

1. **One value type owns all three page bounds**, because they collide on one call and only one of
   them is fatal. Drive's `pageSize` (≤ 1000), the observer's `maximumNumberOfResultsPerPage` (read
   per enumeration, and the crash), and the 500-byte `NSFileProviderPage`. The slice to the observer
   bound is a **backstop applied at delivery**, independent of the `pageSize` computation — because
   the observer's bound is read per enumeration and may be smaller than the page Drive already
   returned.
2. **The framework never reaches `AppCore`.** The session delivers through our own
   `SearchResultSink`, so debounce, single-flight, the terminal flag, budget, retry, paging and
   mapping are all `swift test` with no availability gate and no `NSFileProvider` type in sight. The
   `@objc` shell adapts `NSFileProviderSearchEnumerationObserver` onto that sink and holds no logic.
3. **The search writer is insert-only, and it composes SCR-0005's mapper rather than forking it.**
   R16 is the one place this feature writes another spec's rows. A present row is read, never
   touched; an absent row is inserted through `ItemMapping`, so the identifier, the version
   derivation and the column set are 0005's, by construction rather than by agreement.

**Verified, not assumed:** the availability-gated `@objc` conformance compiles at the shipping
deployment target. A scratch `swiftc -target arm64-apple-macosx14.0 -typecheck` of an
`@available(macOS 26.0, *) extension Principal: NSFileProviderSearching` plus gated
`NSFileProviderSearchResult` / `NSFileProviderSearchEnumerator` classes typechecks clean. R2's shape
is buildable; only its *runtime* half stays unobservable here.

## Three things the spec says that the shipping SDK or a sibling plan says differently

- **`didEnumerateSearchResults(_:)` does not exist in Swift.** The header carries
  `@available(swift, obsoleted: 3, renamed: "didEnumerate(_:)")`. The Swift surface is
  `searchEnumerator(for:)`, `enumerateSearchResults(for:startingAt:)`, `didEnumerate(_:)`,
  `finishEnumerating(upTo:)`. The spec and the review both write the ObjC selectors throughout;
  they name the right methods under the wrong spellings.
- **R24 / AC17's "floored at 1" is superseded by the review's OQ6 decision** and this plan builds the
  review's form: `pageSize = max(1, min(maximumNumberOfResultsPerPage, 1000, desiredNumberOfResults
  where > 0))`, with a non-positive hint **omitted from the `min`**, not floored into it. Flooring a
  `0` hint to 1 spends 100 quota units on one row. `driveMaxPageSize` is 1,000 (Drive discovery).
- **R16's `fields` mask is correct for resolving an item and wrong for persisting one.** It carries
  what `item(for:)` and `fetchContents` read, and omits `resourceKey`, `shared`, `ownedByMe`,
  `thumbnailLink`, `thumbnailVersion`, `hasThumbnail` — the four groups `plan-SCR-0005`'s field-mask
  contract requires of *anything* that writes `items`, each with a named downstream break (SCR-0011
  export 404s, SCR-0009's sharing decoration, and SCR-0012 reading **every** search-inserted item as
  "no thumbnail", because its fallback fires on a missing row and a search insert creates one).
  Widening `fields` does not change the call's quota cost. **This plan therefore sends SCR-0005's
  shared mask, not a search-specific one** — which is the reason that mask lives in `DriveListing`
  and not at a call site.

## Files

**Add — `Sources/AppCore/Search/`**

| File | Holds |
|---|---|
| `SearchAvailability.swift` | the pure decision taking the host version as a parameter (AC13b), so the `@available` guard in the extension has one branch and nothing testable behind it |
| `SearchQuery.swift` | the translator **and its tokenizer**, which is the AC3 oracle; minimum length (A3); the exact emitted expression `(name contains '…' or fullText contains '…') and trashed = false`; refusal-to-zero-results rather than an expression that does not round-trip |
| `SearchHit.swift` | the pure hit value + Drive row → hit mapping: nil-when-absent for the three dates and `documentSize`, MIME → `UTType` with `.data` as the non-null escape |
| `SearchPage.swift` | all three bounds in one place — the `pageSize` formula above, the slice-to-`maximumNumberOfResultsPerPage` backstop, and the ≤500-byte page built **through SCR-0005's `PageCursor`** |
| `SearchBudget.swift` | the per-domain token bucket in `files.list` quota units (A4: 3,000/min = 30 calls); empty ⇒ empty page, never a queue |
| `SearchCounters.swift` | protocol + recorder: query count, units spent, store-write truncation (R25), `incompleteSearch`. The query string cannot reach it — counters are keyed, never free-text |
| `SearchResultSink.swift` | the observer seam (`deliver`, `finishEnumerating(upTo:)`, `finishEnumerating(error:)`, `maximumResultsPerPage`) + its recording double. No framework type crosses it |
| `SearchItemInsert.swift` | R16's insert-if-absent: existence check, then `ItemMapping` (SCR-0005) into `ExtensionStore`. No update path exists on this type, so AC12b is a structural property rather than a promise |
| `SearchSession.swift` | the run loop: 250 ms debounce, one in-flight request, terminal flag on a serialised delivery queue, budget check, the single 403/429 retry, credential binding, paging |

**Add — `Sources/FileProviderExtension/Search/DriveSearchEnumerator.swift`** — the
`@available(macOS 26.0, *)` `NSObject` classes (an `@objc` protocol cannot be satisfied by a struct):
the enumerator, the `NSFileProviderSearchResult` conformer built from a `SearchHit`, and the observer
→ `SearchResultSink` adapter. Xcode-compiled and `swift build`-compiled, per `docs/TESTING.md`.

**Extends — types owned elsewhere; this plan declares none of them**

| Type | Owner | What this feature adds |
|---|---|---|
| `DriveListing` / `RecordingDriveClient` | SCR-0005 | one `searchFiles(q:pageSize:pageToken:)`. `supportsAllDrives=true`, `includeItemsFromAllDrives=true`, `corpora=allDrives`, `spaces=drive` and the **shared** field mask are applied in the client, once — the same centralisation that stops the four-call-site omission SCR-0007's review found |
| `FileProviderExtension` | SCR-0004 | `@available(macOS 26.0, *) extension …: NSFileProviderSearching` returning a `DriveSearchEnumerator` |
| `DomainInput` / the domain factory | SCR-0004 | nothing. Spec SCR-0004 clause 4 already sets `supportsStringSearchRequest = true` on macOS 26+; AC21 **asserts** that factory and adds no second registration path |
| `PageCursor` | SCR-0005 | nothing. Its store-spill + fixed-width-key path is what R11 uses when a Drive token exceeds 500 bytes |
| `ItemMapping`, `ItemIdentifier` | SCR-0005 | nothing |
| `FailureClassifier` / `Cause` | SCR-0018 | nothing. A 403 `userRateLimitExceeded` / 429 classifies to the existing non-fault `rateLimited` |
| `Backoff`, `TokenProvider`, `ExtensionStore` | SCR-0005/0002/0001 | nothing |

**Change:** `docs/TESTING.md` (the search row and its device lane).

## Prerequisites — apply before starting, not around

1. **`spec-SCR-0005`'s out-of-scope still reads "Spotlight (SCR-0013)" in full**, so R16's writer is
   disclaimed by both specs and owned by neither. Record the exception there (insert-if-absent,
   0005's mapper, never an update, never `signalEnumerator`) before writing it.
2. **SCR-0005's shared field mask must carry the six fields above** and its continuation-key store
   row must exist — `plan-SCR-0001`'s table list has no continuation table, and `plan-SCR-0005`
   clause 8 owes it. Search is the second consumer, not the owner.
3. **A counters row.** SCR-0001 has `errors` but no counter surface; the spec sanctions creating a
   minimal one. `SearchCounters`' shipped implementation writes `(domain_id, key, value)` in the
   shared store — add that to SCR-0001's schema rather than opening a second store here.

## Order

1. **`SearchPage` and its tests — first, because it is the only thing in this feature that can crash
   the extension process**, and nothing may hand an array to an observer before the slice exists.
   Everything after it delivers through it.
2. `SearchQuery` + the tokenizer oracle — the second-most-consequential file and the one whose
   failure is completely silent.
3. `SearchHit` (mapping, `.data` escape, nil-when-absent).
4. `SearchBudget`, `SearchCounters`.
5. `SearchItemInsert` against a temp store (AC12).
6. `SearchSession` over `SearchResultSink` — the concurrency criteria land here (AC7, AC15, AC16).
7. `SearchAvailability`, then the `@objc` shell and the conformance; the 14.0 build gate (AC13a).

## Tests (`Tests/AppCoreTests/Search/`)

Every bullet names what would go green while the feature is broken, because that is this feature's
characteristic failure.

- **AC4 — the crash bound.** Stub sink with `maximumResultsPerPage = 10`, stub Drive returning 50
  rows; assert **no single `deliver` call exceeds 10**. A test asserting only that 50 results
  arrived passes on one 50-row call — and that call takes the provider down on a device.
- **AC2 — the boolean, literally.** Assert the exact expression (whitespace-insensitive), and assert
  an `and` between the two `contains` clauses **fails**. "Contains a name match, a full-text match
  and `trashed = false`" is satisfied by the AND form, which is a silently empty search for every
  file matching one side.
- **AC3 — round trip.** `it's a "test" \ file` translates and re-tokenizes to the identical string;
  a fuzz set over quotes, backslashes, control characters and the empty string either round-trips or
  refuses to zero results. A translator that silently drops any query containing a quote passes a
  "never emits an unescaped `q=`" assertion while finding nothing.
- **AC5 — paging, two fixtures.** A 400-byte Drive token is emitted unchanged and is ≤ 500. A
  600-byte token still produces a **second `files.list`** through `PageCursor`'s opaque key. An
  implementation that always finishes with `nil` emits no page at all and passes a bare "every
  emitted page is ≤ 500 bytes".
- **AC12 — both halves, and (b) is the one that matters.** An absent identifier inserts one row that
  `item(for:)` then resolves; a hit on a **present** row leaves it **byte-identical**. An
  unconditional upsert passes (a) while nulling an enumerated row's checksums and derived
  `contentVersion`, after which SCR-0006 fetches against a version SCR-0005 would never emit.
- **AC10 — rate limiting is not an error.** A stubbed 429 and a stubbed `403 userRateLimitExceeded`
  each retry exactly once, then finish the page with zero results, request no further page, and
  increment the `rateLimited` class. Assert positively that `finishEnumerating(error:)` is **not**
  called and that `serverUnreachable` is never constructed — a test asserting only "the enumeration
  ended" passes on precisely the `DESIGN.md` violation R18 exists to forbid.
- **AC17 — the `min` table**, including `desiredNumberOfResults` of 0 and negatives, which are
  **omitted from the `min`**, not floored to 1 (review OQ6). A table that treats 0 as 1 passes the
  spec's superseded wording and under-fetches every time the system means "unspecified".
- **AC7 — the terminal flag, not the return.** A stub response that completes *after* `invalidate`
  delivers nothing, and the stub task recorded a cancellation. "No callback after `invalidate`
  returns" is not decidable under concurrency and would flake rather than fail.
- **AC14 / AC15 / AC16.** A spy over the whole extension surface records `fetchContents`, content
  policy and download requests — all three, because a test watching only `fetchContents` goes green
  on a path that sets a policy. The factory call issues no `files.list`. Two overlapping
  enumerations never hold two in-flight requests.
- **AC18 — the sentinel.** A distinctive query string appears **zero** times across every counter
  record, with a positive control that a known counter key *does* appear, so an empty diagnostics
  payload cannot pass.
- **AC19 / R25.** The store-write-failure branch ends with `nil` **and** increments the truncation
  counter. A healthy long token does not touch that counter — it pages.
- **R23 has no AC in the spec; add one.** Two credentials in the stub store; domain B's enumerator
  issues B's token and no request carries A's.
- **The review's `incompleteSearch` counter has no AC; add one.** `incompleteSearch=true` increments
  its counter, the page is still delivered, and no retry is issued with `corpora=user`.

## Boundaries stubbed, and why

| Boundary | Protocol | Stays unverified until |
|---|---|---|
| `NSFileProviderSearchEnumerationObserver` | `SearchResultSink` + recorder | a macOS 26 host — the real `maximumNumberOfResultsPerPage` is Apple's number, and the crash it guards can only be observed by causing it |
| Whether the system ever calls us at all | — | a device with a domain registered **with** the flag. This is the highest-likelihood way to ship this feature broken and only AC1 and AC21's device halves see it |
| `supportsStringSearchRequest` on a live domain | SCR-0004's factory | a device. It cannot be read back off a fetched domain, and re-`add` updates display name and hidden state only |
| Drive recall for the expression we emit | `DriveListing` recorder | a real account. Unit tests assert the `q=` we send; `name contains` is prefix-only on the name token and `fullText contains` matches whole tokens, and neither is assertable against a double |
| A never-enumerated identifier rendering in the system search UI | — | a device (AC1). A6's inference; if it fails, R16 grows into working-set signalling and the feature grows with it |
| Runtime non-conformance below macOS 26 | — | a macOS 14/15 host. Conformance is a compile-time fact — the gated form typechecks clean at `-target arm64-apple-macosx14.0` — and only its runtime availability is observable, which is why R2 is stated as behaviour |

## Carried decisions

EQ1 and OQ1–OQ6 are decided in the spec and the review and are not reopened: SCR-0004's factory sets
the flag at first `add`, re-`add` is not a migration, and **this plan never removes a live domain to
turn search on**. Until that factory sets it the feature fails closed — inert, with AC21 red —
rather than shipping a search that looks like it simply found nothing. `isDownloaded` /
`isDownloading` are not read anywhere on this path; they are ignored on a replicated extension
(`NSFileProviderItem.h`), which SCR-0006, SCR-0009 and SCR-0012 each carry too. A2's operators are
first-party and settled, so nothing here waits on "confirm at implementation time".

## Manual checklist — the device lane

Every item is `XCTSkip`ped in `apps/macos/Tests/AppCoreTests/Search/SearchDeviceLaneTests.swift`
with its reason named, and none of them gates merge. Together they are the reason this feature is
reported as **built, unconfirmed on device**: the unit suite proves that what we send and deliver is
right, and cannot prove that the system asks us at all.

1. **AC1 — a never-materialized item is findable.** macOS 26 host, signed build, registered domain,
   real Google account. Search for a distinctive term matching a file that has never been
   downloaded. Record the results screenshot, that the `fetchContents` spy saw nothing for it, and
   that it is still absent from `enumeratorForMaterializedItems` afterwards. If a never-enumerated
   identifier does *not* render, R16 grows into working-set signalling and the feature grows with it
   — do not build that first.
2. **AC21 device half — the domain is actually asked.** Register a domain on macOS 26 with a build
   carrying the factory change, then confirm `searchEnumerator(for:)` is invoked for a Finder or
   Spotlight query. A domain registered by an earlier build stays inert until its next genuine
   remove-and-re-add; this spec never removes a live domain to flip the flag.
3. **AC13a runtime half — macOS 14 and 15 launch normally.** The build gate covers the compile-time
   half on every `swift build`. Confirm launch and normal operation by hand, and confirm no UI
   anywhere implies Drive search on those hosts (R3).
4. **OQ1 — what a typing session actually costs.** Type a ten-character query against a real account
   and count the `files.list` calls. A3 (3 characters, 250 ms) and A4 (3,000 units/min) are
   constants and are tunable without a spec change; the ceiling that matters is the project's, not
   this user's.
5. **OQ4 — duplicates.** Note, alongside AC1, whether a *materialized* file appears once or twice in
   the results window. Both sources report the same identifier, which is what should let the system
   treat them as one item. Filtering the working set out of Drive results is the one-line fix if it
   does not — and it is not applied first, because a missing hit is the failure this feature exists
   to prevent.
