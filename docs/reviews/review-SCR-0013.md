# Out-of-family spec review — SCR-0013

**Reviewer:** grok-4.6 at high effort — a different model family than the one
that drafted and in-family-reviewed this spec.
**Why it matters:** the spec's own Review note records that the only
adversarial pass was in-family (`logged downgrade`), and that three of the
errors that pass found sat in passages marked first-party-verified. Shared
blind spots were unexcluded. Codex (`gpt-5.6-sol`) is rate-limited until
2026-08-20. This lane is not Codex; it is outside that family, which is the
property the gate was buying. Recorded as a substitution, not as the
original gate.
**Date:** 2026-08-15
**Scope:** `docs/specs/spec-SCR-0013.md` in full, plus `spec-SCR-0001.md`,
`spec-SCR-0004.md`, `spec-SCR-0005.md`, `spec-SCR-0006.md`, `spec-SCR-0009.md`,
`DESIGN.md`. No mock is named; the spec is right that none is required.
First-party sources — not the research corpus:

- Shipping SDK, `MacOSX26.5.sdk` (`xcrun --sdk macosx --show-sdk-path` →
  `/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk`):
  `FileProvider.framework/Headers/{NSFileProviderSearch,NSFileProviderDomain,NSFileProviderManager,NSFileProviderDefines,NSFileProviderItem,NSFileProviderError,NSFileProviderReplicatedExtension}.h`
- Apple's published pages (markdown source, retrieved 2026-08-15):
  `developer.apple.com/tutorials/data/documentation/fileprovider/nsfileprovidersearching.md`
  and `…/nsfileproviderdomain/supportsstringsearchrequest.md`
- Drive v3 discovery document
  `https://www.googleapis.com/discovery/v1/apis/drive/v3/rest`
- Google's *Search for files and folders*, *Search query terms and
  operators*, and *Usage limits* (updated 2026-07-31)

---

## Job 1 — Refute

### Header and Drive claims that are correct

These were re-read from the shipping headers and from Google's own pages,
not from the spec's paraphrase or from `docs/deep-research/`.

- **`NSFileProviderSearching` exists and is macOS 26 only.**
  `NSFileProviderDefines.h` 52:
  `FILEPROVIDER_API_AVAILABILITY_SEARCH` =
  `API_AVAILABLE(macos(26.0)) API_UNAVAILABLE(watchos, tvos) API_UNAVAILABLE(ios, macCatalyst)`.
  Apple's protocol page availability is `macOS: 26.0.0 -`. Tahoe is 26,
  not 16. The `@available(macOS 26.0, *)` gate and the 14.0 deployment
  target are the right shape.
- **Conformance is not the opt-in.** `NSFileProviderDomain.h` 272–279:
  `supportsStringSearchRequest` is `readwrite`, “Defaults to NO.” Apple's
  protocol page: “To make search available … also set
  `supportsStringSearchRequest` to `true`.” No search Info.plist key and
  no search entitlement appear in the framework headers;
  `FileProvider.h` 28 only imports `NSFileProviderSearch.h`. A1 is right.
- **`NSFileProviderSearchResult` is a protocol.** Every property is
  `readonly`. Non-null: `itemIdentifier`, `filename`, `contentType`.
  Nullable: the three dates and `documentSize`. The identifier “should be
  usable on API calls from the `NSFileProviderReplicatedExtension`
  protocol.” R9's `.data` fallback for an unmapped MIME is the right
  non-null escape.
- **The crash and the 500-byte page are real.** Observer header: returning
  more than `maximumNumberOfResultsPerPage` “will crash the extension
  process.” `finishEnumeratingUpToPage:`: “Page data is limited to 500
  bytes. Setting a larger nextPage interrupts the enumeration.”
  `finishEnumeratingWithError:` does not retry. `invalidate` fires on
  query change. R4 / R10 / R14 match.
- **`desiredNumberOfResults` is a hint.** Header: “The extension may
  return more results than this.” Using it as a *ceiling* on Drive
  `pageSize` is a quota choice, not a header requirement (OQ6).
- **Quota numbers match Google, not the corpus.** Usage limits
  (2026-07-31): `files.list` = 100 units, 325,000 units/min/user,
  1,000,000 units/min/project. The spec's self-correction about the
  earlier `openai-gpt56.md` miscitation is right.
- **Escape set.** Google's search guide: apostrophe and backslash are
  the two characters that need escaping inside a `q=` string value
  (`\'`, `\\`). R6 is right.
- **Operators exist.** `name contains`, `fullText contains`, and
  `trashed = false` are first-party (A2). They no longer need to wait
  on “implementation time.” What A2 does *not* settle is the boolean
  between the two `contains` clauses (Finding 5) or `name contains`
  prefix-only semantics (Job 2, A2).
- **`files.list` `pageSize` max is 1,000.** Discovery document:
  maximum 1000; values above are coerced. Default 100. R24's unnamed
  `driveMaxPageSize` is this number.
- **`item(for:request:completionHandler:)`** is the Swift name of
  `itemForIdentifier:` (`NSFileProviderReplicatedExtension.h` 309–312).
  R16 names the right method.
- **A5.** Apple's protocol page: the system calls the implementation
  “for all the accounts they’ve chosen to search.” Fan-out is the
  system's, not ours.

### Findings

**1. R22 / EQ1 contradict the `addDomain` update list, and the flag
belongs to SCR-0004.**

R22, exact text:

> Every `NSFileProviderDomain` the app registers on macOS 26+ sets
> `supportsStringSearchRequest` to `true` before or at registration;
> the property defaults to `NO` and the feature is inert without it.
> Domains registered by an earlier build must reach the same state on
> upgrade — the mechanism is EQ1, and until EQ1 is answered this
> requirement is not implementable for existing installs.

`NSFileProviderManager.h` 222–223, verbatim:

> If a domain with the same identifier already exists, `addDomain` will
> update the display name and hidden state of the domain and succeed.

That list is exhaustive. `supportsStringSearchRequest` is not on it.
`testingModes` is the property the corpus documents as fixed at `add()`;
the search flag has no such sentence, but re-`add` of a live identifier
is documented to touch two other properties only. Mutating the flag on a
fetched snapshot does nothing: SCR-0004 already states the class is an
immutable snapshot.

SCR-0004 owns construction and `add()` (clauses 4–8) and never mentions
this property. SCR-0004 A3 forbids the extension from calling `add`.
Reading 1 of EQ1 (“one-line upgrade on a registered domain”) is not an
API the header exposes. Reading 3 (re-`add` to make the system notice)
is the path the header says will *not* update this flag.

**Replacement for R22:**

> On macOS 26+, every `NSFileProviderDomain` is constructed with
> `supportsStringSearchRequest = true` **before the first**
> `NSFileProviderManager.add(_:)`. The property defaults to `NO`;
> conformance without the flag is a silent no-op (Apple's protocol
> page). Re-`add` of an existing identifier updates display name and
> hidden state only (`NSFileProviderManager.h`) and shall not be
> treated as a search-flag migration. This construction is SCR-0004's:
> it owns the factory and the only `add` call sites. This spec's
> AC21 asserts the factory; it does not add a second registration
> path. Domains already registered without the flag stay inert until
> the next remove-and-re-add (account removal, or SCR-0004's repair).
> This spec does not remove a live domain to flip the flag.

**Required edit on SCR-0004** (not made here): the domain factory on
macOS 26+ sets the flag at construction. AC5-style displayName re-`add`
must still *set* it on the object it passes, and must not claim that
`add` applied it.

---

**2. Default `files.list` search is the wrong Drive corpus for the
domain SCR-0004 / SCR-0005 already settled.**

R5, exact text:

> Query translation converts `request.query` into a Drive `files.list`
> `q=` expression that matches on filename and full text and constrains
> to non-trashed items. Account scoping is **not** expressible in `q=`:
> the call is made with the credential bound to the requesting domain,
> and that is what confines results to the right account (R23).

Out of scope:

> Shared-drive `corpora` expansion beyond whatever the domain already
> enumerates.

Discovery `files.list.corpora`, verbatim: supported values `user`,
`domain`, `drive`, `allDrives`; “By default, corpora is set to `user`.”
`includeItemsFromAllDrives` and `supportsAllDrives` both default
`false`. `files.list` “returns *all* files by default, including
trashed files.”

Two failures follow from leaving those at defaults:

- **`user` is not the Finder tree.** SCR-0005 clause 2 / SCR-0004 A1
  put My Drive, each shared drive, and Trash under one account
  `.rootContainer`. SCR-0005 A2 excludes “Shared with me.” Default
  `corpora=user` is the user's item collection (My Drive *and* items
  shared directly with the user) and is **not** the shared-drive logs
  0005 already polls per drive. Search would return Shared-with-me
  files that have no Finder location, and miss files the user can
  already see under a Shared Drive container.
- **“Beyond whatever the domain already enumerates” is the wrong
  refusal.** Shared drives *are* enumerated. Searching them is matching
  the domain, not expanding it. Google's own text prefers `user` or
  `drive` to `allDrives` for efficiency and may set `incompleteSearch`
  on a large combined corpus; that is a paging concern, not a reason
  to leave the defaults.

R5's `trashed = false` half is load-bearing (the method includes trash
otherwise) and is the one part that is right.

**Replacement for the rest of R5, and for the Out-of-scope corpora
line:**

> Every search `files.list` is issued with `supportsAllDrives=true`,
> `includeItemsFromAllDrives=true`, `corpora=allDrives`, `spaces=drive`,
> and `q=` as below. That set is My Drive plus every shared drive —
> the same tree SCR-0005 clause 2 already enumerates. It is not
> `corpora=user` (that admits Shared-with-me, which SCR-0005 A2
> excludes) and it is not a per-drive fan-out (that would spend the
> A4 budget on N+1 lists per keystroke). If a response has
> `incompleteSearch=true`, increment a diagnostics counter and still
> deliver the page; do not silently retry as `user`.
>
> Out of scope: Shared-with-me, domain-corpus, and any `corpora=drive`
> fan-out. Shared drives are in scope because the domain already
> contains them.

---

**3. R16 writes a row SCR-0001 / SCR-0005 / SCR-0006 cannot consume,
and will clobber rows they can.**

R16, exact text:

> A returned `itemIdentifier` resolves through the extension's existing
> `item(for:request:)` path. Where a search result names an item the
> local store has not enumerated, the extension persists the metadata
> returned by `files.list` before delivering the result.

Four independent failures.

**(a) Identifier form.** SCR-0005 clause 3:
`gdrive:<domainUUID>:<driveId-or-myDrive>:<googleFileId>`. R16 never
says the search identifier is that string. The header only requires
that it be usable on replicated-extension APIs. A raw Drive `id` is
not usable: `item(for:)` and `fetchContents` (SCR-0006) key the store
by the 0005 form. `driveId` is “Only populated for items in shared
drives” (File schema); My Drive files use the `myDrive` sentinel.

**(b) Default `fields`.** Google's search guide: omitting `fields` on
`files.list` returns `kind`, `id`, `name`, `mimeType`, `resourceKey`.
R9 wants `createdTime`, `modifiedTime`, `viewedByMeTime`, `size`.
SCR-0001 R5 wants parent, remote modified time, remote size, Drive
`version`, a content-version token. SCR-0006 clause 8 reads
`contentVersion` from that store record. A default-list upsert is a
row `item(for:)` can “resolve” and `fetchContents` cannot open.

**(c) Overwrite.** An item the user has already enumerated has
checksums, parents, and a derived `contentVersion`. Search-upserting
the default list over that row nulls them. SCR-0006 then returns a
`contentVersion` that is not the one 0005 clause 5 would emit.

**(d) Writer role is fine; the schema contract is not.** Extension-role
writes to `items` are legal (SCR-0001 R4). The key is
`(domain_id, file_id)` after 0001's own out-of-family correction, and
0005's identifier is not reconstructible without `drive_id`. R16
names none of that. 0013 Out of scope says “Any change to
enumeration, the sync anchor, or `changes.list` (SCR-0005)” and the
Summary carves R16 as the exception; 0005 Out of scope says
“Spotlight (SCR-0013)” and does not accept a search writer. The
exception has to be a specified insert, not a silent fork of the
items row.

**Replacement for R16:**

> A returned `itemIdentifier` is the SCR-0005 clause 3 identifier
> (`gdrive:<domainUUID>:<driveId-or-myDrive>:<googleFileId>`), with
> `driveId` from the File resource when present and the `myDrive`
> sentinel otherwise. It resolves through `item(for:request:)`.
> Search `files.list` uses a `fields` mask of at least
> `nextPageToken, incompleteSearch, files(id,name,mimeType,size,createdTime,modifiedTime,viewedByMeTime,parents,driveId,version,md5Checksum,headRevisionId,trashed)`.
> If the identifier is **absent** from the store, the extension
> inserts one items row — same key, same version derivation as
> SCR-0005 clause 5 (and SCR-0011 clauses 10–11 for Workspace-native)
> — and then delivers the result. If the identifier is **present**,
> search delivers against the stored row and writes nothing.
> Search never overwrites an enumerated row and never calls
> `signalEnumerator`.

AC12 keeps the absent-then-`item(for:)` half. Add: a present row is
byte-identical after a search hit on the same id.

---

**4. R11 drops the rest of the result set at the 500-byte bound.
SCR-0005 already has the overflow.**

R11, exact text:

> The `nextPage` passed to `finishEnumeratingUpToPage:` encodes the
> Drive `nextPageToken` and serialises to 500 bytes or fewer; a token
> that would exceed the bound ends the enumeration with
> `finishEnumeratingUpToPage:nil` rather than being truncated.

SCR-0005 clause 8, same 500-byte header sentence: when the composed
page would exceed the cap, store the continuation and put an opaque
fixed-width key in the page. 0005 clause 18 / AC13 exist because an
oversized page *silently interrupts* the enumeration — the same
sentence R11 is answering.

R11's “end rather than truncate” is safer than a clipped token and
worse than 0005's answer: a long Drive `nextPageToken` (legal,
unbounded) makes search stop after page one. R25 then celebrates that
truncation with a counter. The store 0001 already holds page tokens
for 0005.

**Replacement for R11 / R25:**

> `nextPage` is ≤ 500 bytes (header). Encode the Drive
> `nextPageToken` directly when it fits. When it would not, reuse
> SCR-0005 clause 8: persist the token in the shared store and put
> an opaque fixed-width key in the page. Ending with `nil` is only
> for store-write failure, and that path is the R25 counter. Do not
> end a healthy search because a token is long.

AC5 asserts every *emitted* page is ≤ 500 bytes **and** that a
fixture whose raw Drive token exceeds 500 still produces a second
`files.list` via the opaque key (otherwise AC5 passes on an
implementation that never pages — Finding 5). AC19 asserts the
store-failure counter, not the healthy overflow.

---

**5. Three acceptance criteria go green while the feature is wrong.**

**AC1**, exact text:

> On a macOS 26 host with a registered domain, a system search for a
> distinctive term returns a Drive item that has never been
> materialized, and that item's `isDownloaded` is still false
> afterwards.

`NSFileProviderItem.h` 526–527, verbatim:

> When using `NSFileProviderReplicatedExtension`, downloaded and
> downloading are ignored, as they can be inferred from the result of
> calls to `fetchContentsForItemWithIdentifier`.

SCR-0004 clause 1 requires a replicated extension. SCR-0009 clause 5
already records the same header sentence and struck the
`isDownloaded` mechanism. SCR-0006 already describes the pie as
`fetchContents` being open. AC1's `isDownloaded` half cannot fail:
the property is ignored. The materialization half is AC14
(`fetchContents` never invoked). AC1 should assert a never-enumerated
(or never-materialized) hit in the system search UI, plus AC14's spy,
plus the item still absent from `enumeratorForMaterializedItems`.

**AC2**, exact text:

> A unit test asserts the translator turns `report q3` into a `q=`
> expression containing a filename match, a full-text match and a
> non-trashed constraint. The exact operator spellings are fixed by
> A2 at implementation time; until then this AC asserts the *shape*.

Both of these pass AC2:

```
(name contains 'report q3' and fullText contains 'report q3' and trashed = false)
(name contains 'report q3' or  fullText contains 'report q3' and trashed = false)
```

The AND form is a silent empty search for every file that matches
only one side — the brief's acceptance sketch. A2's operators are
already first-party (Job 1); what was open is the boolean. Google's
own examples combine `name` / `fullText` with `and` / `or` / `not`
explicitly. This feature wants the union (Job 2, A2).

**AC5 / AC11.** AC5: “every emitted `nextPage` is ≤ 500 bytes.” An
implementation that always finishes with `nil` emits nothing and
passes. AC11: a Workspace row with no `size` maps to a nil
`documentSize`, and a row with no `createdTime` maps to a nil date.
Without the Finding 3 `fields` mask those columns are *never*
present, so AC11 only tests the default-list hole. Google's current
File schema also contradicts the corpus the spec followed here:
`size` is “Size in bytes of blobs **and Google Workspace editor
files**. Won't be populated for files that have no size, like
shortcuts and folders.” Nil-when-absent is still the mapping; a
Workspace fixture is no longer the no-size fixture.

**Replacement for AC1, AC2, AC5, AC11:**

> **AC1** **[device]** — A system search for a distinctive term
> returns a Drive item that is not in the materialized set. After
> the search, `enumeratorForMaterializedItems` still does not
> contain it and AC14's `fetchContents` spy is still zero. Do not
> read `isDownloaded`.
>
> **AC2** — The translator turns `report q3` into exactly
> `(name contains 'report q3' or fullText contains 'report q3') and trashed = false`
> (whitespace-insensitive). A second case `hello` produces the same
> shape with `'hello'`. An AND between the two `contains` clauses
> fails the test.
>
> **AC5** — A stub Drive `nextPageToken` of 400 bytes is emitted
> unchanged and is ≤ 500. A stub token of 600 bytes is *not*
> emitted raw: the next `enumerateSearchResults` issues a second
> `files.list` with that token (Finding 4's opaque key). An
> implementation that never emits a page fails the 400-byte case.
>
> **AC11** — A row with `size` / `createdTime` / `modifiedTime` /
> `viewedByMeTime` present maps those four fields onto
> `documentSize` / `creationDate` / `contentModificationDate` /
> `lastUsedDate`. A row with those fields absent maps them to nil.
> Do not label the absent-size case “Workspace-native.”

---

**6. R18 reports rate limiting as `serverUnreachable`, against
`DESIGN.md`, SCR-0005, and SCR-0009.**

R18, exact text:

> A Drive `403 userRateLimitExceeded` or `429` response ends the
> enumeration via `finishEnumeratingWithError:` carrying
> `NSFileProviderError` code `serverUnreachable` …
> chosen because the condition is transient and not the user's
> fault, and because `DESIGN.md:92` classes rate limiting as
> normal operation rather than a fault.

`DESIGN.md` 97–99: rate limiting, automatic eviction and offline
“are normal operation. Presenting them as errors generates support
load for a system working correctly.”

SCR-0005 clause 23–24: the same two Drive statuses back off and
“report no error to the system or the user.” SCR-0009 clause 8:
needs-attention is **not** returned for rate limiting. SCR-0006
clause 9 maps the same statuses to the transient class on
`fetchContents` — a different protocol, whose header *retries*
that class. The search header does the opposite: “The system will
not retry in case of an error,” and “It is up to the extension to
decide whether to retry errors internally … or to return the error
to the system and end the search query.”

R18 cites `DESIGN.md` as the reason to *surface an error*. That is
the opposite of the sentence it cites. `serverUnreachable` is also
the fetchContents code that “will present an appropriate error
message and back off until the next time it is signalled”
(`NSFileProviderReplicatedExtension.h`, the paragraph SCR-0006
clause 18 quotes). Whether Finder search draws that string is
unspecified; naming the failure “server unreachable” is already
false.

R17 already has the non-fault shape: empty page, no queue, budget
counter. Use it.

**Replacement for R18:**

> A Drive `403 userRateLimitExceeded` or `429` is retried once
> inside `enumerateSearchResults` with the SCR-0005 clause 23
> backoff capped at the remaining debounce window, then ends the
> page with zero results — the R17 shape — and increments the
> existing rate-limit diagnostics class (SCR-0001 clause 12 /
> SCR-0018). It does **not** call `finishEnumeratingWithError:`
> and does not use `serverUnreachable`. Auth failures stay on
> R19 (`notAuthenticated`).

AC10 asserts the empty-page / no-further-request / counter half,
not `serverUnreachable`.

---

### Requirements with no covering AC (not otherwise above)

- **R3** (no search claim below macOS 26). Device/marketing; not a
  merge gate. `docs/MARKETING-FEATURES.md` already says “macOS 26+
  only.”
- **R23** (credential bound to the requesting domain; no cross-domain
  fallback). AC20 covers missing/expired. No AC covers “domain B's
  enumerator does not send domain A's token.” Add a two-credential
  stub: enumerator for A issues with A's token only.
- **R26** (no disk I/O outside the App Group; at most one Drive page
  in memory). Acceptable as a plan/review check; not a ship blocker.
- **Finding 2's `incompleteSearch` counter.** New; give it an AC next
  to AC18.

### Not defects

- R1 / R2 / AC13 — availability split, weak-linked protocol, 14.0
  deployment target. Matches the header and Apple's page.
- R4 / AC15 — enumerator returned with no network on the factory
  call. Right.
- R6 / AC3 — translate-then-tokenize oracle, refuse rather than emit
  an unescaped `q=`. Right shape. The escape set matches Google.
- R7 / AC8 — minimum length, no quota. Fine (A3).
- R8 / AC16 — one in-flight `files.list` per enumerator. Right.
  Two enumerators (two keystrokes) sharing the per-domain bucket is
  R17's job, not R8's.
- R10 / AC4 — slice to `maximumNumberOfResultsPerPage`. The crash
  the header names is the reason this must not be weakened.
- R12 / R13 / AC6 — nil page when Drive is done; resume from the
  stored token. Right.
- R14 / AC7 — serialised observer queue and a terminal flag, not
  “after `invalidate` returns.” Right concurrency statement.
- R15 / AC14 — search never materializes. The real non-download
  gate; AC1 should lean on it (Finding 5).
- R19 / AC20 — `notAuthenticated`, no re-auth UI, no credential
  write. Agrees with SCR-0002 owning that path.
- R20 — AppCore seam. Matches `docs/TESTING.md`.
- R21 / AC18 — counters without the query string. Right.
- A5 — one enumerator per domain, system fans out. Confirmed by
  Apple's page.
- Declining a Scrim search UI, a 14/15 backport, and a local
  Spotlight index of dataless items. Right scope.
- Recording the first-draft “no domain flag” error instead of
  deleting it. That is why this pass exists.

---

## Job 2 — Open questions, decided

None of these wait on a human. EQ1 is decided from the header; the
measurement the spec wanted (register, flip, query) needs a File
Provider extension that SCR-0004 has not built, and the header
already answers the part that moves work.

### EQ1 — Who sets `supportsStringSearchRequest`, and existing domains?

**Decision.** Reading 2, with the header's update list made explicit.
SCR-0004 sets the flag on the domain object at **first** `add()`, on
macOS 26+ only. Re-`add` does not migrate it. This spec does not
remove-and-re-add a live domain to turn search on. Until 0004's
factory does this, AC21 fails closed (feature inert) rather than
shipping a silent no-op.

**Reasoning.** Finding 1. `addDomain` updates “the display name and
hidden state.” Apple's search page and the domain header agree the
default is `NO` / `false` and that the flag is the opt-in. There is
no manager setter. There is no existing install with a registered
domain (`apps/macos/project.yml` still has no extension target), so
the upgrade arm is a future 0004 problem, not a 0013 migration.

**Cost if wrong.** If a future SDK starts applying this flag on
re-`add` despite today's comment, setting it on the object we pass
is still correct and we gain a free migration. If we had taken
reading 1, we would ship a one-line write that the system ignores
and every AC except the device half of AC21 would stay green. If we
had taken reading 3, we would force a user-visible domain reset —
SCR-0004's most expensive path — for a property `add` does not
update.

**Spec edit.** Apply Finding 1's replacement. Move EQ1 to Decisions.
AC21 remains, aimed at the 0004 factory.

---

### OQ1 — Rate-limit exposure of a typing session

**Decision.** Keep A3 (3-character minimum, 250 ms debounce) and A4
(3,000 units/min/domain = 30 `files.list`/min). Do not retune before
a device session. Device measurement is a soak, not a plan gate.

**Reasoning.** OQ2 (below) is per-keystroke enumerators; our debounce
is the only coalesce. A 10-character query typed at 200 ms/key
produces about one Drive call after the third character, then one
per 250 ms of further typing — well under 30/min for a single user.
The project ceiling (1,000,000 units/min) is the real risk and is
why the per-domain bucket exists. Finding 6 stops us turning a 429
into a user-visible “server unreachable.”

**Cost if wrong.** Too-hot: 429s, empty pages, enumeration for
non-searchers degraded. A4 is one constant. Too-cold: search feels
sticky; raise the bucket. Neither direction is a schema change.

**Spec edit.** Replace OQ1 with the decision. A3/A4 stay constants.

---

### OQ2 — Per keystroke, or does the system coalesce?

**Decision.** Per query string the system hands us a new enumerator
and invalidates the previous one. The system does not coalesce.
A3's 250 ms debounce is the coalesce.

**Reasoning.** Search header on `invalidate`: “the user has changed
their query.” Apple's protocol page: entering another character
“canceling this search and starting another.” Both first-party
sources describe per-query enumerators. Nothing describes a
pre-extension coalescing window.

**Cost if wrong.** If the system already coalesces, we debounce
twice and search feels one beat slow. Lower A3. If we had assumed
system coalescing and shipped no debounce, every character is 100
quota units.

**Spec edit.** Replace OQ2 with the decision. R14/`invalidate`
already matches.

---

### OQ3 — Never-enumerated items in the search UI

**Decision.** Deliver them. Persist per Finding 3. Do not require
working-set membership and do not `signalEnumerator`. AC1 is the
measurement. If a never-enumerated hit is missing from the UI with
a correct identifier, *then* grow R16 — do not grow it first.

**Reasoning.** Apple's protocol page, verbatim: “You don’t need to
implement this protocol if you only want to expose the contents of
the working set to system search.” The protocol exists for items
that are *not* already in the working set. The header's only
requirement is that the identifier be usable on replicated-extension
APIs, which Finding 3's identifier and insert satisfy. A6's
inference was the right direction and is no longer only an
inference.

**Cost if wrong.** If Finder still refuses a never-enumerated id,
AC1 fails and we add working-set signalling (the risk the spec
already named). Building that signalling now is the scope creep
R16's own Risks paragraph warns about.

**Spec edit.** Apply Finding 3. Replace OQ3 / A6 with this decision.

---

### OQ4 — Duplicate local Spotlight hits

**Decision.** Return every Drive match, including items that are
already materialized. Use the SCR-0005 identifier so a hit is the
same item the local index already knows. Do not filter the working
set out of Drive results.

**Reasoning.** Working-set members are Spotlight-indexed
(`NSFileProviderItem.h` 30–33). Filtering them out of this protocol
makes a materialized file disappear from search if the local index
is stale — a worse failure than a possible duplicate row. Same
identifier is what lets the system treat the two sources as one
item. AC1 uses a *never-materialized* specimen, so it does not
certify the duplicate case; a device note in the AC1 log is enough.

**Cost if wrong.** Two rows for one file in some search UI. Filter
then, by working-set membership, as a one-line exclusion. Missing
hits are the product failure this spec exists to prevent.

**Spec edit.** Replace OQ4 with the decision. No clause change
beyond Finding 3's identifier rule.

---

### OQ5 — Spotlight proper, or Finder-scoped only?

**Decision.** This is the system search UI: Spotlight and Finder
search, on macOS 26+, for the accounts the user included. The
brief's Spotlight title was right about the surface. R3 still
forbids any claim of it on macOS 14/15. Do not build a second
path.

**Reasoning.** Header: “the query the user entered into the system
search UI.” Apple's protocol page: “system search,” and the system
calls every chosen *account*. That is the corpus picker, not a
folder Find bar. The working-set tip (OQ3) is how Spotlight already
sees materialized items; this protocol is the rest. `SYNTHESIS.md`'s
uncited Spotlight sentence happened to land on the same surface the
first-party pages name.

**Cost if wrong.** If the protocol is Finder-only, marketing copy
that says “Spotlight” is a false claim and is edited then. Shipping
the protocol does not change. If we had left this open, R3 and
`MARKETING-FEATURES.md` (“Find cloud-only files in Spotlight”,
already “macOS 26+ only”) would keep disagreeing about the name of
the surface.

**Spec edit.** Replace OQ5 with the decision. Summary may say
“system search (Spotlight and Finder search).”

---

### OQ6 — Is `desiredNumberOfResults` meaningful?

**Decision.** Treat it as a hint. R24's `min(...)` ceiling stands,
with one change: a value `<= 0` is “no hint” and is dropped from
the `min`, not floored to 1. `driveMaxPageSize` is 1,000. R10
remains the crash backstop.

**Reasoning.** Header: hint; “the extension may return more.”
Discovery: `pageSize` maximum 1,000, default 100, values above
coerced. Flooring a 0 hint to 1 spends 100 quota units on one row.
If the system always passes a large constant, `min` collapses to
`maximumNumberOfResultsPerPage` / 1,000 and R24 is inert but
harmless.

**Cost if wrong.** If 0 actually means “give me one,” we over-fetch
by a page. Cheap. If we had shipped the floor-at-1 reading, we
under-fetch every time the system passes 0 as “unspecified.”

**Spec edit.** Replace R24's last-clause floor:

> `pageSize = max(1, min(observer.maximumNumberOfResultsPerPage,
> driveMaxPageSize=1000, desiredNumberOfResults if
> desiredNumberOfResults > 0))`.
> A missing or non-positive hint is omitted from the `min`.

Replace OQ6 with the decision. AC17's table treats 0 and negatives
as “hint omitted,” not as 1.

---

### A2 — operators, settled here

A2 asked to confirm operators at implementation time. They are
confirmed (Job 1). The expression that ships is Finding 5's AC2
literal. Two Google facts the spec does not currently carry:

- `name contains` is **prefix** matching on the name token
  (a file `HelloWorld` matches `name contains 'Hello'` and not
  `name contains 'World'`).
- `fullText contains` matches whole tokens, or a phrase if the
  operand is wrapped in double quotes.

We still emit one `name contains` of the whole query, not a
per-token split. Prefix-only is Drive's rule; splitting would
change recall without a measurement.

---

## Cross-spec changes this review requires

These land in the specs named, not here:

- **SCR-0004** — domain factory on macOS 26+ sets
  `supportsStringSearchRequest = true` at first `add()` (Finding 1,
  EQ1). Re-`add` is not a migration.
- **SCR-0005** — accept Finding 3's insert-if-absent writer and the
  shared `fields` mask (0009 already placed a `fields` obligation
  here). Do not let 0013 invent a second items shape.
- **SCR-0001** — no schema change if the 0005 identifier and
  `(domain_id, file_id)` key are already in place; search insert
  uses them. If the search overflow key (Finding 4) needs a row,
  it is the same continuation-key table 0005 clause 8 already
  owes.
- **SCR-0018** — rate-limit class already exists; search increments
  it (Finding 6) and does not invent `serverUnreachable` as a
  search-only cause. Optional: the `incompleteSearch` counter from
  Finding 2.
- **`docs/MARKETING-FEATURES.md`** — the Spotlight row is the
  right surface name (OQ5) and already says macOS 26+. No change
  unless someone later proves Finder-only.
