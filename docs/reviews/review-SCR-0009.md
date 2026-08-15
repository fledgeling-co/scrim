# Out-of-family spec review — SCR-0009

**Reviewer:** grok-4.6 at high effort — a different model family than the one
that drafted and in-family-reviewed this spec.
**Why it matters:** the spec's own Review provenance records that the only
adversarial pass was in-family (`Lane: in-family — logged downgrade`), so
shared blind spots were unexcluded. Codex (`gpt-5.6-sol`) is rate-limited
until 2026-08-20. This lane is not Codex; it is outside that family, which
is the property the gate was buying. Recorded as a substitution, not as the
original gate.
**Date:** 2026-08-15
**Scope:** `docs/specs/spec-SCR-0009.md` in full, plus `spec-SCR-0001.md`,
`spec-SCR-0004.md`, `spec-SCR-0005.md`, `spec-SCR-0006.md`, `spec-SCR-0017.md`,
`spec-SCR-0018.md`, `DESIGN.md`, `design/mocks/html/finder-item-states.html`,
and first-party sources — not the research corpus:

- Shipping SDK, `MacOSX26.5.sdk` (`xcrun --sdk macosx --show-sdk-path` →
  `/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk`):
  `FileProvider.framework/Headers/{NSFileProviderItemDecoration,NSFileProviderItem,NSFileProviderDefines,NSFileProviderManager}.h`
- Apple's published protocol page
  (`developer.apple.com/tutorials/data/documentation/fileprovider/nsfileprovideritemdecorating.md`)
- Drive v3 File schema via
  `https://www.googleapis.com/discovery/v1/apis/drive/v3/rest`
- Google's `fields` guide and Usage limits page

---

## Job 1 — Refute

### Header and Drive claims that are correct

These were re-read from the headers and from Google's own pages, not from
the spec's paraphrase or from `docs/deep-research/`.

- **Conformance is on the item.**
  `NSFileProviderItemDecoration.h`: “To adopt this protocol, implement the
  `-decorations` method on your `NSFileProviderItem`.” The protocol refines
  `NSFileProviderItem`. Clause 1 is right; putting this on
  `NSFileProviderReplicatedExtension` would not compile.
- **Plist shape.** Decorations are declared as `NSFileProviderDecorations`
  under `NSExtension`. The example keys `Identifier`, `BadgeImageType`,
  `Category` match. The first-only rule for `Badge` and `FolderBadge` is
  verbatim in the header (“Only the first badge is displayed”).
- **Artwork UTI.** “The UTI must conform to `com.apple.icon-decoration.badge`.”
  Clause 3's host-vs-extension warning (R4 / AC5) is the right failure mode.
- **Availability.** Both the header (`FILEPROVIDER_API_AVAILABILITY_V3_IOS` =
  `API_AVAILABLE(macos(11.0), ios(16.0))`) and Apple's published
  availability metadata (`macOS: 11.0.0 -`) put
  `NSFileProviderItemDecorating` at macOS 11.0. The 14.0 deployment target
  is above the floor. Q5 is settled below; A2's type-structure consequence
  does not land.
- **`itemVersion.metadataVersion` is on `NSFileProviderItemVersion`, not
  the item.** Clause 13's parenthetical is right. Components are capped at
  128 bytes (`NSFileProviderItem.h` 82–86).
- **`isUploading` / `isUploaded` still inform the cloud badge** on a
  replicated extension (`NSFileProviderItem.h` 500–507). The product choice
  not to spend a custom Badge on uploading / on-this-Mac is right.
- **Drive quota is per method, not per field.** Official Usage limits
  (updated 2026-07-31): `files.list` = 100 units, `files.get` = 5 units,
  325,000 units/min/user. The `fields` guide describes a response filter
  for performance; it does not appear in the per-method table. The Context
  inference that widening an already-issued list costs no extra quota is
  the ordinary reading of Google's own pages.
- **A3 is a sound product choice**, and Google's File schema now supplies
  the discriminator the corpus did not name (Q1 below).

### Findings

**1. Clause 8 contradicts SCR-0018, mis-cites SCR-0001, and disagrees
with SCR-0017 about which item is badged.**

Clause 8, exact text:

> Needs-attention shall be returned only for durable, user-actionable
> failure on that item: revoked authorization for the item's domain,
> `insufficientQuota` (Drive full), local disk exhaustion, or an
> unresolved conflict copy. It shall **not** be returned for rate
> limiting, automatic eviction, or the host being offline, per
> `DESIGN.md`. This list is the contract SCR-0018's error `class` column
> (SCR-0001 clause 12) must be able to satisfy: exactly these four
> classes map to needs-attention and no others.

Three other specs already own pieces of this list, and none of them
matches it.

- **SCR-0018 clause 15:** “Only `signedOut` and `driveFull` shall count
  toward the menu bar's ‘needs attention’ total;
  `rateLimited`, `localDiskPressure` and `offline` shall not.”
- **SCR-0018 Out of scope:** “Finder badges and the needs-attention
  decoration — SCR-0009, which consumes clause 15's set.”
  Clause 15's set is `{signedOut, driveFull}`. Clause 8's set is
  `{revoked-auth, insufficientQuota, disk-exhaustion, conflict-copy}`.
  Those are not the same set, and 0018's sentence claiming they are is
  false.
- **SCR-0018's classifier** returns a `cause`
  (`signedOut` / `driveFull` / `rateLimited` / `localDiskPressure` /
  `offline` / `other` / `none`). It has no conflict cause — conflicts
  are out of scope there and belong to SCR-0017. It also folds `ENOSPC`
  and system eviction into one cause (`localDiskPressure`) and then
  excludes the whole cause from needs-attention. Clause 8 needs the
  split 0018 refuses to make.
- **SCR-0001 clause 12** is not a four-class column. It is a
  fault / non-fault `class` that must be able to represent rate
  limiting, automatic eviction and offline as non-faults. It cannot
  “satisfy” clause 8's four Finder-badge classes; the schema is a
  different shape.
- **SCR-0017 clause 15:** “An open conflict record shall set durable
  needs-attention state on the **original** item, which SCR-0009
  renders.” Clause 8 says “an unresolved conflict copy”, which a
  reader can take as badging the copy. The original is the one that
  still has the user's name.
- **Internal:** “failure on that item” and “revoked authorization for
  the item's domain” cannot both be true. Auth loss is account-level.
  Badging every item in the domain is the first-sync-paints-the-Drive
  red failure R3 already names, just triggered by sign-out instead of
  a 403.

The two surfaces have different jobs. The menu bar groups by cause
(one `signedOut` row per account). Finder badges a stuck *item*.
Clause 8 should say that, drop the domain-wide auth case, name the
conflict item the way SCR-0017 already does, and stop pointing at a
column that does not exist.

**Replacement for clause 8:**

> Needs-attention shall be returned only for durable, user-actionable
> failure **on that item**: `insufficientQuota` (Drive full) recorded
> against the item, local disk exhaustion (`ENOSPC`) recorded against
> the item, or an open conflict record whose **original** is that item
> (SCR-0017 clause 15). It shall **not** be returned for revoked
> authorization (account-level; the menu bar owns `signedOut` —
> SCR-0018), rate limiting, automatic eviction, or the host being
> offline, per `DESIGN.md`. This is the Finder-badge set. It is not
> SCR-0018 clause 15's menu-bar set (`signedOut` + `driveFull` only)
> and it is not SCR-0001 clause 12's fault / non-fault `class`.
> SCR-0018's sentence that this spec “consumes clause 15's set” is
> false and must be struck there. If SCR-0018's classifier cannot
> tell `ENOSPC` from eviction, that is a defect in the classifier
> (it already claims to produce `localDiskPressure` from `ENOSPC`
> *or* from eviction), not a reason to badge eviction.

**AC2** currently says “each of the four clause-8 error causes”. After
the edit that is three causes (quota, `ENOSPC`, open conflict on the
original). Rewrite the cross-product to those three.

**Required edit on SCR-0018** (not made here): delete “which consumes
clause 15's set” from its Out of scope line.

---

**2. Clause 5 (and the named mock) tell a replicated extension to set
properties the shipping header says it ignores.**

Clause 5, exact text:

> No custom decoration shall be declared or returned for cloud-only,
> downloading, uploading or on-this-Mac. Those states are conveyed by
> returning correct `isDownloaded` / `isDownloading` / `isUploading`
> on the item, which Finder draws where it elects to.

`NSFileProviderItem.h` 523–527, verbatim:

> When using `NSFileProviderExtension`, downloaded and downloading are
> used to inform the cloud badge which will be shown on the item.
>
> When using `NSFileProviderReplicatedExtension`, downloaded and
> downloading are ignored, as they can be inferred from the result of
> calls to `fetchContentsForItemWithIdentifier`.

SCR-0004 clause 1 requires a replicated extension. SCR-0006 already
describes the pie as a consequence of `fetchContents` being open, not
of `isDownloading`. The named mock
(`design/mocks/html/finder-item-states.html` row 1) still says
“macOS, from `isDownloaded`”.

The *product* decision is right: do not spend the one `Badge` slot on
states the system already draws. The *mechanism* is the legacy
extension's. Returning those two booleans on this item type does
nothing. `isUploading` / `isUploaded` remain live (same header,
500–507).

**Replacement for the second sentence of clause 5:**

> Those states are conveyed by the replicated extension's own
> materialization path — the system infers cloud-only / downloading
> from `fetchContents` (the header states `isDownloaded` /
> `isDownloading` are ignored on `NSFileProviderReplicatedExtension`)
> and draws uploading / evictability from `isUploading` /
> `isUploaded`. Finder draws what it elects to. Because that
> rendering is documented for the replicated path but not guaranteed
> in every Finder view (see the `INSUFFICIENT_EVIDENCE` note in
> Context), the menu-bar surface (SCR-0008) — not Finder — is the
> surface that must always show transfer state.

---

**3. Clause 13 requires a `metadataVersion` bump the header says is
neither necessary nor sufficient, contradicts SCR-0005's derivation,
and signals only `.workingSet` — which SCR-0005 already says will
miss the folder the user is looking at.**

Clause 13, exact text:

> A change in an item's decoration set shall be published as a
> metadata change: the item's `itemVersion.metadataVersion` (the
> `NSFileProviderItemVersion` field, not a property on the item)
> shall differ from the previously reported value, and the extension
> shall call `signalEnumerator(for: .workingSet)` so Finder re-reads
> the item.

Three independent problems.

**(a) The shipping header.** `NSFileProviderItem.h` 106–114:

> The system will store this version, but otherwise ignore it:
> - metadata changes on an item will be applied even if the
>   metadataVersion remains unchanged
> - if the metadata version changes without any corresponding
>   observable changes in the metadata returned to the system, the
>   system will simply store the updated metadata version

A decoration change is an observable metadata change. Bumping
`metadataVersion` is not what makes the system apply it. Bumping
`contentVersion` *would* be load-bearing, and in the wrong
direction: the same header (93–97) says a `contentVersion` change
makes the system “assume that the contents have changed and will
trigger a redownload if necessary.” Q2's “or does content version
also have to move?” must be answered **no**.

**(b) SCR-0005 clause 5.** `metadataVersion` “derives from
`version + name + parents + trashed` plus the capabilities subset.”
Pin, error and decoration are not in that expression. A pin or an
`ENOSPC` cannot change `metadataVersion` under 0005 as written.
Clause 13 therefore either silently extends 0005's formula — which
0005 does not permit — or it is unsatisfiable for every local-only
decoration change.

**(c) Signalling.** SCR-0005 clause 19: after a change, signal each
affected **parent**, then `.workingSet` only when an affected item
is a working-set member. The same spec's clause 20 writes only the
`materialized` reason; `pinned` is SCR-0015's. A newly pinned
cloud-only folder the user is looking at is therefore often *not* a
working-set member. `signalEnumerator(for: .workingSet)` alone does
not refresh an active folder enumerator. AC7 (“pin a folder; the
badge appears in Finder within 30 seconds”) can fail with a correct
resolver.

**Replacement for clause 13:**

> A change in an item's decoration set is a metadata change. The
> extension shall return the new `decorations` array from
> enumeration and from `item(for:request:completionHandler:)`, and
> shall call `signalEnumerator(for:)` once per affected **parent
> container** and once for `.workingSet` (SCR-0005 clause 19's
> rule, applied to a local change). It shall **not** change
> `itemVersion.contentVersion` — the header treats that as a
> content change and will re-download. It need not change
> `itemVersion.metadataVersion`: the header states metadata is
> applied even when that component is unchanged, and SCR-0005
> clause 5 derives `metadataVersion` from Drive fields that a pin
> or a local error does not move. If AC7 shows Finder not
> redrawing under that signalling, add a local component to
> SCR-0005's `metadataVersion` derivation (a change to 0005, not a
> silent fork here) and re-measure. No build ships that needs a
> Finder relaunch, remount or domain re-add for a badge to update.

---

**4. The `Sharing` decoration is specified as artwork. The shipping
header says it is a string. The named mock then fails this spec's
own silhouette rule.**

Clause 2 declares `scrim.fledgeling.app.fileprovider.shared` with Category
`Sharing` and title “Shared with others.” Clause 4 requires `--cool`
artwork and a distinct silhouette. AC9 requires rendering that badge
over a file icon and a folder icon at 16 / 32 / 512 pt, including
greyscale. AC5 requires `BadgeImageType` and a
`com.apple.icon-decoration.badge` UTI on every shipped decoration,
Sharing included.

`NSFileProviderItemDecoration.h` 55–59, category table, verbatim:

> Category     | Location
> Badge        | On top of the icon. The decoration is an image, taken from the BadgeImageType key. Only the first badge is displayed.
> Sharing      | Adjacent to the icon. The decoration is a **string**, taken from the **Label** key. Only the first label is displayed.
> FolderBadge  | Embossed on top of the folder icon. The image from the BadgeImageType key will be embossed. Only the first badge is displayed. Only valid for folders.

The same header's key table names `Label`, not `LocalizedTitle`.
The XML example (and Apple's published protocol page) uses
`LocalizedTitle`. Apple's published page then describes Sharing as
“the badge **image** below the icon” — which is the corpus reading
this spec followed, and which contradicts the shipping header in
the same SDK. The compiled contract is the header.

Two concrete failures follow even before runtime:

- The named mock draws Shared and Needs-attention as the same
  filled circle, differing only by `--cool` / `--bad`. Clause 4 and
  AC9(a) require a silhouette difference that survives greyscale.
  The mock this spec names cannot pass AC9.
- **AC6**, exact text: “for every combination of `isDownloaded` /
  `isDownloading` / `isUploading` with the item absent from the pin
  set and carrying no clause-8 error, the resolver returns an empty
  decoration array.” A shared, unpinned, healthy item must return
  the Sharing identifier (clause 7, AC4). If clause 12 ships
  Sharing, AC6 fails on the only interesting cell; if Sharing is
  cut, AC6 passes by skipping the case it should have excluded.

**Replacement for the Sharing rows of clauses 2, 3, 4 and for AC6 / AC9:**

Clause 2's third decoration stays, decided by Q1 (it ships). Add:

> The `Sharing` entry's user-visible text is the `Label` key (header
> category table). Also set `LocalizedTitle` to the same literal,
> because Apple's own example uses that key and the two first-party
> sources disagree. `Sharing` is a string adjacent to the icon, not
> an image; `BadgeImageType` and a badge UTI are not required for
> it and shall not be tested as if they were.

Clause 3 applies “one UTI per shipped decoration” only to
decorations whose category uses `BadgeImageType` (`Badge`, and
`FolderBadge` if A1 ever fires).

Clause 4's silhouette / `--cool` artwork sentence applies to the
two `Badge` decorations only.

**AC6** — insert “and not shared” into the given:

> for every combination of `isUploaded` / `isUploading` (the
> replicated-live flags; not `isDownloaded` / `isDownloading`,
> which the header ignores) with the item absent from the pin set,
> carrying no clause-8 error, **and not shared**, the resolver
> returns an empty decoration array.

**AC9** — drop the shared cell from the contact sheet. The Sharing
decoration is asserted as the adjacent string “Shared with others”
in the same manual session, not as a 16 pt silhouette.

---

### Requirements with no covering AC (not otherwise above)

- **Unpinned + clause-8 error.** AC2's cross-product is `pinned ×
  {no error, each cause} × {shared, not shared}`. An unpinned item
  with quota / `ENOSPC` / an open conflict must still return
  `needsAttention` (clause 6). No cell covers it. Add the unpinned
  × error rows to AC2.
- **Clause 15** (DESIGN.md writing rules on decoration strings).
  The spec already says this is not machine-assertable and folds it
  into “the same gate as AC9.” AC9 as written is a silhouette /
  contrast sheet and never mentions copy. Either give clause 15 its
  own one-line check on the three titles, or say AC9(d) reads them
  against DESIGN.md. Not a blocker.
- **Clause 14's substitution form.** Correctly ungated: literals
  ship (Q4).

### Not defects

- Clause 1 (conformance on the item). Correct against the header.
- Clause 6's precedence function, and AC2's split of “exactly one
  Badge” from “the right winner.” The spec already caught its own
  vacuous-pass on this; that wording is good.
- AC3's honesty in R3 — it only proves the resolver does not invent
  an error from a cause labelled “rate limiting”; the classifier
  boundary is SCR-0018's. Correct, and still true after finding 1.
- AC5's insistence on the *extension* target's
  `UTExportedTypeDeclarations`. Right failure mode (R4). After
  finding 4 it should not require a UTI on the Sharing entry.
- AC7 / AC8 as manual Finder gates, with a 30 s bound and a
  no-relaunch rule. Right shape. Their signalling assumption is
  what finding 3 corrects.
- A3 (shared-by-me, not shared-with-me; shared-drive items do not
  all badge). Product choice, now backed by Google's own field
  descriptions (Q1).
- A4 (vector / multi-resolution artwork from design tokens, not
  literal hex). Fine for the two Badge decorations.
- A5 (resolver is a pure function of the shared store). Fine, and
  it is why decoration changes are local and must be signalled as
  local (finding 3).
- Declining custom badges for cloud-only / downloading / syncing.
  Right budget call; only the property names were wrong (finding 2).
- Out of scope. Coherent. Conflict-*creation* is SCR-0017's;
  this spec badges a record 0017 has already opened.
- R1 (one Badge slot is a hard limit). Matches the header.
- R6 (single-source risk on the mechanism). Confirmed: the
  published Apple page and the 26.5 header already disagree about
  Sharing. The header wins here.

`NSFileProviderItem` also exposes `isShared` and
`isSharedByCurrentUser`. The header does not say Finder draws a
glyph from them the way it used to draw the cloud badge from
`isDownloaded` on the legacy extension. They are the right
properties to *populate* from Q1's fields; they are not a reason to
drop the Sharing decoration without a measurement.

---

## Job 2 — Open questions, decided

None of these wait on a human. Q2/Q3 still have an AC7 measurement,
but the *decision* each question asked is recorded here so planning
does not re-open them.

### Q1 — Drive field for “shared with others”, and the quota inference

**Decision.** Request `shared` and `ownedByMe` on the `fields` mask
of every `files.list` / `changes.list` SCR-0005 already issues.
Return the Sharing identifier iff `shared == true` AND
`ownedByMe == true`. Shared-drive items leave both fields
unpopulated (Google's File schema, discovery document, 2026-08-15
read: “Not populated for items in shared drives”) and do not badge,
which is A3. The Sharing decoration **ships**. Widening `fields`
does not change the method's quota cost.

**Reasoning.** Google's File resource, verbatim:

- `shared` — “Output only. Whether the file has been shared. Not
  populated for items in shared drives.”
- `ownedByMe` — “Output only. Whether the user owns the file. Not
  populated for items in shared drives.”
- `sharingUser` — “The user who shared the file with the requesting
  user, if applicable.”
- `sharedWithMeTime` — “The time at which the file was shared with
  the user, if applicable.”

There is no `sharedWithMe` *field* on File; that token is a
`files.list` search operator. `shared` alone does not give A3 —
a file shared *with* the user is also `shared`. The conjunction
`shared && ownedByMe` is exactly “I own it and it has been shared
outward.” `sharingUser` / `sharedWithMeTime` are the inverse and
are not needed once `ownedByMe` is present.

`permissions` is the wrong cheap field: “only available if the
requesting user can share the file. Not populated for items in
shared drives.” It is a nested array, not a boolean, and is how
you accidentally turn a list into a permissions dump.

Quota: Usage limits prices *methods*. The fields guide is explicit
that `fields` is a FieldMask for response filtering and
performance. A `files.get` per item would be 5 × N and is the
thing clause 12 already refuses. Adding two booleans to a list
SCR-0005 must already mask (its own clause 5 needs
`md5Checksum` / `headRevisionId` / `version` / `parents`, which
are not in the default `kind,id,name,mimeType` set) costs no extra
units.

**Cost if wrong.** If `ownedByMe` is false for a file the user
created and then transferred, we under-badge. If Google starts
populating `shared` on shared-drive items, A3 still holds because
`ownedByMe` stays unpopulated there. If field selection ever did
change quota, clause 12's fallback (cut Sharing) still applies —
but Google's pages give no reason to expect that.

**Spec edit.** Replace the open Q1 bullet with a Decisions entry,
and replace the first two sentences of clause 12 with:

> The `shared` decoration is driven from Drive `shared` and
> `ownedByMe`, added to the `fields` selection of every
> `files.list` / `changes.list` SCR-0005 issues. The identifier is
> returned only when both are true. Shared-drive items, on which
> Google does not populate either field, do not badge. This adds no
> Drive request per item and no extra quota units. SCR-0005 as
> written specifies pagination but no `fields` selection at all;
> adding these two booleans is part of the mask 0005 already owes
> its own clause 5.

---

### Q2 — Does Finder redraw on a decoration change, or must content
version move?

**Decision.** Content version must **not** move. Signalling is
parent container(s) + `.workingSet` (finding 3). `metadataVersion`
is not required by the header. AC7 remains the ship gate; if it
fails, extend SCR-0005's `metadataVersion` derivation with a local
decoration component and re-measure. Do not remount, relaunch, or
bump `contentVersion`.

**Reasoning.** Quoted in finding 3. A `contentVersion` change is
documented as a content change that schedules a redownload. Using
it to refresh a badge would refetch every pinned file on unpin.

**Cost if wrong.** Stale badges, which R2 already names as “the pin
did not work.” AC7 is the measurement that catches it before
ship. The cost of the conservative extra (also bumping
`metadataVersion` after a failed AC7) is a one-line change to
0005's hasher, not a content refetch.

**Spec edit.** Apply finding 3's replacement for clause 13. Replace
the Q2 bullet with: “Settled 2026-08-15 (out-of-family): do not
move `contentVersion`. AC7 is the redraw measurement, not a licence
to bump content.”

---

### Q3 — Is `Badge` drawn on folders?

**Decision.** Yes. `Badge` is the general overlay; `FolderBadge` is
an additional folders-only embossed slot. Do not declare
`FolderBadge` in this release. A1's fallback fires only if AC7's
pinned-folder check fails on a live domain.

**Reasoning.** The header's category table restricts `FolderBadge`
(“Only valid for folders”). It does not restrict `Badge`. If
`Badge` were files-only, the table would say so the way it says so
for `FolderBadge`. The acceptance sketch's “pinned folder shows the
kept-offline badge” is therefore the primary path, not a hope.

**Cost if wrong.** AC7 fails on the folder, A1 adds two
`FolderBadge` declarations (kept-offline + needs-attention) with
the same artwork, shipped count becomes 4, resolver still returns
the same identifiers. Additive, as A1 already says.

**Spec edit.** Replace the Q3 bullet with the decision above.
Leave A1 in place as the AC7-failure fallback, not as an open
question.

---

### Q4 — Missing `userInfo` key in a `LocalizedTitle` format

**Decision.** Ship literal titles. Do not use `NSStringFormat` /
`item.userInfo.*` in this release. Clause 14's existing fallback is
the shipped behaviour.

**Reasoning.** The header shows the substitution form and does not
document a missing key. An empty title is a failed VoiceOver label;
dropping the decoration would drop the badge. Neither is acceptable
on a needs-attention item. Literals (“Kept offline”, “Needs
attention”, “Shared with others”) satisfy clause 14 and DESIGN.md
on every item that can carry them. The enhancement is not worth an
undocumented render path.

**Cost if wrong.** Titles stay generic. A later release can add
substitution after AC7's session has shown what a missing key
does. No badge is lost.

**Spec edit.** Strike the last sentence of clause 14 that leaves
this open at build time. Record Q4 as settled toward literals.

---

### Q5 — Availability floor of `NSFileProviderItemDecorating`

**Decision.** The floor is macOS 11.0 / iOS 16.0. It sits below the
14.0 deployment target. No `@available` gate, no second item type,
no non-decorating enumeration path.

**Reasoning.** `NSFileProviderItemDecoration.h` marks both the
identifier typedef and the protocol `FILEPROVIDER_API_AVAILABILITY_V3_IOS`.
`NSFileProviderDefines.h` 19: that macro is
`API_AVAILABLE(macos(11.0), ios(16.0))`. Apple's published
availability metadata on the protocol page is `macOS: 11.0.0 -`.
Two first-party sources, same floor. A2's “unattested” is no
longer true.

**Cost if wrong.** If a future SDK retcons the floor above 14.0,
the build breaks at compile time on the conformance and is fixed
then with A2's type split. It cannot ship a silent runtime miss
on 14.0.

**Spec edit.** Replace A2's “unattested rather than confirmed”
sentence with the header citation above. Delete the type-structure
consequence. Close Q5.

---

## Cross-spec changes this review requires

These land in the specs named, not here:

- **SCR-0018** — strike “which consumes clause 15's set” from Out
  of scope. Finder badges and the menu-bar count are different
  sets (finding 1).
- **SCR-0005** — add a `fields` mask that includes at least what
  its own clause 5 needs, plus `shared` and `ownedByMe` (Q1). If
  AC7 fails under finding 3's signalling, add a local decoration
  component to the `metadataVersion` derivation; do not wait for
  0009 to fork it.
- **`design/mocks/html/finder-item-states.html`** — Shared and
  Needs-attention cannot share a circle (finding 4). Cloud-only is
  not drawn from `isDownloaded` on a replicated extension
  (finding 2).
