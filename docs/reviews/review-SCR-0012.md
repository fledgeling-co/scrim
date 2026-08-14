# Out-of-family spec review — SCR-0012

**Reviewer:** grok-4.6 at high effort — a DIFFERENT MODEL FAMILY.
**Why it matters:** the spec's own banner records that the only adversarial
pass was in-family (logged downgrade), and tells the next reader to treat
clauses that pass left standing as less checked. Codex (`gpt-5.6-sol`) is
rate-limited until 2026-08-20. This lane is not Codex; it is outside Claude's
family, which is the property that pass was buying. Recorded as a
substitution, not as the original gate.
**Date:** 2026-08-15
**Scope:** `docs/specs/spec-SCR-0012.md` in full, plus `spec-SCR-0001.md`,
`spec-SCR-0004.md`, `spec-SCR-0005.md`, `spec-SCR-0006.md`, `spec-SCR-0009.md`,
`spec-SCR-0011.md` clauses 9–10, `spec-SCR-0015.md` R8, `spec-SCR-0018.md`
classifier surface, `DESIGN.md`, the brief
(`docs/features-to-triage/consumed/SCR-thumbnails.md` — no mock is named),
and first-party sources, not the research corpus:

- Shipping SDK, `MacOSX26.5.sdk` (`xcrun --sdk macosx --show-sdk-path` →
  `/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk`):
  `FileProvider.framework/Headers/{NSFileProviderReplicatedExtension,NSFileProviderItem,NSFileProviderDefines,NSFileProviderRequest}.h`
  and `usr/include/sys/stat.h` (`SF_DATALESS`)
- Google Drive v3 discovery document,
  `https://www.googleapis.com/discovery/v1/apis/drive/v3/rest` (revision
  `20260810`); `files` resource, `files.get`, `files.list`
- Google's `files` REST page (updated 2026-07-14), fields guide (updated
  2026-07-22), Usage limits (updated 2026-07-31)

---

## Job 1 — Refute

### Claims that are correct

These were re-read from the 26.5 headers and from Google's own pages /
discovery document, not from the spec's paraphrase or from
`docs/deep-research/`.

**File Provider (MacOSX26.5.sdk)**

- `@protocol NSFileProviderThumbnailing` is at
  `NSFileProviderReplicatedExtension.h:1067`. One method,
  `fetchThumbnailsForItemIdentifiers:requestedSize:perThumbnailCompletionHandler:completionHandler:`,
  Swift name as the spec quotes. Return type is non-null `NSProgress *`.
- Availability macro `FILEPROVIDER_API_AVAILABILITY_V3_IOS` is
  `API_AVAILABLE(macos(11.0), ios(16.0))` (`NSFileProviderDefines.h:19`).
  Below the project's 14.0 floor. No `@available` gate.
- `requestedSize` is one `CGSize` for the whole batch.
- Header, verbatim (1080–1082): “If there is no thumbnail for a given
  item, the `perThumbnailCompletionHandler` should be called with its
  `imageData` and `error` parameters both set to nil.”
- Header, verbatim (1088–1089): “The system will cache the thumbnail for
  the item, and the cache will be invalidated when
  `itemVersion.contentVersion` changes.” Same rule on
  `NSFileProviderItem.h:93–98`.
- `perThumbnailCompletionHandler` “may be called from multiple threads
  concurrently” (1094–1095). `completionHandler` only after the
  per-item blocks. A global error may skip remaining per-item handlers
  (1075–1078). Cancellation: clean up and call the completion handler
  with `NSUserCancelledError` (1099–1101). The header does **not** say
  in-flight per-item handlers must stop. R21's stop-calling rule is
  ours, correctly labelled.
- The execution-time swap is real, and both directions are swapped.
  Thumbnailing (1105–1106) says “a few tens seconds to complete the
  retrieval of the **services exposed on the item**.” Servicing
  (1052–1053) says “a few seconds to complete the retrieval of the
  **thumbnails**.” Treat “few tens seconds” as an order of magnitude,
  not a contract. The spec already says this.
- `isDownloaded` / `isDownloading` “are ignored” on
  `NSFileProviderReplicatedExtension` (`NSFileProviderItem.h:526–527`).
  `SF_DATALESS` is `0x40000000` (`sys/stat.h:359`).
- `NSFileProviderRequest.isFileViewerRequest` / `isSystemRequest` are
  documented as valid on `fetchContentsForItemWithIdentifier:`
  (`NSFileProviderRequest.h:19–38`). The thumbnail method takes no
  request object.

**Drive (discovery `20260810` + the `files` page, not the corpus)**

- `thumbnailLink` (string, output only): “A short-lived link to the
  file's thumbnail, if available. Typically lasts on the order of
  hours.” “Only populated when the requesting app can access the file's
  content.” Non-public files “must be fetched using a credentialed
  request.” CORS warning is web-only.
- `thumbnailVersion` is `type: string`, `format: int64`. Decode as
  `String`. The spec is right; a numeric decode fails.
- `hasThumbnail` (boolean, output only): “This doesn't indicate whether
  the requesting app has access to the thumbnail. To check access, look
  for the presence of the thumbnailLink field.”
- `files.get` and `files.list` declare **no** parameter for a chosen
  thumbnail size. `contentHints.thumbnail` is write-only (“never
  populated in responses”). R3a is the documented reading.
- `files.list` without `fields` returns only `kind`, `id`, `name`,
  `mimeType` (fields guide, 2026-07-22). The three thumbnail fields are
  not in that default set.
- Usage limits (2026-07-31): 325,000 units/min/user; `files.get` = 5;
  `files.list` = 100; `files.download` = 200. A GET of a
  `googleusercontent` URL is not a named method.

**DESIGN.md**

- “Rate limiting, automatic eviction and offline are normal operation.”
  R17 follows that line. `DESIGN.md` does not mention thumbnails; the
  spec already flags the Workspace-preview reading as inference.

The protocol shape (R1, R15, R18–R22), the host allowlist (R5),
magic-byte validation (R9), the stream-and-cap (R10, R11's *mechanism*),
the separate scheduler (R13), no `files.export` (R23), and the AppCore
seam (R24) are the right product. What fails is how this spec talks to
the store, to Workspace versions, and to sign-out.

### Findings

**1. R3's files.get fallback does not fire on a real domain, OQ7 is
false, and AC1 / AC3b stay green over a blank Finder.**

R3, exact text:

> For each requested identifier the provider resolves the item's Drive
> metadata from the local store (SCR-0005) and uses `thumbnailLink` as
> the only image source. Where an identifier has no cached metadata,
> exactly one `files.get` (5 units) is issued for it before the fetch;
> where the `files.get` also yields no `thumbnailLink`, the item is
> treated as having no thumbnail.

OQ7, exact text:

> `spec-SCR-0005.md` mentions thumbnails exactly once — in its own
> *out of scope* line — and specifies no field mask carrying
> `thumbnailLink`, `thumbnailVersion` or `hasThumbnail`. So A1's
> premise is **not currently true**: as SCR-0005 stands, this feature
> issues one `files.get` per item on every cold batch rather than
> “normally no metadata call”. The feature is still correct (R3's
> fallback covers it)

A1's premise is not true. The recovery OQ7 describes is not what R3
says.

After SCR-0005 has enumerated a folder, every identifier Finder can
ask a thumbnail for already has an `items` row. SCR-0001 R5's row is
parent, name, mime, modified time, size, Drive `version`, a
content-version token, trashed/shortcut flags, `is_workspace_doc`,
`is_materialized`, `local_bytes`. It has no `thumbnailLink`, no
`thumbnailVersion`, no `hasThumbnail`. “No cached metadata” is
therefore a rare race, not the cold-batch case. The common case is
**cached metadata whose `thumbnailLink` is absent**. R3 then uses
that nil as the only image source and never calls `files.get`. Every
item completes `(nil, nil)`. Finder is blank. Quota is ~0, which is
the opposite of OQ7.

Google's fields guide makes the gap load-bearing, not stylistic:
`files.list` defaults to `kind, id, name, mimeType`. Adding the three
fields is a SCR-0005 `fields` mask on **both** `files.list` and
`changes.list`, plus three SCR-0001 columns. “One line in SCR-0005's
field mask” is not a complete fix, and a mask on list without the
same mask on `changes.list` leaves `thumbnailVersion` stale after the
first edit — our disk cache (R7) then serves the old image on every
later system request.

AC1 (“a folder of dataless items … yields images”) can pass against a
Drive fake that injects links and never reads the store. AC3b covers
only “no cached metadata”, which production will almost never see.
AC2 then *freezes the broken behaviour*: `hasThumbnail: true,
thumbnailLink: nil` → `(nil, nil)` and no HTTP. That is the shape of
every enumerated item today.

**Correction — replace R3 with:**

> 3. For each requested identifier the provider reads the item's store
>    row (SCR-0001 / SCR-0005). `thumbnailLink` is the only image
>    source. A missing `thumbnailLink` on an existing row is
>    **unknown**, not “no thumbnail”: the provider issues exactly one
>    `files.get` (`supportsAllDrives=true`, `fields` limited to
>    `thumbnailLink,thumbnailVersion,hasThumbnail`, and
>    `X-Goog-Drive-Resource-Keys` when the row has a `resourceKey`)
>    unless the row already stores `hasThumbnail == false`. A
>    `files.get` that returns no `thumbnailLink` records
>    `hasThumbnail == false` (or equivalent) and completes that item
>    `(nil, nil)`. A stored `thumbnailLink` is a hint that expires in
>    hours (Google's `files` resource); it is not a durable URL. R6
>    is how an expired hint is refreshed. The three fields are a
>    SCR-0001 schema addition and must be selected on every
>    `files.list` / `changes.list` SCR-0005 already issues — they are
>    not in the default `kind,id,name,mimeType` set.

**Correction — replace OQ7 and A1's last sentence with the decision
in Job 2.** Add AC3c: an existing store row with no thumbnail columns
populated issues exactly one `files.get` and then either an image
request or `(nil, nil)`; it does not complete `(nil, nil)` with zero
Drive calls.

---

**2. A2 + R23 contradict SCR-0011 clause 10. Workspace previews go
stale on the first edit and never recover.**

A2, exact text:

> The system's own thumbnail cache invalidates on
> `itemVersion.contentVersion` (SDK header), while Drive's
> invalidation token is `thumbnailVersion`. Our disk cache keys on
> `thumbnailVersion`; we accept that the system may hold a stale
> thumbnail until `contentVersion` changes, and do not manipulate
> `contentVersion` to force a refresh (that would trigger content
> re-download).

R23, exact text:

> Google Workspace items (`application/vnd.google-apps.*`) follow the
> same path with no special case

SCR-0011 clause 10, exact text:

> `contentVersion` for a Workspace-native item is derived only from
> the stub-bearing fields — the exact set of keys clause 3 writes
> into the stub, so the version changes when and only when the stub
> bytes do. It must not incorporate `modifiedTime` or Drive
> `version`, so editing the document in the browser does not
> invalidate every local stub.

The header (`NSFileProviderItem.h:93–98` and Thumbnailing 1088–1089)
invalidates the *system* thumbnail cache only when `contentVersion`
changes. For a blob, `contentVersion` is `md5Checksum` /
`headRevisionId` (SCR-0005 clause 5) and moves when the file does.
For a Doc, Sheet or Slide, `contentVersion` is a digest of `url` +
`doc_id`. An edit in the browser moves Drive `version`,
`modifiedTime` and — almost always — `thumbnailVersion`. It does not
move the stub. The system never asks us again. Our disk cache can
hold the new bytes (if finding 1's `changes.list` mask lands) and
Finder will never request them.

A2 writes this as a rare mismatch we “accept”. Under R23 it is the
steady state for every Workspace item, which is the class
`DESIGN.md` is most anxious not to misrepresent. “A thumbnail gives
a Google Doc a real preview” is true once, then it is a lie.

Bumping blob `contentVersion` to refresh a badge would redownload
the file (SCR-0009 already forbids that). Bumping *Workspace*
`contentVersion` on a `thumbnailVersion` change redownloads the
stub. SCR-0011 clause 9 / the 0011 review's finished-`Progress`
form of that fetch is local, issues no HTTP, and draws no pie.
That is the only invalidation lever the header offers.

**Correction — replace A2 with:**

> A2. The system's thumbnail cache invalidates only on
> `itemVersion.contentVersion` (header). Our disk cache keys on
> `thumbnailVersion`. For binary items the two move together,
> because SCR-0005 clause 5 derives `contentVersion` from
> `md5Checksum` / `headRevisionId`. For Workspace-native items they
> do not: SCR-0011 clause 10 derives `contentVersion` from the stub
> only, so a browser edit leaves the system holding the first
> preview forever. That is not accepted. SCR-0011 clause 10's
> digest includes `thumbnailVersion` in addition to the stub bytes.
> A `thumbnailVersion` change therefore moves `contentVersion`, the
> system invalidates its thumbnail cache, and the subsequent
> `fetchContents` is SCR-0011 clause 9 (local stub, no network, no
> pie). It still must not incorporate `modifiedTime` or Drive
> `version` by themselves.

R23 stays (“same path, no `files.export`”). The versioning exception
lives in SCR-0011, which already owns Workspace `contentVersion`.

---

**3. R25 and AC19 contradict SCR-0004 clause 16a.**

R25, exact text:

> Thumbnail cache entries for an account are deleted when that
> account's domain is removed **or the account is signed out**, and
> the deletion is durable across a relaunch. Nothing keeps a
> disconnected account's previews on disk.

AC19, exact text:

> After a domain removal / sign-out signal for an account, no cache
> entry for any of that account's file ids remains

SCR-0004 clause 16a, exact text:

> **Sign-out is not removal.** Signing out of an account that is not
> being removed leaves the domain registered. … The row remains with
> connection state `signed-out` and **the domain stays browsable**,
> which is what `settings-accounts.html` (“signed out · local files
> kept” …) and `menubar-accounts.html` both draw. … Removal is
> clauses 12–16; this is not that.

R25 treats sign-out as disconnecting the account from disk. 0004
spent a clause and an AC (AC14 there) making the opposite true: the
sidebar entry stays, local files stay, only credentials leave.
Purging previews on that path makes a still-mounted domain go blank
in icon view, which reads as “sign-out deleted my files” — the
support load `DESIGN.md` exists to stop.

A5's privacy argument (“a thumbnail is a legible rendering of a
private document”) applies to **removal**, where `purgeDomain`
already deletes the account's rows and the replica is gone. It does
not apply to a domain 0004 has just required to remain browsable.

**Correction — replace R25 with:**

> 25. Thumbnail cache entries for an account are deleted when that
>     account's domain is removed (SCR-0004 clauses 16 and 21a), via
>     the same `purgeDomain` signal, and the deletion is durable
>     across a relaunch. Sign-out (SCR-0004 clause 16a) does **not**
>     purge the cache: the domain stays registered and browsable,
>     cache hits still serve (R8), and uncached items cannot be
>     fetched until sign-in restores a token. “Disconnected” here
>     means removed, not signed-out.

Split AC19: removal leaves zero entries after a store reopen;
sign-out leaves the existing entries in place and issues no
thumbnail HTTP until credentials return.

Rewrite A5's last sentence: the extra-encryption waiver holds
because removal purges, FileVault covers the rest, and a signed-out
but still-mounted domain is supposed to keep what it already had.

---

**4. R11 and R16 contradict each other. AC16 can satisfy only one.**

R11, exact text:

> A per-item response larger than `maxThumbnailBytes` (default 2 MB)
> is abandoned mid-stream — the transport is cancelled before the
> whole body is read, the partial cache file is removed, and **the
> item is reported as no thumbnail**.

R16, exact text:

> A transient failure (429, 5xx, offline, timeout, **oversize**,
> invalid image, host rejection) completes that item with an
> `NSError`, not with `(nil, nil)`.

AC16, exact text:

> …the item completes **as no thumbnail**

“No thumbnail” is the header's `(nil, nil)` (1080–1082). An
`NSError` is the other terminal. The same input cannot produce both.
A3's reason for R16 is that `(nil, nil)` may be cached by the system
until `contentVersion` moves. That argument applies to a 429. It
does not apply to oversize: the next attempt will read the same
bytes and hit the same cap. Reporting it as transient puts the
system in the closed retry loop SCR-0006 already documented for
every error that is not one of four terminals.

Invalid image (R9 / AC5) is the same shape — retry will not help —
but AC5 already requires an error, and a garbage body is closer to
“this fetch failed” than “Drive has no thumbnail.” Leave AC5 alone.

**Correction — delete `oversize` from R16's parenthetical.** R11
and AC16 stand: oversize is `(nil, nil)`, the partial file is
removed, a declared `Content-Length` over the cap does not open the
body.

Same pass, R6's bound is not closed. R6, exact text:

> In both cases a second failure of the same class ends that item's
> attempt for this request: at most two network attempts per item
> per batch, and at most one `files.get`.

A 401 then a 403 is two classes. Literal reading: GET (401) + token
refresh + GET (403) + `files.get` + GET = three image GETs. The
prose cap and the class machine disagree. **Hard-cap at two image
GETs and one `files.get` per item per batch, regardless of class
sequence.** Add AC4c for the 401-then-403 fixture.

---

**5. AC14's `isDownloaded` alternative cannot observe datalessness
on this extension.**

AC14, exact text:

> …every item still reports dataless — asserted by the `SF_DATALESS`
> flag via `getattrlist`/`stat -f %Xf` (or
> `NSFileProviderItem.isDownloaded == false` through
> `enumeratorForMaterializedItems()`), **not** by `brctl`…

`SF_DATALESS` is real (`sys/stat.h:359`, `0x40000000`). Declining
`brctl` is right. The parenthetical is not.

`NSFileProviderItem.h:526–527`, verbatim:

> When using `NSFileProviderReplicatedExtension`, downloaded and
> downloading are ignored, as they can be inferred from the result
> of calls to `fetchContentsForItemWithIdentifier`.

SCR-0004 clause 1 requires a replicated extension. SCR-0009 clause 5
already struck the same `isDownloaded` mechanism for badges. A test
that takes the “or” and reads `isDownloaded == false` off an item
the materialized-items enumerator returned — or off any item the
extension emitted — is asserting a property the system does not
consume. The enumerator membership *itself* is the signal: an
identifier present in `enumeratorForMaterializedItems()` is
materialized; one absent is not.

**Correction — replace the assertion in AC14 with:**

> asserted by the `SF_DATALESS` flag via `getattrlist` / `stat -f
> %Xf`, and independently by the identifier being absent from
> `enumeratorForMaterializedItems()`. Do not read
> `NSFileProviderItem.isDownloaded`; the header ignores it on a
> replicated extension.

### Requirements with no covering AC (not otherwise above)

- **Store-row-without-thumbnail-fields.** Finding 1. AC3c is the
  missing gate.
- **R6 mixed-class sequence.** Finding 4, AC4c.
- **R25's two events.** Finding 3: AC19 currently ORs them.
- **R3 `supportsAllDrives` / `resourceKey`.** No AC that a shared-drive
  or link-shared identifier's `files.get` carries them. Fold into
  AC3c once SCR-0001 has `resourceKey` (already required by the
  SCR-0011 review).
- **R20 on cancellation.** AC10 checks the completion error, not
  that `completedUnitCount` equals the number of per-item handlers
  that actually landed. Cheap to add; not a blocker.

### Not defects

- R1 conformance, availability, Swift name. Matches the 26.5 header.
- R2 / AC1's content-collaborator half. The decidable proxy is the
  right shape. Only the “yields images” half is under-specified
  (finding 1).
- R3a unmodified URL. Confirmed: no size parameter on `files.get` /
  `files.list` / the `files` resource.
- R4 access-by-`thumbnailLink`. Verbatim Google.
- R5 allowlist + redirect + bearer. `lh3.googleusercontent.com`
  matches “ends with `.googleusercontent.com`”;
  `googleusercontent.com.attacker.test` does not. AC15's two
  negative hosts are the right tests.
- R7 living outside the replica path. Right place.
- R8 cache hits with no network. Right.
- R9 Image I/O from leading bytes. Right, and independent of
  `Content-Type`.
- R10 / R11 streaming and the 2 MB cap, as a mechanism. The *outcome*
  of the cap is finding 4.
- R12 LRU + read leases. Right shape for a shared container.
- R13 dedicated scheduler / `URLSession` / token bucket. AC6 / AC6b
  are assertable.
- R15 `(nil, nil)`, no placeholder. Header-correct.
- R16's intent for 429 / 5xx / offline. Right; only the oversize
  membership is wrong.
- R17 no user-visible error on 429. Follows `DESIGN.md`. AC8's
  “error-state collaborator (SCR-0018)” is this spec's test seam,
  not a collaborator 0018 actually names — acceptable.
- R18–R22 protocol mechanics, including the explicit “R21 is our
  choice” note. Header-correct.
- R23 no `files.export`. Right. The versioning consequence is
  finding 2, not the export ban.
- R24 AppCore seam. Right.
- Out of scope. QuickLook, Spotlight, badges, `fetchContents`,
  Workspace export, local render, prefetch: correctly cut.
- The brief-widening table. Honest. R14 is the one product decision
  and is settled in Job 2, not left for a human.
- Quota honesty on the `thumbnailLink` GET. The limits page does
  not name it.

---

## Job 2 — Open questions, decided

None of these wait on a human. Several wait on a device measurement;
those get a shipping default and a recorded cost.

### 1. Does QuickLook on a dataless item force materialization?

**Decision.** Out of scope for this spec, as written. Do not block.
If a later device check shows Space-bar / column-view preview calls
`fetchContents`, that is a SCR-0006 load-profile fact (0006 already
lists it as its own OQ4). It does not change R1–R25.

**Reasoning.** Every source, including this spec, already marks it
unknown. This feature's job is the thumbnail protocol. Building a
custom QuickLook extension to dodge a possible materialization is
the thing the brief put out of scope.

**Cost if wrong.** Column-view browsing downloads content. That is
expensive, and it is SCR-0006's storm, not a reason to locally
render thumbnails (which would *also* download content).

**Spec edit.** Close: “Not blocking. Out of scope. Measure on the
first real domain and record the result on SCR-0006, not here.”

### 2. Does a `thumbnailLink` GET count against the 325,000 units/min
budget?

**Decision.** No. It is not a Drive API method. R17's “does not
pause content transfers” stands. A 429 from the thumbnail host
still backs off the thumbnail scheduler only.

**Reasoning.** Usage limits (2026-07-31) prices *methods*:
`files.get` 5, `files.list` 100, `files.download` 200. The GET
target is a `thumbnailLink` host (`googleusercontent.com` and
kin), not `googleapis.com/drive/v3/files`. Nothing on that page
or on the `files` resource says the CDN GET is `files.download`.

**Cost if wrong.** If Google ever meters it as a download (200
units), a 1,000-item icon-view burst is 200,000 units and R17
must share a budget. The host-429 path still bounds us. Revisit
only if a live capture shows a Drive-quota error on the CDN GET.

**Spec edit.** Close OQ2. Add to R17: “Decided 2026-08-15: the
`thumbnailLink` GET is not a priced Drive method; it does not
share the 325,000-unit budget. A 429 from the thumbnail host is
still R17.”

### 3. Does the system cache a `(nil, nil)` result?

**Decision.** Unknown, and we do not need to know to ship. Keep
R16 (transient → `NSError`) and R15 (genuine absence →
`(nil, nil)`). Oversize moves to R15's outcome (finding 4).

**Reasoning.** The header says it caches *thumbnails* and
invalidates on `contentVersion`. It does not mention negative
caching. Using `(nil, nil)` for a 429 is the one reading that
could blank an item until the next content change. Using an
error for a permanent condition (oversize) is the one reading
that retries forever. Each terminal is used where retry can /
cannot help.

**Cost if wrong.** If the system also caches an `NSError` as
“no thumbnail”, R16 does not save us and the device check in
Risks (recovered network repopulates without a content change)
is the real gate. If it does not cache `(nil, nil)`, R16 is
slightly conservative and costs a retry. Cheap.

**Spec edit.** Close: “Unresolved at the header. Ship R15/R16
as amended by finding 4. The device check in Risks remains a
release soak, not a merge gate.”

### 4. How many distinct `requestedSize` values does Finder request?

**Decision.** Do not block. Do not put `requestedSize` in the
disk-cache key until a documented size parameter exists (OQ6).

**Reasoning.** Under R3a every size fetches the same URL and
stores the same bytes. Partitioning on size multiplies disk by
the answer to this question for no image gain. The brief asked
for `{id, version, size}` on the assumption that size changes
the bytes. It does not, on any page Google publishes.

**Cost if wrong.** If Finder asks for many sizes and a later
documented size API appears, we add the component back and
repaint the cache. Until then we waste nothing. The opposite
ships a 200 MB budget that holds four copies of one image.

**Spec edit.** Close. See OQ6 for the R7 / AC3 edit.

### 5. Does Drive populate `thumbnailLink` for every Workspace type?

**Decision.** Do not claim it does. Same path for every
`vnd.google-apps.*` item (R23). Absence is R15. AC13 is a
fixture that *has* a link, not a survey of live MIME types.

**Reasoning.** Google's `files` resource says the link is
present “if available” and only when the app can access
content. It does not enumerate MIME types. Docs / Sheets /
Slides commonly have a first-page preview; Forms / Sites /
Jam often do not. Inventing a matrix would be the false
public claim `docs/MARKETING-FEATURES.md` exists to stop.

**Cost if wrong.** Some Workspace kinds show Finder's generic
icon. That is what `(nil, nil)` is for. It is not a reason to
call `files.export` or to render locally.

**Spec edit.** Close. Qualify AC13: “a Google Doc fixture
whose stored / `files.get` metadata includes a `thumbnailLink`.”
Do not assert Sheets or Slides in this AC.

### 6. Can a thumbnail be requested at a chosen size?

**Decision.** No, not by any documented parameter. R3a stands:
fetch the link unmodified; hand the bytes to the system even
when the pixel size differs from `requestedSize`. Drop
`requestedSize` from the disk-cache key.

**Reasoning.** `files.get` query parameters are
`acknowledgeAbuse`, `supportsAllDrives`,
`includePermissionsForView`, `includeLabels` (and the
deprecated team-drive aliases). None is a size. The `files`
resource has no size field on `thumbnailLink`. `sz=` /
`=s220` suffixes on `googleusercontent` URLs are
undocumented Drive-URL behaviour, which R3a already refuses
to depend on.

**Cost if wrong.** We serve one (often larger-than-icon)
image for every Finder size. CPU to downscale sits in the
system, not in the extension. If Google later documents a
size parameter, R3a, R7 and AC3 gain it in one change.

**Spec edit.** Close OQ6. Replace R7's key with
`{driveFileId, thumbnailVersion}`. Replace the last clause of
AC3:

> Two batches for the same `{fileId, thumbnailVersion}`
> produce one HTTP request; changing only `thumbnailVersion`
> produces a second; changing only `requestedSize` produces
> **no** second request and the returned bytes are
> byte-identical — `requestedSize` is not a cache partition
> until a documented sizing parameter exists.

### 7. Does SCR-0005 persist the thumbnail fields? (already
“resolved”, and the resolution is wrong)

**Decision.** It does not, and R3 as written does not cover
that. Finding 1 is the correction. This is a cross-spec
dependency, not work inside the thumbnail scheduler.

**Reasoning.** Quoted in finding 1. OQ7's “one `files.get`
per item” is the opposite of the clause it cites.

**Cost if wrong.** Shipping 0012 against 0005/0001 as they
stand ships a feature whose every AC can pass and whose
Finder window is empty. That is the vacuous-green failure
this review exists to catch.

**Spec edit.** Replace OQ7 with:

> Settled 2026-08-15 (out-of-family): SCR-0005 does not
> persist `thumbnailLink` / `thumbnailVersion` / `hasThumbnail`,
> and SCR-0001 R5 has no columns for them. R3's “no cached
> metadata” fallback does **not** cover an existing row with
> those columns empty — that path currently returns
> `(nil, nil)` and issues no `files.get`. The fix is finding
> 1 (schema + `fields` on `files.list` *and* `changes.list` +
> R3 rewritten). It is a prerequisite of this feature, owned
> by SCR-0001 / SCR-0005, not by this spec's scheduler.

### R14 — the trade-off the spec left open

The spec's “Where this spec goes beyond the brief” leaves
R14 for a human. Decided here.

**Decision.** Keep a strict freeze, but only for
`fetchContents` whose `NSFileProviderRequest.isSystemRequest`
is false. Cache hits still serve. Pin-queue /
`requestDownloadForItem` work (SCR-0015 Arm B) and
system-initiated refetches do **not** freeze thumbnails.
Weighted share is not specified.

**Reasoning.** The brief asked that thumbnails “do not
compete with a user-initiated download for bandwidth.” The
user waiting on an open is `fetchContents` with
`isFileViewerRequest == true` (Finder) or, more broadly, any
non-system `fetchContents` (`cat` on a dataless file is
user-initiated and is *not* a file-viewer request —
`NSFileProviderRequest.h:28–38`). A Keep Offline of 10,000
blobs is also user-initiated in the product sense, but it is
a tracked background commitment with its own progress
(DESIGN.md's asymmetry; SCR-0015 R8). Freezing icon-view for
the length of that job is the worse product, and it is what
R14 as written does, because every pin download is a
`fetchContents`.

The header gives a discriminator that is valid on
`fetchContents` and does not exist on the thumbnail method
(no `NSFileProviderRequest` there). The content collaborator
records `isSystemRequest` per in-flight fetch; the thumbnail
scheduler reads that count. Assertable at the AppCore seam.

**Cost if wrong.** If `requestDownloadForItem` arrives as
`isSystemRequest == false`, pin jobs freeze previews again
and we add an explicit “pin-queue” signal from SCR-0015.
If we froze on every `fetchContents`, gallery view goes
blank for the whole of Keep Offline. Recoverable either
way; the first failure is the one we can add a flag for,
the second is a day of blank icons.

**Spec edit.** Replace R14 with:

> 14. **Admission control, strict form, interactive fetches
>     only.** While the count of in-flight `fetchContents`
>     whose request has `isSystemRequest == false` is greater
>     than zero, the thumbnail scheduler admits no new
>     network request. It resumes when that count reaches
>     zero. Cache hits (R8) are still served. System-initiated
>     refetches (`isSystemRequest == true`) and SCR-0015
>     pin-queue downloads do not increment the count.
>     Bandwidth sharing is still not observable at the
>     AppCore seam; this is the assertable proxy for “do not
>     compete with a user-initiated open.”

AC7's fixture is a non-system `fetchContents`. Add AC7b: a
system-request download in flight does not delay a thumbnail
GET.

---

## Cross-spec changes this review requires

These land in the specs named, not here:

- **SCR-0001** — `items` gains `thumbnail_link` (nullable text,
  not a cache key), `thumbnail_version` (text, `int64` on the
  wire), `has_thumbnail` (nullable bool, tri-state). Same
  `(domain_id, file_id)` key as the rest of the table.
  `resourceKey` is already owed by the SCR-0011 review; R3's
  `files.get` needs it.
- **SCR-0005** — `fields` on every `files.list` and
  `changes.list` includes those three, in addition to what
  clause 5 and SCR-0009 Q1 already require. Out of scope may
  keep “thumbnail *fetch*”, but it cannot keep the columns.
- **SCR-0011** — clause 10's `contentVersion` digest includes
  `thumbnailVersion` (finding 2). Stub bytes stay `url` +
  `doc_id`.
- **SCR-0004** — no edit. 16a already settled sign-out.
  This spec follows it (finding 3).
- **SCR-0015** — no edit if `requestDownloadForItem`-triggered
  `fetchContents` is `isSystemRequest == true`. If a device
  check shows otherwise, 0015 exposes a pin-queue in-flight
  count that R14 will ignore.

No mock is named and none was reviewed. `DESIGN.md` did not
need a thumbnail clause.
