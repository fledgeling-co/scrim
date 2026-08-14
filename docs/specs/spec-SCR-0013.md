# SCR-0013 — Finding cloud-only files

**Status:** In Review — built 2026-08-15 (see Progress); the blocking question settled 2026-08-15 (see Decisions) · **Surface:** macos
**Pipeline:** native / device-gated · **Priority:** P2
**Brief:** `docs/features-to-triage/consumed/SCR-spotlight-search.md`
**Depends on:** SCR-0004 (domain registration), SCR-0005 (enumeration + local store), SCR-0002
(credentials). See Dependencies.

> **Review note (2026-08-15).** Adversarially reviewed **in-family** (Claude reviewing a
> Claude-written spec) because the out-of-family lane (`codex` / `gpt-5.6-sol`) is rate-limited
> until 2026-08-20. This is a logged downgrade: the same failure modes that produced the spec
> could survive the review. The review found one flatly false first-party claim (the domain
> search flag, below), a miscited quota source, and a protocol/value-type confusion — all of
> which were the *verified-against-the-SDK* parts of the document. Re-run out-of-family before
> this ships if the lane returns.

## Summary

Adopt `NSFileProviderSearching` on the replicated extension so a system search query is answered
from Drive's index rather than from the local Spotlight index. Cloud-only items become findable
without being materialized. The protocol is macOS 26.0+ and macOS-only, so the whole feature is
gated behind availability; on macOS 14 and 15 the product ships exactly as it does today with no
search affordance and no UI implying one exists.

Scope is the search path only: protocol conformance, the domain-level search opt-in, query
translation to a Drive `files.list` `q=` expression, paging, cancellation, a quota budget, and
resolving a returned identifier back to a real item. It does not touch enumeration (SCR-0005),
materialization (SCR-0006), or thumbnails (SCR-0012) — with one deliberate exception recorded in
R16, which writes item metadata into the store SCR-0005 owns.

## Context & evidence

**The API exists and the brief's own source was wrong about it.** `gemini.md` §3 is the only
backend to raise `NSFileProviderSearching`; it sources the claim from a Dropbox community forum
post and calls the OS "macOS 16 Tahoe" (`gemini.md` line 211, and `SYNTHESIS.md`'s backend table
marks the same weakness). Verified first-party instead, against
`MacOSX.sdk/System/Library/Frameworks/FileProvider.framework/Versions/A/Headers/NSFileProviderSearch.h`
on this machine (SDK 26.5, host macOS 26.6):

- `@protocol NSFileProviderSearching` declares one method,
  `searchEnumeratorForStringSearchRequest:` returning an `id<NSFileProviderSearchEnumerator>`.
- Availability is `FILEPROVIDER_API_AVAILABILITY_SEARCH` =
  `API_AVAILABLE(macos(26.0)) API_UNAVAILABLE(watchos, tvos) API_UNAVAILABLE(ios, macCatalyst)`
  (`NSFileProviderDefines.h:52`). Tahoe is macOS 26, not 16.
- `NSFileProviderStringSearchRequest` carries `query` ("a plaintext string, representing the query
  the user entered into the system search UI") and `desiredNumberOfResults`, documented as a hint.
- `NSFileProviderSearchEnumerationObserver` exposes `maximumNumberOfResultsPerPage`; the header
  states that returning more than this in a single page enumeration **crashes the extension
  process**. `finishEnumeratingUpToPage:` caps page data at 500 bytes — larger interrupts the
  enumeration. `finishEnumeratingWithError:` stops the system requesting further pages and the
  system does **not** retry.
- `NSFileProviderSearchEnumerator.invalidate` is called when the user changes the query or the
  system is done with the enumerator; the extension must cancel outstanding requests.
- `NSFileProviderSearchResult` is a **protocol**, not a class or struct, and every property is
  `readonly` — the extension supplies its own conforming type. It declares `itemIdentifier`,
  `filename`, `creationDate`, `contentModificationDate`, `lastUsedDate`, `contentType` (`UTType`)
  and `documentSize` (`NSNumber`). Nullable: `creationDate`, `contentModificationDate`,
  `lastUsedDate`, `documentSize`. Non-null: `itemIdentifier`, `filename`, `contentType`. The
  header states the identifier "should be usable on API calls from the
  `NSFileProviderReplicatedExtension` protocol".

**Conformance alone is NOT the opt-in — there is a domain flag, and it defaults to NO.**
`NSFileProviderDomain.h:279` declares
`@property (readwrite, assign) BOOL supportsStringSearchRequest FILEPROVIDER_API_AVAILABILITY_SEARCH;`,
documented as "Whether the system should use this domain's `NSFileProviderSearching` implementation
to support search experiences. **Defaults to NO.**" An extension that conforms to the protocol but
leaves the flag unset is never asked for results, and nothing in the API reports the mistake —
searches simply return no Drive hits. No Info.plist key and no entitlement for search appears in
the framework headers (`FileProvider.h:28` simply imports `NSFileProviderSearch.h`), but the domain
flag does, and it is load-bearing.

An earlier draft of this section asserted the opposite ("No Info.plist key, entitlement, or
`NSFileProviderDomain` flag for search appears anywhere in the framework headers") against the same
SDK. It was wrong, and it was the only claim in the document marked as first-party-verified that
would have shipped a silently dead feature. Recorded here rather than quietly deleted, because it
is the reason this spec's remaining "verified" claims deserve a second pass.

**Why local indexing cannot carry this.** `SYNTHESIS.md` lists Spotlight indexing semantics for
dataless items under "What nobody knows"; `claude-local.md` line 216 returns `MISSING_DATA` on
whether dataless items are indexed from enumerated metadata at all. `openai-gpt56.md` line 384
notes only that the system can materialize the *working set* in the background for Spotlight to
index — which is a subset, and materializing to make things findable is the outcome this feature
exists to avoid.

**The cost model.** `files.list` costs 100 quota units (`claude-local.md` line 28, citing Drive's
usage-limits guide; `SYNTHESIS.md` repeats it). The ceilings are 325,000 units/min/user and
1,000,000 units/min/project (`openai-gpt56.md` line 28 and its limits table at lines 489–490;
`claude-local.md` line 28 — both citing the same guide). Per user that is ~3,250 `files.list`/min —
a keystroke-rate query stream is affordable individually. The binding ceiling is the project budget
shared across the whole installed base: ~10,000 `files.list`/min across all users
(`claude-local.md` line 292 makes the same project-vs-user argument for polling). That is what the
budget clauses below defend.

> Note: `openai-gpt56.md` does **not** state the 100-unit `files.list` cost anywhere; only
> `claude-local.md` does. An earlier draft cited `openai-gpt56.md` lines 298–305 for the whole cost
> model — those lines are a table of recommended scheduler concurrency defaults and say nothing
> about quota. Both halves of that citation were wrong.

**Workspace files.** Google Docs carry no `md5Checksum`, `sha256Checksum` or `headRevisionId` and
`files.export` is capped at 10 MB (`SYNTHESIS.md`); Drive returns no `size` for them, which is why
`documentSize` is nullable and must be left nil rather than faked.

**Design.** `DESIGN.md` (repo root) line 87 — "the copy is about Drive and this Mac, never about
our sync engine" — and line 92, which classes rate limiting, automatic eviction and offline as
"normal operation", not faults. `DESIGN.md:96` ("What the interface must never imply") is the
governing rule for R3. No new mock exists for this feature and none is required; the feature has
no surface of its own.

## Requirements

1. The extension principal class conforms to `NSFileProviderSearching`, guarded by
   `@available(macOS 26.0, *)`, and the project continues to build and run with a deployment
   target of macOS 14. Conformance alone does not enable the feature — R22 is the other half.
2. The conformance is declared on an `@available(macOS 26.0, *)` extension so the Swift runtime
   does not report it below macOS 26, the protocol is weak-linked, and no search symbol is touched
   at launch on macOS 14 or 15. Stated as behaviour rather than as "does not conform", because
   conformance is a compile-time fact and only its runtime availability is observable. Every other
   code path behaves identically to the pre-feature build. Not assertable in this repo's harness
   on a macOS 26 host — AC13 covers the part that is.
3. No user-visible affordance, settings row, onboarding line or marketing claim asserts Drive
   search on a host below macOS 26.
4. `searchEnumeratorForStringSearchRequest:` returns immediately with an enumerator object and
   performs no network work on that call.
5. Every search `files.list` is issued with **`supportsAllDrives=true`,
   `includeItemsFromAllDrives=true`, `corpora=allDrives`, `spaces=drive`**, plus a `q=` expression
   matching on filename and full text and constraining to non-trashed items. Account scoping is
   **not** expressible in `q=`: the call is made with the credential bound to the requesting domain,
   and that is what confines results to the right account (R23).

   **The parameters are the correction; leaving them at their defaults searched the wrong corpus.**
   Drive defaults `corpora` to `user` and both `includeItemsFromAllDrives` and `supportsAllDrives`
   to `false`, and `files.list` "returns all files by default, including trashed files" — which is
   why the `trashed = false` term is load-bearing rather than tidy. But `corpora=user` is *not* the
   tree Finder shows: SCR-0005 clause 2 and SCR-0004 A1 put My Drive, every shared drive, and Trash
   under one account root, while SCR-0005 A2 excludes "Shared with me". Under the defaults, search
   would return Shared-with-me files that have **no Finder location at all**, and miss files the user
   can already see inside a Shared Drive container.

   An earlier out-of-scope line refused "shared-drive `corpora` expansion beyond whatever the domain
   already enumerates". That was the wrong refusal: shared drives *are* enumerated, so searching them
   matches the domain rather than expanding it. Google prefers `user` or `drive` over `allDrives`
   for efficiency and may set `incompleteSearch` on a large combined corpus — that is a paging
   concern for R11, not a reason to search a different tree from the one on screen.
6. Translation escapes the query before interpolation per Drive's query-string rules, and a query
   that cannot be safely escaped yields zero results rather than an unescaped expression.
   "Safely escaped" is defined operationally: the emitted expression, parsed by the translator's
   own tokenizer, must round-trip to exactly the original query string, and the tokenizer is the
   test oracle for AC3. Backslash and single-quote are the two characters Drive documents as
   requiring escapes; the escape set is confirmed against Drive's first-party guide alongside A2.
7. A query shorter than the minimum length (assumption A3) returns an immediate empty page and
   spends no quota.
8. The enumerator issues at most one in-flight `files.list` request at a time per enumerator.
9. Results are mapped onto an extension-owned type conforming to `NSFileProviderSearchResult`
   (the framework declares a protocol, not a constructible value), populated from the `files.list`
   response fields only. `documentSize` is nil when Drive returns no `size` (Workspace-native
   items); the other nullable fields — `creationDate`, `contentModificationDate`, `lastUsedDate` —
   are nil when absent rather than defaulted. `contentType` is non-null in the protocol, so a Drive
   MIME type with no `UTType` mapping falls back to `.data` rather than crashing or dropping the
   row.
10. **`didEnumerate(_:)`** — the Swift name; the ObjC selector `didEnumerateSearchResults:` is
    `@available(swift, obsoleted: 3, renamed: "didEnumerate(_:)")` and will not compile from Swift.
    The annotation lives in the framework's apinotes, not in the header text, so reading
    `NSFileProviderSearch.h` alone shows the ObjC spelling and nothing else; the compiler is the
    instrument that settles it. It is never called with more than
    `observer.maximumNumberOfResultsPerPage`
    results in a single page enumeration; the extension slices its own batch to that bound before
    delivering it. **This is the one loud failure in the feature** — exceeding that bound crashes the
    extension process, where every other way this feature can be wrong is silent.
11. The `nextPage` passed to `finishEnumeratingUpToPage:` is ≤ 500 bytes (the header's cap). Encode
    the Drive `nextPageToken` directly where it fits; **where it would not, reuse SCR-0005 clause 8**
    — persist the token in the shared store and put an opaque fixed-width key in the page. Ending
    with `finishEnumeratingUpToPage: nil` is reserved for a **store-write failure**, and that path is
    what R25's counter records.

    **Do not end a healthy search because a Drive token happens to be long.** An earlier draft ended
    the enumeration whenever the token would exceed the bound, and R25 then counted that as a
    successful truncation. Drive's `nextPageToken` has no documented length limit, so that rule makes
    search silently stop after page one for reasons the user cannot see or influence — and SCR-0005
    clause 8 already solved exactly this, for exactly this header sentence, using a store the project
    already has.
12. When Drive returns no `nextPageToken`, the enumeration finishes with
    `finishEnumeratingUpToPage:nil`.
13. `enumerateSearchResultsForObserver:startingAtPage:` resumes from a supplied page by decoding
    the stored page token, without re-issuing earlier pages.
14. `invalidate` cancels the in-flight `URLSession` task and any pending debounce timer. The
    header requires only that the extension "cancel any outstanding requests and cleanup
    resources"; the no-callback-after-invalidate rule below is **ours**, not the framework's, and
    is imposed because a late callback into a discarded observer is the likely shape of a crash.
    Stated so it can be asserted: the enumerator serialises all observer delivery onto one queue,
    `invalidate` sets a terminal flag on that queue, and any delivery scheduled after the flag is
    set is dropped. The assertion is "no observer method is invoked after the flag is set", not
    "after `invalidate` returns" — the latter is not decidable under concurrency.
15. The search path never calls `fetchContents`, never sets a content policy, and never requests
    a download; no item's materialization state changes as a result of a search.
16. A returned `itemIdentifier` is **the SCR-0005 clause 3 identifier** —
    `gdrive:<domainUUID>:<driveId-or-myDrive>:<googleFileId>`, with `driveId` taken from the File
    resource where present (it is "only populated for items in shared drives") and the `myDrive`
    sentinel otherwise. It resolves through `item(for:request:)`.

    Search `files.list` uses **SCR-0005's shared field mask**, not a narrower one of its own. The
    mask needed to *resolve* an item and the mask needed to *persist* one are different, and this
    clause writes `items` rows: a mask that omits `resourceKey`, `shared`/`ownedByMe` and the three
    thumbnail fields (`thumbnailLink`, `thumbnailVersion`, `hasThumbnail`) produces rows that satisfy
    every criterion here while SCR-0012 reads each of them as "no thumbnail" and SCR-0009 as
    "not shared". `docs/plans/plan-SCR-0005.md` carries the contract and `spec-SCR-0001.md` the
    consolidated column table; both say the same thing — **any writer of `items` sends the shared
    mask**. Every field in it is free to request. An earlier form of this clause listed
    `nextPageToken, incompleteSearch, files(id,name,mimeType,size,createdTime,modifiedTime,viewedByMeTime,parents,driveId,version,md5Checksum,headRevisionId,trashed)`,
    which is correct for resolution and short for persistence; the search-specific additions
    (`nextPageToken`, `incompleteSearch`) are added to the shared mask rather than replacing it.

    If the identifier is **absent** from the store, the extension inserts one `items` row — same
    `(domain_id, file_id)` key and the same version derivation as SCR-0005 clause 5 (and SCR-0011
    clauses 10–11 for Workspace-native items) — and then delivers the result. If the identifier is
    **present**, search delivers against the stored row and **writes nothing**. Search never
    overwrites an enumerated row and never calls `signalEnumerator`.

    **Four things were wrong with the earlier wording and one of them corrupts data silently.**
    (a) It never said the identifier was SCR-0005's form; a raw Drive `id` is not usable, because
    `item(for:)` and SCR-0006's `fetchContents` key the store by that form. (b) It specified no
    `fields` mask, and Drive's default for `files.list` returns only `kind, id, name, mimeType,
    resourceKey` — so the row it persisted lacked the parents, sizes, times and version tokens that
    SCR-0001 R5 and SCR-0006 clause 8 read, producing a row `item(for:)` can resolve and
    `fetchContents` cannot open. (c) It said "persists the metadata" unconditionally, so a search hit
    on an **already-enumerated** item would upsert that default list over a row holding real
    checksums, parents and a derived `contentVersion` — nulling them, after which SCR-0006 returns a
    `contentVersion` that is not the one SCR-0005 clause 5 would emit. (d) It named none of the
    schema contract it was writing into, while this spec's own out-of-scope line disclaims changes to
    enumeration and SCR-0005's disclaims Spotlight — so the exception belonged to neither spec. An
    extension-role write to `items` is legal (SCR-0001 R4); it just has to be a specified insert
    rather than a silent fork of the enumeration writer.
17. Search requests are counted against a per-domain token bucket sized in `files.list` quota
    units (assumption A4). When the bucket is empty the enumerator finishes the current page with
    no results rather than queueing.
18. A Drive `403 userRateLimitExceeded` or `429` is retried **once** inside
    `enumerateSearchResults`, using SCR-0005 clause 23's backoff capped at the remaining debounce
    window, then ends the page with **zero results** — R17's existing non-fault shape — and
    increments the rate-limit diagnostics class (SCR-0001 clause 12 / SCR-0018). It does **not** call
    `finishEnumeratingWithError:` and does **not** use `serverUnreachable`. Auth failures stay on R19
    (`notAuthenticated`).

    **An earlier draft surfaced `serverUnreachable` here and cited `DESIGN.md` as its reason, which
    is the opposite of what that document says.** `DESIGN.md`: rate limiting, automatic eviction and
    offline "are normal operation. Presenting them as errors generates support load for a system
    working correctly." Every neighbouring spec already agrees — SCR-0005 clauses 23–24 back off and
    "report no error to the system or the user", and SCR-0009 clause 8 excludes rate limiting from
    needs-attention. The name is also simply false: nothing is unreachable when Drive answers with a
    quota response. Note that SCR-0006 maps the same statuses to a transient class on a *different*
    protocol whose header retries it; the search header explicitly does not — "The system will not
    retry in case of an error" — so the same Drive status must be handled differently here, and
    copying the fetch path's mapping is what produced this defect.
19. An expired or unauthorised credential ends the enumeration via `finishEnumeratingWithError:`
    with `NSFileProviderError.Code.notAuthenticated`, and the search path does not itself trigger a
    re-auth prompt, present UI, or write to the credential store — re-auth is SCR-0002's path,
    reached by the user, not by a background search.
20. All query translation, escaping, paging, result mapping and budget accounting live in the
    UI-free `AppCore` SPM target so they are exercisable under `swift test`
    (`docs/TESTING.md` harness map); the protocol conformance is a thin shell over them.
21. Search activity is recorded in the existing diagnostics counters as query count and quota
    units spent, with the query string itself never logged.
22. On macOS 26+, every `NSFileProviderDomain` is constructed with
    `supportsStringSearchRequest = true` **before the first
    `NSFileProviderManager.add(_:)`**. The property defaults to `NO`, and conformance without it is a
    silent no-op — search that looks like it works and simply finds nothing.

    **Re-`add` is not a migration path for this flag.** `NSFileProviderManager.h`: *"If a domain with
    the same identifier already exists, `addDomain` will update the display name and hidden state of
    the domain and succeed."* That list is exhaustive and does not include this property. Mutating it
    on a fetched domain does nothing either, since SCR-0004 already records that
    `NSFileProviderDomain` is an immutable snapshot. So an earlier draft's "domains registered by an
    earlier build must reach the same state on upgrade" named a mechanism that does not exist.

    **Construction is SCR-0004's**, which owns the factory and every `add` call site (its A3 forbids
    the extension from calling `add` at all). This spec's AC21 asserts the factory sets the flag; it
    does not introduce a second registration path. A domain already registered without it stays inert
    until the next genuine remove-and-re-add — account removal, or SCR-0004's repair path — and **this
    spec never removes a live domain to flip it**, which would be a destructive operation performed to
    enable a search feature.
23. The `files.list` call for a search is issued with the OAuth credential bound to the domain that
    owns the enumerator. A domain whose credential is missing takes the R19 path rather than
    falling back to any other domain's credential.
24. The `files.list` `pageSize` sent to Drive is `min(observer.maximumNumberOfResultsPerPage,
    request.desiredNumberOfResults, driveMaxPageSize)` where `driveMaxPageSize` is 1,000 — with
    **a `desiredNumberOfResults` of zero or less dropped from the `min` entirely, not floored to 1**.
    It is documented as a hint and "the extension may return more", so a non-positive value means
    *no hint given*; flooring it to 1 turns "no preference" into a one-row page and makes every
    search a page-at-a-time walk. Requesting more rows than the
    observer will accept spends quota on rows R10 then discards; `desiredNumberOfResults` is the
    header's own hint for exactly this and is otherwise unused by the spec. R10's slicing remains
    the backstop, because `maximumNumberOfResultsPerPage` is read per enumeration and may be
    smaller than the page Drive already returned — and because exceeding it is the one failure in
    this feature that is loud: it crashes the extension process.
25. Ending an enumeration early because a page token would exceed the 500-byte bound (R11) is
    recorded in diagnostics as a distinct counter, not silently. The user-visible effect is a
    truncated result set, and it must be attributable.
26. No search code path performs disk I/O outside the shared App Group container, and result
    mapping buffers at most one Drive page in memory at a time — the extension has no documented
    memory ceiling and `SYNTHESIS.md` ("What nobody knows") directs designing as though one exists.

## Acceptance criteria

Every AC below is a `swift test` unit assertion against `AppCore` unless marked **[device]**.
A device AC is a manual, recorded check on a macOS 26 host; it gates ship, not merge, and it is
not automatable in this repo's harness (`docs/TESTING.md` — the macOS lane is XCTest over SPM
`AppCore`, with no UI or extension-host runner).

- **AC1** **[device]** — On a macOS 26 host with a registered domain, a system search for a
  distinctive term returns a Drive item that has **never been materialized**; the `fetchContents`
  spy records zero invocations for it (AC14); and the item is still **absent from
  `enumeratorForMaterializedItems`** afterwards. Recorded as the search-result screenshot plus those
  two observations.

  **The `isDownloaded` half is deleted because it cannot fail.** The header: *"When using
  `NSFileProviderReplicatedExtension`, downloaded and downloading are ignored, as they can be
  inferred from the result of calls to `fetchContentsForItemWithIdentifier`."* SCR-0004 clause 1
  requires a replicated extension, and SCR-0009 clause 5 struck the same mechanism for the same
  reason. Asserting an ignored property proves nothing about datalessness.
- **AC2** — A unit test asserts the translator turns `report q3` into a `q=` expression that is the
  **union** of a filename match and a full-text match, ANDed with the non-trashed constraint — i.e.
  `(name contains '…' or fullText contains '…') and trashed = false`. **The boolean is asserted
  explicitly, not left to "shape".** An earlier form asked only that the expression *contain* a
  filename match, a full-text match and a non-trashed constraint, which both of these satisfy:

      (name contains 'report q3' and fullText contains 'report q3' and trashed = false)
      (name contains 'report q3' or  fullText contains 'report q3' and trashed = false)

  The AND form is a **silent empty search** for every file that matches only one side — precisely
  the brief's acceptance sketch. The operator spellings were already first-party; what was actually
  open was the boolean, and Google's own examples combine `name` and `fullText` with explicit
  `and` / `or` / `not`.
- **AC3** — A unit test asserts `it's a "test" \ file` survives a translate-then-tokenize round
  trip back to the identical string (the R6 oracle). A fuzz case over control characters, quotes,
  backslashes and the empty string asserts the same round-trip property or an explicit
  zero-results refusal — never an expression that fails to round-trip.
- **AC4** — A test drives the enumerator against a stub observer whose
  `maximumNumberOfResultsPerPage` is 10 with a stub Drive returning 50 rows, and asserts no single
  `didEnumerate(_:)` call exceeds 10.
- **AC5** — A test asserts every emitted `nextPage` is ≤ 500 bytes **over a fixture that forces at
  least two pages**, so at least one non-`nil` `nextPage` is actually emitted; without that, an
  implementation that always finishes with `nil` emits no page at all and passes vacuously. A second
  fixture whose **raw Drive token exceeds 500 bytes** must still produce a second `files.list` via
  the opaque store key (R11) rather than ending the search.
- **AC6** — A test asserts a two-page stub result set resumes on the second page with the recorded
  `nextPageToken` and issues exactly two `files.list` calls.
- **AC7** — A test asserts that after the R14 terminal flag is set, no observer method is invoked,
  including for a stub response that completes after `invalidate` was called; and that the stub
  `URLSession` task recorded a cancellation.
- **AC8** — A test asserts a query below the minimum length issues zero `files.list` calls and
  finishes with an empty page.
- **AC9** — A test asserts an exhausted budget finishes the page with zero results and zero
  `files.list` calls.
- **AC10** — A test asserts a stubbed `429` and a stubbed `403 userRateLimitExceeded` each retry
  exactly once, then finish the page with **zero results and no error**, request no further page, and
  increment the rate-limit diagnostics counter. It asserts specifically that
  `finishEnumeratingWithError:` is **not** called and that `serverUnreachable` never appears —
  presenting normal rate limiting as an error is the `DESIGN.md` violation R18 now forbids, and the
  old criterion required it.
- **AC11** — A test asserts a row with **no `size`** maps to a nil `documentSize`, and a row with no
  `createdTime` maps to a nil `creationDate` rather than a substituted date. The nil-when-absent
  mapping is unchanged, but **a Workspace-native row is no longer the right fixture for it**:
  Google's current File schema says `size` is "Size in bytes of blobs **and Google Workspace editor
  files**. Won't be populated for files that have no size, like shortcuts and folders." The corpus
  this spec followed said otherwise. Use a shortcut or a folder as the no-size fixture. The test must
  also run against the R5 field mask rather than the default field set, or it only exercises the
  default-list hole.
- **AC12** — Two halves. (a) A search result identifier for an item **absent** from the local store
  is persisted as one row with the SCR-0005 clause 3 identifier form, and `item(for:)` subsequently
  resolves it. (b) A search hit on an item **already present** leaves that row **byte-identical** —
  the assertion that catches R16's old unconditional upsert, which would have nulled an enumerated
  row's checksums and derived `contentVersion` and left SCR-0006 fetching against a version SCR-0005
  would never have emitted.
- **AC13** — Two halves, because the runtime half cannot be run on this machine (host is macOS
  26.6): (a) `xcodebuild` with `MACOSX_DEPLOYMENT_TARGET=14.0` succeeds and the build is a gate,
  not a claim; (b) the availability decision is factored into a pure `SearchAvailability` value in
  `AppCore` that takes the host version as a parameter, and a test asserts it reports unavailable
  for 14.0 and 15.x and available for 26.0 — the `@available` guard in the extension then has one
  branch and no untestable logic behind it. A **[device]** check on a macOS 14 or 15 host before
  ship confirms launch and normal operation; nothing in the automated suite can prove that.
- **AC14** — A test over the search path asserts `fetchContents` is never invoked, no content
  policy is set, and no download is requested, against a stub extension surface that records every
  call (covers all three prohibitions in R15, not only the first).
- **AC15** — A test asserts `searchEnumeratorForStringSearchRequest:` returns an enumerator without
  issuing any `files.list` call and without awaiting anything (R4).
- **AC16** — A test asserts that two overlapping `enumerateSearchResultsForObserver:` calls on one
  enumerator never produce two simultaneous in-flight `files.list` requests (R8).
- **AC17** — A test asserts the emitted `pageSize` equals
  `min(maximumNumberOfResultsPerPage, desiredNumberOfResults, driveMaxPageSize)` across a table of
  values including 0 and negatives, and is never below 1 (R24).
- **AC18** — A test asserts a search that spends quota increments the query-count and units-spent
  counters by the expected amounts, and that no diagnostics record produced by the search path
  contains any substring of the query — asserted with a distinctive sentinel query string (R21).
- **AC19** — A test asserts the R11 over-500-byte branch ends the enumeration *and* increments the
  truncation counter (R25).
- **AC20** — A test asserts a missing or expired credential finishes with
  `NSFileProviderError.Code.notAuthenticated`, and that the stub credential store recorded no write
  and the stub UI surface recorded no prompt (R19).
- **AC21** — A test asserts the domain registration path sets `supportsStringSearchRequest` to
  `true` on macOS 26+ and leaves the domain untouched below it (R22). **[device]** — a macOS 26
  host confirms a registered domain reports the flag set.

## Out of scope

- Any change to enumeration, the sync anchor, or `changes.list` (SCR-0005).
- Materialization, content policy or pinning behaviour (SCR-0006, SCR-0015).
- Thumbnails or previews for search results (SCR-0012).
- ~~Shared-drive `corpora` expansion beyond whatever the domain already enumerates.~~ **Withdrawn** — shared drives are already enumerated, so R5 searches them; see R5.
- Search over Google Docs body content beyond what Drive's own full-text operator returns; no
  export, no local indexing.
- A Scrim-owned search UI in the menu bar or settings.
- Backporting search to macOS 14/15 by any other mechanism.

## Assumptions

- **A1** — The opt-in is two things: conformance to `NSFileProviderSearching` **and**
  `NSFileProviderDomain.supportsStringSearchRequest = true`, which defaults to `NO`
  (`NSFileProviderDomain.h:279`). No Info.plist key and no entitlement for search appears in the
  shipping SDK headers; if one turns out to be required it is an additive change to the extension
  target. Superseded the earlier assumption that conformance alone sufficed — see EQ1 for the part
  that remains open.
- **A2** — Drive's `q=` operators for this purpose are `name contains`, `fullText contains` and
  `trashed = false`. The research corpus names only `files.list` with a `q=` parameter
  (`gemini.md` §3) and does not enumerate operators, so the exact expression is confirmed against
  Drive's first-party "Search for files and folders" guide at implementation time, not from the
  reports.
- **A3** — Minimum query length is 3 characters, and the enumerator debounces 250 ms before
  issuing its first request so a query the user is still typing is cancelled by `invalidate`
  before it spends quota. Both are constants, tunable without a spec change.
- **A4** — The per-domain budget defaults to 3,000 quota units/minute (30 `files.list` calls),
  roughly 1% of the 325,000 units/min/user ceiling, leaving enumeration and change polling their
  share. Tunable constant.
- **A5** — One search enumerator serves one domain; a multi-account user's queries fan out across
  domains by the system, not by us.
- **A6** — Search results are deliverable for items the local store has never seen; the header's
  requirement is only that the identifier be resolvable through the extension's own API. This is an
  inference from the header's wording, not a documented guarantee, and open question 3 is the test
  that would falsify it. R16 and AC12 rest on it.

## Decisions

Settled 2026-08-15 by out-of-family review (`docs/reviews/review-SCR-0013.md`).

- **EQ1 — who sets `supportsStringSearchRequest`, and what happens to existing domains?**
  **SCR-0004 sets the flag on the `NSFileProviderDomain` at its first `add()`, on macOS 26+ only.**
  A re-`add` does **not** migrate it: `addDomain` is documented to update "the display name and hidden
  state" and nothing else, and there is no manager setter for this flag. This spec therefore never
  removes and re-adds a live domain to turn search on — that would be a destructive operation to
  enable a search feature.

  Until SCR-0004's domain factory sets it, **this feature fails closed**: search is inert and AC21
  fails, rather than shipping a silent no-op that looks like search simply finding nothing. The
  upgrade case does not exist yet — `apps/macos/project.yml` had no extension target when this was
  decided, so there is no install carrying a registered domain — which makes it a future SCR-0004
  concern rather than a migration this spec must design.

## Essential questions

**EQ1 (blocking).** Who sets `supportsStringSearchRequest`, and what happens to a domain that was
already registered before this feature shipped? The property is `readwrite` on the
`NSFileProviderDomain` object, but a domain is registered with the system by
`NSFileProviderManager.add(_:)`, and `SYNTHESIS.md` records that at least one domain property
(`testing-mode`) is fixed at `add()` and cannot be changed without removing the domain. If search
is the same, enabling it for an existing user means removing and re-adding their Finder location —
which is SCR-0004's territory, is user-visible, and may re-trigger a full enumeration. Three
readings, and they produce different work:

1. The flag is mutable on a registered domain → SCR-0013 owns a one-line upgrade step.
2. The flag is fixed at `add()` → SCR-0004 owns it, SCR-0013 depends on that change, and someone
   has to decide whether existing installs get search at all before their next domain reset.
3. It is mutable but re-registration is needed for the system to notice → a migration with a
   visible cost that needs a product decision.

Reading 1 is the cheapest guess and the one I would take on a coin flip, but the evidence for the
`testing-mode` precedent points the other way, and the difference between (1) and (2) moves work
into another spec. Resolvable empirically on this machine — register a domain, flip the flag, query
— and that measurement should happen before planning rather than during it.

## Open questions — none remain open

Kept as the record of what was asked and why: all were decided by the out-of-family review; the one that blocked this spec is written out under **Decisions** above, and the rest are decided with their reasoning in `docs/reviews/review-SCR-0013.md` §Job 2. **Nothing below blocks planning or
implementation.** Where a decision and the text beneath it disagree, the decision wins.

### As originally asked

1. What is the rate-limit exposure in practice — how many `files.list` calls does one typing
   session actually produce once the system's own coalescing and our debounce both apply? Measure
   on device before tuning A3/A4.
2. Does the system call `searchEnumeratorForStringSearchRequest:` per keystroke, or does it
   coalesce before reaching the extension? The header documents `invalidate` on query change,
   which implies per-query enumerators, but not the rate.
3. Do results delivered for never-enumerated items appear correctly in the Finder search results
   window, or does the system require the item to already exist in the working set?
4. Does answering search from Drive suppress or duplicate the local Spotlight index's own hits for
   items that *are* materialized?
5. Is `NSFileProviderSearching` reachable from Spotlight proper, or only from the Finder search
   bar scoped to the domain? `SYNTHESIS.md` asserts it "lets Spotlight query cloud-only items
   through the provider" with no first-party citation for the Spotlight half; the header says only
   "the system search UI". The brief's title assumed Spotlight; this spec deliberately does not.
6. Does `desiredNumberOfResults` bear any relation to what the UI will actually display, or is it
   arbitrary? R24 uses it as a page-size ceiling on the assumption it is meaningful; if the system
   passes a constant, the ceiling is really `maximumNumberOfResultsPerPage` alone.

## Dependencies

None of the surfaces this spec calls "existing" exist yet. Verified 2026-08-15:
`apps/macos/project.yml` declares one target (`Scrim`, the app) and no File Provider extension;
`apps/macos/Sources/AppCore/` contains only a stub `AppCore.swift`; every entry in
`docs/features-to-triage/LEDGER.md` is at status `Triaging`.

- **SCR-0004** — the extension target, the principal class, and `NSFileProviderDomain` registration
  that R1, R22 and R23 attach to. EQ1 may move R22 into this spec entirely.
- **SCR-0005** — the local store and the `item(for:request:)` path R16 and AC12 write to and read
  from. R16 is the one place this feature writes into SCR-0005's territory; that boundary needs
  agreeing rather than assuming.
- **SCR-0002** — the per-domain OAuth credential R23 and R19 depend on.
- **SCR-0018 / diagnostics** — the counters R21 and R25 increment. If no counter surface exists at
  implementation time, this spec creates a minimal one rather than dropping R21.

Planning this before SCR-0004 and SCR-0005 have plans means planning against interfaces that do not
exist. That is workable if the plan states the assumed signatures explicitly; it is not workable
silently.

## Risks

- **Silent no-op from the domain flag.** `supportsStringSearchRequest` defaults to `NO`
  (`NSFileProviderDomain.h:279`). A build that conforms to the protocol, passes every unit test in
  this spec, and never sets the flag ships a feature that is simply never invoked, with no error
  anywhere. Only AC1 and AC21's device half catch it. This is the highest-likelihood way to ship
  SCR-0013 broken, and it is the failure the original spec's evidence section actively argued
  could not happen.
- **In-family review.** This spec's SDK-verified claims were checked by the same model family that
  wrote them (see the note at the top). Three of the errors found were in exactly the passages
  marked as first-party-verified. Treat the remaining unmarked assertions with the same suspicion.
- **Extension crash from an oversized page.** The header states plainly that exceeding
  `maximumNumberOfResultsPerPage` crashes the extension process — a Drive page size larger than the
  observer's bound would take the whole provider down. R10, R24 and AC4 exist for this and must not
  be weakened.
- **Scope creep into SCR-0005.** R16 persists `files.list` metadata into the shared store. The
  brief asks for four things and this is not among them; it exists because A6 says results must
  resolve, and it writes into another spec's territory on the strength of an unverified inference.
  If open question 3 resolves badly it grows further (see below).
- **Project-wide quota exhaustion.** The 1,000,000 units/min project ceiling is shared across every
  Scrim user; a debounce regression turns keystrokes into project-wide `403`s that degrade
  enumeration for users who never searched (`claude-local.md` line 292).
- **Unverified query syntax.** A2 is not established by the research corpus. Shipping a wrong
  operator yields silently empty searches rather than an error.
- **Unknown system behaviour for unseen items.** If open question 3 resolves badly, R16 grows from
  a metadata upsert into a working-set signalling problem, which changes the size of the feature.
- **Availability gating errors.** The framework is macOS 26.0+ and macOS-only; a missing
  `@available` guard is a launch-time crash on the macOS 14 target the rest of the product ships to.
- **Weak provenance in the source brief.** The only backend that raised this API got both the
  version and the sourcing wrong (`SYNTHESIS.md`; the offending row is `gemini.md` line 211, a
  Dropbox community forum post). Everything above is from the SDK header on this machine; anything
  not verifiable there is an assumption or an open question, deliberately — and the header pass
  itself missed `supportsStringSearchRequest` on the first attempt, so "verified against the SDK"
  means "grepped one header", not "read the framework".

## Progress — built 2026-08-15

**Status:** In Review · branch `scr-0013-search` · gate green
(`pnpm install --frozen-lockfile` + `turbo run typecheck build --force`, 5/5 tasks, 0 cached;
`swift build` + `swift test` → **Executed 452 tests, with 21 tests skipped and 0 failures**,
against a base-of-branch (`6548ba3`) baseline of 375 / 16 / 0. No test present at the baseline is
absent here — the two lists were diffed, not eyeballed).

### Where it lives

| Layer | Files |
| --- | --- |
| Pure search | `apps/macos/Sources/AppCore/Search/` — `SearchAvailability`, `SearchQuery`, `SearchHit`, `SearchPage` (+ `SearchPageCursor`), `SearchBudget` (+ `SearchBudgetKeeper`), `SearchCounters`, `SearchResultSink`, `SearchItemInsert`, `SearchSession` |
| Drive boundary | `DriveListing.searchFiles(_:)` + `DriveSearchRequest`; `DriveClient` applies `corpora=allDrives`, `spaces=drive` and the shared field mask once |
| Extension shell | `apps/macos/Sources/FileProviderExtension/Search/DriveSearchEnumerator.swift` and the `@available(macOS 26.0, *)` `NSFileProviderSearching` conformance in `FileProviderExtension.swift` |
| Schema | `counters` (schema **v2**, the first forward migration) — `Migrations.swift`, `CounterRecord` / `CounterKey`, `StoreReading.counter(_:)`, `ExtensionStoring.incrementCounter(_:)` |
| Domain opt-in | `FileProviderDomainManager.makeDomain(identifier:displayName:useTestingMode:)` (SCR-0004's factory) |

### Acceptance criteria

| AC | State | Where |
| --- | --- | --- |
| AC1 never-materialized item is findable | **partial [device]** | `SearchDeviceLaneTests.testAC1…` — needs a macOS 26 host, a signed build, a registered domain and a real account |
| AC2 the boolean, literally | met | `SearchQueryTests` — the exact expression, plus `shape(of:)` over the AND form as the control that the checker can fail |
| AC3 escape round trip | met | `SearchQueryTests` — the awkward query and a 16-case fuzz set; refusal is decided by the round trip rather than a denylist |
| AC4 the crash bound | met | `SearchPageTests` (slicing) and `SearchSessionTests` (50 rows against a bound of 10 → five deliveries, none over 10) |
| AC5 ≤ 500 bytes over a two-page fixture | met | `SearchSessionTests` — a 400-byte token inline and a 900-byte token through the store spill, both producing a second `files.list` |
| AC6 resume, exactly two calls | met | `SearchSessionTests.testATwoPageResultSetEmitsANonNilPageAndResumesFromIt` |
| AC7 terminal flag + cancellation | met | `SearchSessionTests` — the double holds the request open until cancelled, so `invalidate` lands mid-call |
| AC8 short query, zero calls | met | `SearchSessionTests` + `SearchQueryTests` |
| AC9 exhausted budget | met | `SearchSessionTests` — frozen clock, bucket too small for one call |
| AC10 rate limiting is not an error | met | `SearchSessionTests` — 429 and 403 `userRateLimitExceeded`, one retry each, no `finishEnumeratingWithError`, plus the success-on-retry case so the retry is a retry |
| AC11 nil-when-absent | met | `SearchHitTests` — a folder and a shortcut as the no-size fixtures (not a Workspace doc, per the corrected schema), and the mask asserted alongside |
| AC12 insert-if-absent, byte-identical otherwise | met | `SearchSessionTests` — the (b) half feeds a default-field-set row at an enumerated row and asserts the whole `Item` unchanged |
| AC13a 14.0 build gate | met (build) / **partial [device]** (runtime) | `swift build` is the gate; `SearchGatingScanTests` pins the target and the `@available` guards. Launch on macOS 14/15 is unrun — this machine is 26.6 |
| AC13b availability value | met | `SearchAvailabilityTests` — 14.0, 14.7, 15.0, 15.6, 26.0, 26.6, 27.0 |
| AC14 nothing materializes | met | `SearchSessionTests` — no transfer row, `is_materialized` unchanged, working set empty |
| AC15 returns without a call | met | `SearchClientTests.SearchExtensionSurfaceTests` — the real principal class, on this macOS 26 host |
| AC16 one in flight | met | `SearchSessionTests` — the double holds each call 20 ms and records peak concurrency |
| AC17 the `min` table | met | `SearchPageTests` — 8 rows including 0 and negatives, dropped from the `min` rather than floored |
| AC18 counters, never the query | met | `SearchSessionTests` — a sentinel query, a positive control that a known key does appear, and a per-fragment sweep |
| AC19 truncation counted | met | `SearchSessionTests` — a tombstoned domain makes the spill fail, plus the healthy-long-token control |
| AC20 `notAuthenticated`, no prompt, no write | met | `SearchSessionTests` — both the `DriveFailure` and the `AuthError` route, with a credential-store recorder that carries its own positive control |
| AC21 the domain flag | met (factory) / **partial [device]** | `SearchAvailabilityTests` asserts the object the factory hands `add`, with a bare-domain control proving the framework default is NO. That the system *kept* it is only observable on a device |
| R23 credential binding | met | `SearchClientTests` — the `Authorization` header on the wire, per domain |
| `incompleteSearch` (review's addition) | met | `SearchSessionTests` — counted, still delivered, and not retried against a narrower corpus |

### Decisions taken during the build

- **SCR-0004's factory did not set `supportsStringSearchRequest`**, though its own clause 4 requires
  it. Added there rather than here, with domain construction split out of `add` so there is
  something to assert: the property cannot be read back off a registered domain. Without this the
  feature would have shipped inert, which is exactly the failure the spec's Risks section names.
- **`createdTime` and `viewedByMeTime` joined SCR-0005's shared field mask.** R16 says search sends
  the shared mask, and the shared mask carried neither — so `creationDate` and `lastUsedDate` would
  have been nil on every result, with AC11 green either way. Widening costs nothing.
- **`UTType(mimeType:)` does not return nil for an unknown type.** Measured against SDK 26.5: it
  synthesises a *dynamic* type (`dyn.…`) that is declared nowhere and has no icon, so the `?? .data`
  escape R9 asks for never fires. The mapping filters on `isDynamic` instead, and the test carries a
  control asserting that Google's own MIME types really do produce a dynamic type.
- **A transient failure takes the rate-limit shape, not the error shape.** R18 covers 403/429
  explicitly; a 500 is not named. `DESIGN.md` classes offline as normal operation and the search
  header does not retry an error, so a transient failure ends the page with zero results and a
  `searchFailed` counter rather than reaching `finishEnumeratingWithError:`.
- **A `maximumNumberOfResultsPerPage` of zero delivers nothing and spends no quota.** Any non-empty
  delivery to an observer advertising a bound of zero is the documented crash, so an empty page is
  the only answer that is not fatal.
- **Overlapping enumerations serialise rather than being refused.** R8 is "at most one in-flight
  `files.list` per enumerator"; chaining answers both calls without ever holding two.
