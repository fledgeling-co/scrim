# SCR-0013 — Finding cloud-only files

**Status:** Needs input (1 blocking question — see Essential questions) · **Surface:** macos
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
2. On macOS 14 and 15 the extension does not conform to `NSFileProviderSearching` and every other
   code path behaves identically to the pre-feature build.
3. No user-visible affordance, settings row, onboarding line or marketing claim asserts Drive
   search on a host below macOS 26.
4. `searchEnumeratorForStringSearchRequest:` returns immediately with an enumerator object and
   performs no network work on that call.
5. Query translation converts `request.query` into a Drive `files.list` `q=` expression that
   matches on filename and full text, and always constrains to non-trashed items in the domain's
   own account.
6. Translation escapes the query before interpolation: backslash and single-quote are escaped per
   Drive query-string rules, and a query that cannot be safely escaped yields zero results rather
   than an unescaped expression.
7. A query shorter than the minimum length (assumption A3) returns an immediate empty page and
   spends no quota.
8. The enumerator issues at most one in-flight `files.list` request at a time per enumerator.
9. Results are converted to `NSFileProviderSearchResult` values populated from the `files.list`
   response fields only; `documentSize` is nil when Drive returns no `size` (Workspace-native
   items), and `contentType` is derived from the Drive MIME type.
10. `didEnumerateSearchResults:` is never called with more than `observer.maximumNumberOfResultsPerPage`
    results in a single page enumeration; the extension slices its own batch to that bound before
    delivering it.
11. The `nextPage` passed to `finishEnumeratingUpToPage:` encodes the Drive `nextPageToken` and
    serialises to 500 bytes or fewer; a token that would exceed the bound ends the enumeration
    with `finishEnumeratingUpToPage:nil` rather than being truncated.
12. When Drive returns no `nextPageToken`, the enumeration finishes with
    `finishEnumeratingUpToPage:nil`.
13. `enumerateSearchResultsForObserver:startingAtPage:` resumes from a supplied page by decoding
    the stored page token, without re-issuing earlier pages.
14. `invalidate` cancels the in-flight `URLSession` task and any pending debounce timer, and no
    observer callback is made after `invalidate` returns.
15. The search path never calls `fetchContents`, never sets a content policy, and never requests
    a download; no item's materialization state changes as a result of a search.
16. A returned `itemIdentifier` resolves through the extension's existing `item(for:request:)`
    path. Where a search result names an item the local store has not enumerated, the extension
    persists the metadata returned by `files.list` before delivering the result.
17. Search requests are counted against a per-domain token bucket sized in `files.list` quota
    units (assumption A4). When the bucket is empty the enumerator finishes the current page with
    no results rather than queueing.
18. A Drive `403 userRateLimitExceeded` or `429` response ends the enumeration via
    `finishEnumeratingWithError:` with an `NSFileProvider` error, and the failure is recorded as
    rate limiting — which `DESIGN.md` classes as normal operation, not a fault.
19. An expired or unauthorised credential ends the enumeration via `finishEnumeratingWithError:`
    with `NSFileProviderError.notAuthenticated`, and does not itself trigger a re-auth prompt.
20. All query translation, escaping, paging, result mapping and budget accounting live in the
    UI-free `AppCore` SPM target so they are exercisable under `swift test`
    (`docs/TESTING.md` harness map); the protocol conformance is a thin shell over them.
21. Search activity is recorded in the existing diagnostics counters as query count and quota
    units spent, with the query string itself never logged.

## Acceptance criteria

- **AC1** — On a macOS 26 host, a system search for a distinctive term returns a Drive item that
  has never been materialized, and `isDownloaded` for that item is still false afterwards.
- **AC2** — A unit test asserts the translator turns `report q3` into a `q=` expression containing
  a filename match, a full-text match and a non-trashed constraint.
- **AC3** — A unit test asserts `it's a "test" \ file` is escaped such that the emitted expression
  has balanced quoting; a fuzz case over control and quote characters emits no expression with an
  unescaped delimiter.
- **AC4** — A test drives the enumerator against a stub observer whose
  `maximumNumberOfResultsPerPage` is 10 with a stub Drive returning 50 rows, and asserts no single
  `didEnumerateSearchResults:` call exceeds 10.
- **AC5** — A test asserts every emitted `nextPage` is ≤ 500 bytes.
- **AC6** — A test asserts a two-page stub result set resumes on the second page with the recorded
  `nextPageToken` and issues exactly two `files.list` calls.
- **AC7** — A test asserts `invalidate` cancels the in-flight request and that no observer method
  is invoked afterwards.
- **AC8** — A test asserts a query below the minimum length issues zero `files.list` calls and
  finishes with an empty page.
- **AC9** — A test asserts an exhausted budget finishes the page with zero results and zero
  `files.list` calls.
- **AC10** — A test asserts a stubbed 429 finishes via `finishEnumeratingWithError:` and that no
  further page is requested.
- **AC11** — A test asserts a Workspace-native row (no `size`) maps to a result whose
  `documentSize` is nil.
- **AC12** — A test asserts a search result identifier for an item absent from the local store is
  persisted, and that `item(for:)` subsequently resolves it.
- **AC13** — Building with deployment target macOS 14 succeeds, and a test asserts no search code
  path executes when the availability guard is unmet.
- **AC14** — A test over the search path asserts `fetchContents` is never invoked.

## Out of scope

- Any change to enumeration, the sync anchor, or `changes.list` (SCR-0005).
- Materialization, content policy or pinning behaviour (SCR-0006, SCR-0015).
- Thumbnails or previews for search results (SCR-0012).
- Shared-drive `corpora` expansion beyond whatever the domain already enumerates.
- Search over Google Docs body content beyond what Drive's own full-text operator returns; no
  export, no local indexing.
- A Scrim-owned search UI in the menu bar or settings.
- Backporting search to macOS 14/15 by any other mechanism.

## Assumptions

- **A1** — Conformance to `NSFileProviderSearching` is the entire opt-in. No Info.plist key,
  entitlement or domain flag appears in the shipping SDK headers; if one turns out to be required
  it is an additive change to the extension target.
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
  requirement is only that the identifier be resolvable through the extension's own API.

## Open questions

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
   bar scoped to the domain?

## Risks

- **Extension crash from an oversized page.** The header states plainly that exceeding
  `maximumNumberOfResultsPerPage` crashes the extension process — a Drive page size larger than the
  observer's bound would take the whole provider down. R10 and AC4 exist for this and must not be
  weakened.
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
  version and the sourcing wrong (`SYNTHESIS.md`). Everything above is from the SDK header on this
  machine; anything not verifiable there is an assumption or an open question, deliberately.
