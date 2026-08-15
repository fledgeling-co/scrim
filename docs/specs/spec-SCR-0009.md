# spec-SCR-0009 — The states macOS does not draw

- **Status:** In Review — built 2026-08-15
- **Surface:** macos (File Provider extension + host asset catalog)
- **Priority:** P1
- **Brief:** `docs/features-to-triage/consumed/SCR-finder-badges-decorations.md`
- **Mock:** `design/mocks/html/finder-item-states.html`
- **Depends on:** SCR-0004 (the extension target and domain must exist), SCR-0001 (durable pin/error
  state), SCR-0005 (the Drive enumeration this spec must add a `fields` selection to — see clause 12),
  SCR-0018 (the error classifier whose output clause 8 constrains)

## Summary

Adopt `NSFileProviderItemDecorating` on the **item type** the extension returns from enumeration —
the protocol refines `NSFileProviderItem`, so the conformance and the `decorations` property live on
the item, not on `NSFileProviderReplicatedExtension` — and declare the matching decorations in the
extension's `Info.plist`, backed by one custom badge UTI each. The decorations cover exactly the
states macOS does not model itself: **kept offline**, **needs attention**, and (conditionally, see
clause 12) **shared**. Cloud-only, downloading and on-this-Mac get no custom badge: cloud-only and
downloading are inferred by the system from the `fetchContents` path (the header ignores
`isDownloaded` / `isDownloading` on a replicated extension — clause 5), `isUploading` / `isUploaded`
remain live and are returned, and Finder draws what it elects to draw.

The whole feature is shaped by one framework limit: macOS displays **only the first decoration in each
category** (`Badge`, `Sharing`, `FolderBadge`). Kept-offline and needs-attention both want the `Badge`
slot, so the item must resolve to a single winner before it returns anything, and needs-attention wins.

## Context & evidence

- `docs/deep-research/claude-local.md` §3.2 is the authority for the mechanism. Two halves are required:
  implement `decorations` **on the item**, and declare an `NSFileProviderDecorations` array under
  `NSExtension` in the extension's `Info.plist`. Declared keys, verbatim: `Identifier`, `BadgeImageType`,
  `Category`, `LocalizedTitle`. Note the wording: the property is on the item, not on the extension.
- Same section, verbatim on artwork: `BadgeImageType` is "A UTI for the item's badge. To define the badge,
  create a new UTI that conforms to `com.apple.icon-decoration.badge` and set its icon." Confirmed by
  WWDC21 ("You provide custom artwork for the decorations via a UTType declared in your app"). Artwork is
  never an image path.
- Same section: "It only displays the first `Badge` image" — and likewise for `Sharing` and `FolderBadge`.
  Same section again recommends reserving the custom budget for states the system does not model. Note
  that its stated reason — that cloud-only and downloading "come free from
  `isDownloaded`/`isDownloading`" — is wrong for our extension type: the header ignores both on a
  replicated extension and infers them from `fetchContents` instead (clause 5). The *recommendation*
  survives; the mechanism it cites does not.
- **Corroboration is weaker than it looks.** `docs/deep-research/openai-gpt56.md` §1.9 states the same
  three categories and the same first-only rule, but cites the *same* Apple page
  (`developer.apple.com/documentation/fileprovider/nsfileprovideritemdecorating`) that `claude-local.md`
  §3.2 cites. `SYNTHESIS.md` restates it a third time from the same root. This is one primary source read
  by two backends, not three independent confirmations — the mechanism is well-sourced, but nothing in
  the corpus is a second *witness* to it, and anything Apple's page leaves out is unattested everywhere.
- `openai-gpt56.md` §1.9 proposes a decoration table including `shared` (Sharing) and `offline`
  ("FolderBadge or Badge"). Its `syncing` and `cloudOnly` rows are declined here for the reason above.
- **A caveat the corpus states explicitly and this spec must carry.** `openai-gpt56.md` §1.9 marks
  `<INSUFFICIENT_EVIDENCE>`: Apple's documentation "does not guarantee that every Finder view will render
  a pie chart, progress column, or Finder status-bar text for a third-party provider", and recommends
  specifying "system-native progress where Finder elects to display it". Clause 5 declines custom badges
  for cloud-only/downloading/uploading on the strength of a system rendering that is documented but not
  guaranteed. That is still the right call — a custom Badge cannot be spent on those states without
  displacing kept-offline or needs-attention — but it is a judgement, not a guarantee, and SCR-0008's
  menu bar remains the surface that must always show transfer state.
- `docs/deep-research/SYNTHESIS.md` ("Facts to design against"): "One badge per category … a four-state
  sync machine must resolve to a single winning decoration."
- `LocalizedTitle` is documented in `claude-local.md` §3.2 as taking `NSStringFormat` +
  `NSStringFormatValues` referencing `item.userInfo.*` keys. That is a description of what the key
  accepts, not a requirement to use substitution; a literal title is not ruled out anywhere in the
  corpus. Clause 14 is written accordingly.
- `docs/deep-research/claude-local.md` (domain lifecycle table) gives the refresh path:
  `signalEnumerator(for:completionHandler:)` with `.workingSet` for remote deltas.
- `claude-local.md` §5 gives the error vocabulary clause 8 draws from —
  `NSFileProviderError.insufficientQuota` among others — and names `signalErrorResolved(_:)` as the way
  to clear a signalled error.
- `DESIGN.md` supplies the palette assignment and one product rule that constrains the error badge:
  "Three of the four failure classes are not faults. Rate limiting, automatic eviction and offline are
  normal operation. Presenting them as errors generates support load for a system working correctly."
- Drive quota costs, for the Sharing-decoration decision: `files.list` = 100 units, `files.get` = 5 units,
  against 325,000 units/min/user (`claude-local.md` §5.3 quota table). A per-item read therefore costs
  5 units × item count. **Inference, not sourced:** that widening an already-issued `files.list`'s
  `fields` selection costs no additional quota. The §5.3 table prices *methods*, and neither it nor the
  Google limits page it cites says anything about field selection changing a method's cost. The
  inference is the ordinary reading of a per-method quota, and clause 12 depends on it; if planning
  finds it wrong, clause 12's economics change and its fallback applies.

## Requirements

1. The item type returned by enumeration and by `item(for:request:completionHandler:)` shall conform to
   `NSFileProviderItemDecorating` and expose a `decorations` array of
   `NSFileProviderItemDecorationIdentifier` values. The conformance is on the item, not on the extension
   class.
2. Two decorations shall always be declared, under `NSExtension` → `NSFileProviderDecorations` in the
   File Provider extension's `Info.plist`, each with all four documented keys (`Identifier`,
   `BadgeImageType`, `Category`, `LocalizedTitle`):
   - `scrim.fledgeling.app.fileprovider.keptOffline` — Category `Badge` — "Kept offline"
   - `scrim.fledgeling.app.fileprovider.needsAttention` — Category `Badge` — "Needs attention"

   A third **ships** (Q1 is decided — see Decisions):
   - `scrim.fledgeling.app.fileprovider.shared` — Category `Sharing` — "Shared with others"

   **`Sharing` is a string, not artwork, and an earlier draft had this wrong.** Verbatim from
   `NSFileProviderItemDecoration.h`'s category table: *"Sharing | Adjacent to the icon. The decoration
   is a **string**, taken from the **Label** key. Only the first label is displayed."* Only `Badge`
   and `FolderBadge` take an image via `BadgeImageType`. Apple's *published web page* describes
   Sharing as "the badge image below the icon" — the corpus reading this spec followed — and it
   contradicts the shipping header in the same SDK. The compiled header is the contract.

   So the Sharing entry carries `Label` (the header's key) **and** `LocalizedTitle` set to the same
   literal, because Apple's own XML example uses `LocalizedTitle` and the two first-party sources
   disagree about which key is read. It carries no `BadgeImageType` and no badge UTI, and must not be
   tested as though it did.
3. One UTI per shipped decoration **whose category uses `BadgeImageType`** — that is `Badge`, and
   `FolderBadge` if A1 ever fires, but **not** `Sharing` — shall be declared as an exported type
   conforming to `com.apple.icon-decoration.badge`, in the **File Provider extension target's**
   `Info.plist`
   (`UTExportedTypeDeclarations`), each carrying its icon. No decoration shall reference an image file
   path, and no badge UTI shall be declared only in the host app (see R4).
4. Badge artwork shall follow `DESIGN.md` — this clause governs the two `Badge` decorations only,
   since `Sharing` renders as a string and has no artwork. Kept-offline uses `--lamp`, which
   `DESIGN.md` designates the single warm accent and reserves for materialization and pinned state;
   needs-attention uses `--bad`;
   shared uses `--cool` (informational, never success). Colour alone shall not carry the distinction —
   each badge shall differ from the others in silhouette as well as hue, so it survives greyscale,
   increased-contrast and the 16pt size where hue is barely readable. AC9 is the gate.
5. No custom decoration shall be declared or returned for cloud-only, downloading, uploading or
   on-this-Mac — the product decision is to keep the one `Badge` slot for something the system does
   not already draw. **But the mechanism named in an earlier draft was the legacy extension's and
   does nothing here.** Verbatim from `NSFileProviderItem.h` (shipping SDK, read 2026-08-15): *"When
   using `NSFileProviderReplicatedExtension`, downloaded and downloading are ignored, as they can be
   inferred from the result of calls to `fetchContentsForItemWithIdentifier`."* SCR-0004 clause 1
   requires a replicated extension, so returning `isDownloaded` / `isDownloading` accomplishes
   nothing at all; SCR-0006 already describes Finder's progress pie as a consequence of
   `fetchContents` being open rather than of a boolean.

   So: cloud-only and downloading are conveyed by the materialization path itself, and
   `isUploading` / `isUploaded` remain live and are still returned (same header). The named mock
   `design/mocks/html/finder-item-states.html` row 1 still reads "macOS, from `isDownloaded`" and
   needs that correction. Because the rendering is documented for the replicated path but not
   guaranteed in every Finder view (see the `INSUFFICIENT_EVIDENCE` note in Context), the menu-bar
   surface (SCR-0008) — not Finder — is the surface that must always show transfer state.
6. Badge resolution shall be a pure function of durable item state, returning **at most one** `Badge`
   identifier per item, with fixed precedence: needs-attention > kept-offline > none.
7. `Sharing` is an independent category, so an item may return one `Badge` identifier and the `shared`
   identifier simultaneously.
8. Needs-attention shall be returned only for durable, user-actionable failure **on that item**:
   `insufficientQuota` (Drive full) recorded against the item, local disk exhaustion (`ENOSPC`)
   recorded against the item, or an open conflict record whose **original** is that item (SCR-0017
   clause 15). **Three causes, not four** — revoked authorization is removed, because it is
   account-level, not item-level: every item in the domain would badge at once, which is noise rather
   than information, and the menu bar owns `signedOut` (SCR-0018). It shall **not** be returned for
   rate limiting, automatic eviction, or the host being offline, per `DESIGN.md`.

   **This is the Finder-badge set and nothing else.** It is not SCR-0018 clause 15's menu-bar set
   (`signedOut` + `driveFull`), and it is not SCR-0001 clause 12's fault / non-fault `class`.
   SCR-0018's sentence saying this spec "consumes clause 15's set" is false and is struck there. If
   SCR-0018's classifier cannot distinguish `ENOSPC` from eviction — it currently derives
   `localDiskPressure` from either — that is a defect in the classifier, not a reason to badge
   eviction here.
9. Needs-attention shall clear when the underlying condition clears (including via
   `signalErrorResolved(_:)` paths owned by SCR-0018), without user action on the badge itself.
10. Kept-offline shall be returned when, and only when, the item is in the durable pin set (SCR-0001) —
    either pinned directly or inheriting from a pinned ancestor, as resolved by the membership
    representation in SCR-0001 clause 10. It shall not be returned merely because an item happens to be
    materialized.
11. Removing a pin shall remove the kept-offline decoration from the item and from every descendant that
    was only inheriting it, and shall signal the working set so Finder re-reads them (clause 13).
12. The `shared` decoration shall be driven only from a Drive field obtainable by widening the `fields`
    selection of an enumeration/change request SCR-0005 already issues, at no additional Drive request
    per item. **SCR-0005 as written specifies pagination but no `fields` selection at all**, so this
    clause places an obligation on planning rather than consuming an existing asset: identify the field
    (Q1), and add it to SCR-0005's request shape. If no field qualifies, or if the no-extra-cost
    inference in Context proves wrong, the `shared` decoration is dropped from the release rather than
    paying `files.get` per item, and clause 2 ships two decorations.
13. A change in an item's decoration set is a metadata change. The extension shall return the new
    `decorations` array from enumeration and from `item(for:request:completionHandler:)`, and shall
    call `signalEnumerator(for:)` **once, with `NSFileProviderWorkingSetContainerItemIdentifier`,
    and with nothing else.**

    This clause has now been wrong in both directions and the header settles it: *"When using
    `NSFileProviderReplicatedExtension`, only call this method with
    `NSFileProviderWorkingSetContainerItemIdentifier`. Other container identifiers are ignored. The
    system will automatically propagate working set changes to the UI, without explicitly signaling
    the containers currently being viewed in the UI."* The original draft signalled only
    `.workingSet` and was right by accident; a correction on 2026-08-15 added per-parent-container
    signalling, citing SCR-0005 clause 19 — but clause 19 was itself wrong on the same point and has
    since been corrected. Per-container calls are discarded, so the item must be in the working set
    for its decoration change to reach the UI at all.

    It shall **not** change `itemVersion.contentVersion`: the header treats that as a content change
    and the system will re-download the file to redraw a badge. It also need **not** change
    `metadataVersion` — the header states metadata is applied even when that component is unchanged,
    and SCR-0005 clause 5 derives `metadataVersion` from Drive fields that a local pin or a local
    error does not move, so an earlier draft's requirement to bump it was both unnecessary and
    impossible without forking that derivation.

    Whether this signalling is *sufficient* for Finder to redraw is unmeasured (Q2); AC7 is the
    measurement. If it fails, add a local component to SCR-0005's `metadataVersion` derivation — a
    change to SCR-0005, not a silent fork here — and re-measure. No build ships that needs a Finder
    relaunch, remount or domain re-add for a badge to update.
14. Each decoration shall carry a `LocalizedTitle` that renders correctly on every item that can carry
    that decoration. A literal localized string satisfies this. `NSStringFormat` +
    `NSStringFormatValues` over `item.userInfo.*` keys may be used to make a title specific (for
    example naming the failing condition) **only** where every referenced key is populated on every item
    that can carry that decoration — which Q4 must settle first, because the corpus does not document
    what a missing key renders as. Where Q4 is unresolved at build time, the literal title ships.
15. All decoration strings visible to the user shall follow `DESIGN.md` writing rules — about the user's
    Drive and this Mac, never about the sync engine. Reviewed against `DESIGN.md` at the same gate as
    AC9; not machine-assertable.

## Acceptance criteria

Every AC below names the harness that runs it. AC1–AC6 are automated. AC7–AC9 cannot be automated in
this release — there is no scripted Finder-render harness — so each names its procedure and its pass
rule, and each is a gate a human runs and records, not a claim anyone may mark done by inspection.

- **AC1** — Given an item in the pin set with no error, the resolver returns exactly
  `[scrim.fledgeling.app.fileprovider.keptOffline]` in the `Badge` category. Unit-assertable on the pure resolver.
- **AC2** — Two assertions over the same cross-product, pinned × {no error, each of the **three**
  clause-8 error causes — quota, `ENOSPC`, open conflict on the original} × {shared, not shared}: (a) `count(Badge identifiers) == 1` in every cell; (b) the single
  identifier is `needsAttention` in every cell with an error cause and `keptOffline` in every cell
  without one. Splitting these matters — the single-count assertion alone passes a resolver that returns
  the wrong winner, and the original wording asserted `needsAttention` over rows where `keptOffline` is
  correct.
- **AC3** — Given an item whose only failure signal is rate limiting, eviction, or host-offline, the
  resolver returns no `needsAttention`. Table-driven test over those three causes.
- **AC4** — Given a shared, pinned item, the resolver returns two identifiers in two distinct categories
  (`Badge` + `Sharing`). Skipped, not failed, when clause 12's fallback has cut the Sharing decoration;
  the test reads the shipped declaration to decide which.
- **AC5** — A test over the **built File Provider extension target's** `Info.plist` asserts:
  `NSFileProviderDecorations` exists under `NSExtension`; there are exactly **three** entries with
  `Category` multiset `{Badge, Badge, Sharing}` (Q1 is decided); the two `Badge` entries carry
  `Identifier`, `BadgeImageType`, `Category` and `LocalizedTitle` with non-empty values; the `Sharing`
  entry carries `Identifier`, `Category`, `Label` and `LocalizedTitle` and **no** `BadgeImageType` —
  asserting a badge UTI on it would be asserting a requirement the header does not have; and every
  `BadgeImageType` UTI
  appears in that same extension target's `UTExportedTypeDeclarations` with
  `com.apple.icon-decoration.badge` in its `UTTypeConformsTo`. Asserting the extension target
  specifically is the point — a UTI declared only in the host app is R4's silent failure and would pass a
  bundle-agnostic check.
- **AC6** — Guards clause 5, restated as something a test can reach: for every combination of
  `isUploading` / `isUploaded` and of materialization state, with the item absent from the pin set and
  carrying no clause-8 error, the resolver returns an empty decoration array. (`isDownloaded` /
  `isDownloading` are deliberately not among the inputs — the system ignores them here, so varying
  them would prove nothing.) Plus a static assertion that the set of
  identifiers the resolver can emit is exactly the set clause 2 declares. (The previous wording asserted
  that no identifier "maps to" those states; no artifact carries such a mapping, so nothing could have
  been asserted.)
- **AC7** — Manual integration gate, on a live domain, recorded with screenshots in the plan's test log.
  Pin a folder; the kept-offline badge appears in Finder within 30 seconds with no Finder relaunch,
  remount or domain re-add. Inject a quota error on one child; that child's badge becomes needs-attention
  within 30 seconds while its siblings stay kept-offline. Clear the error; it reverts within 30 seconds.
  This gate is also the measurement that settles Q2 — a failure here is a finding about clause 13's
  mechanism, and must be resolved before this ships (R2), not filed.
- **AC8** — Manual integration gate, same session. Unpin the folder; the kept-offline badge disappears
  from the folder and from every descendant that had no independent pin, within 30 seconds, with no
  relaunch. Verified against a fixture tree with at least one independently-pinned descendant, which must
  keep its badge.
- **AC9** — Manual visual gate, recorded as a contact sheet in the plan's test log. Render every shipped
  **`Badge` decoration** — the two of them; `Sharing` renders as a string and has nothing to render
  here — over a representative file icon and a folder icon at 16, 32 and 512pt, in light and dark
  appearance, and once in greyscale. Pass rule, stated so a reviewer cannot pass it on impression:
  (a) at 16pt each badge is identifiable from silhouette alone in the greyscale sheet, which is what
  clause 4's shape requirement exists to make possible — note that
  `design/mocks/html/finder-item-states.html` currently draws Shared and Needs-attention as the same
  filled circle differing only by `--cool` / `--bad`, which **cannot pass this rule**; the mock needs
  correcting, and Shared is no longer a badge at all; (b) no badge is confusable with the system's
  cloud or pie glyph at any of the three sizes; (c) each badge meets the `DESIGN.md` contrast floor
  against both light and dark Finder backgrounds. Any cell that fails is a blocker, not a note.

## Out of scope

- The context-menu actions that set the pin (`SCR-0010`) and the pin engine itself (`SCR-0015`).
- The menu-bar error surface, error classification and `signalErrorResolved` orchestration (`SCR-0018`).
- Conflict-copy creation (`SCR-0017`) — this spec only badges an item that SCR-0017 has already marked.
- Thumbnails, QuickLook and Spotlight (`SCR-0012`, `SCR-0013`).
- `FolderBadge` (the embossed, folders-only category) — no state in this release needs a third slot.
- Any decoration for Google Workspace-native items as a class (`SCR-0011` owns their representation).

## Assumptions

- **A1** — A `Badge` decoration renders on directory icons, not only files, so the acceptance sketch's
  "pinned folder shows the kept-offline badge" is satisfiable without `FolderBadge`. If measurement (Q3)
  shows otherwise, directories fall back to an additional declaration in the `FolderBadge` category with
  the same artwork and the same resolver output; that is an additive change to clause 2 and moves the
  shipped count to 3 or 4.
- **A2** — `NSFileProviderItemDecorating` and the three categories are available at the project's macOS
  14.0 deployment target (`apps/macos/project.yml` sets `deploymentTarget.macOS: "14.0"` — verified). The
  research corpus does not state an availability floor for this protocol, so this is unattested rather
  than confirmed, and planning should read the SDK header directly (the method `SYNTHESIS.md` recommends
  for exactly this class of question, and which already beat the panel once). If the floor is above 14.0
  the fix is not purely additive: the protocol is a conformance on the item type, so it must be gated
  with `@available` on the conforming declaration or on a separate decorating item type, and the
  enumeration path must return the non-decorating type below the floor. Badges are then absent below the
  floor and nothing else changes, but the type structure is a planning decision, not a runtime branch.
- **A3** — "Shared with others" means an item the signed-in user owns that is shared outward, not an item
  shared *with* the user. Items inside a shared drive do not all badge as shared. **This diverges from the
  corpus and the divergence is deliberate:** `claude-local.md` §3.2 names "shared-by-others" among the
  states worth spending a badge on, and `openai-gpt56.md` §1.9's table reads "Shared item → Shared with
  others" without saying which direction it means. The corpus is therefore ambiguous-to-contrary on this
  point, and A3 is a product choice, not a sourced fact: badging shared-*with*-me would light up most of
  a typical corporate Drive and carry no action, whereas shared-by-me is the state a user is accountable
  for. Q1 must confirm a field exists that distinguishes the two; if the only cheap field conflates them,
  clause 12's fallback applies rather than shipping the wrong semantic.
- **A4** — Badge artwork is authored as vector/PDF or a multi-resolution asset in the extension bundle's
  asset catalog; `packages/design-tokens` supplies the colour values, not literal hex in the asset.
- **A5** — Durable per-item error state and the pin set are readable synchronously from the shared store
  (SCR-0001) while building an item, so decoration resolution adds no network call to enumeration.

## Decisions (formerly open questions)

All five were settled on 2026-08-15 by out-of-family review (`docs/reviews/review-SCR-0009.md`),
each against the shipping SDK headers or Google's own discovery document rather than the corpus.

- **Q1 — the "shared with others" field. Decided: `shared` + `ownedByMe`, and the Sharing decoration
  ships.** Add both to the `fields` mask of every `files.list` / `changes.list` SCR-0005 already
  issues — widening `fields` does not change the method's quota cost, so this is free. Return the
  Sharing identifier iff `shared == true` **and** `ownedByMe == true`. Shared-drive items leave both
  unpopulated ("Not populated for items in shared drives", Google's File schema, read 2026-08-15) and
  therefore do not badge, which is what A3 already assumed.
- **Q2 — does Finder redraw on a decoration change? Decided: signal, do not version-bump.**
  `contentVersion` must not move — the system would re-download the file to redraw a badge.
  `metadataVersion` is not required by the header. Signalling is parent container(s) + `.workingSet`
  (clause 13). AC7 remains the ship gate; if it fails, extend SCR-0005's `metadataVersion` derivation
  with a local decoration component and re-measure. Never remount or relaunch.
- **Q3 — is `Badge` drawn on folders? Decided: yes, and `FolderBadge` is not declared this release.**
  The header's category table restricts `FolderBadge` ("Only valid for folders") and does not
  restrict `Badge`. A1's fallback fires only if AC7's pinned-folder check fails on a live domain.
- **Q4 — a missing `userInfo` key in a `LocalizedTitle` format. Decided: ship literal titles.** No
  `NSStringFormat` / `item.userInfo.*` substitution this release. The header shows the substitution
  form but does not document what a missing key produces, and the two failure modes are both
  unacceptable — an empty title is a failed VoiceOver label, and dropping the decoration drops the
  badge. Clause 14's existing fallback is the shipped behaviour.
- **Q5 — the availability floor of `NSFileProviderItemDecorating`. Decided: macOS 11.0**, which sits
  below this repo's 14.0 deployment target. `NSFileProviderItemDecoration.h` marks both the
  identifier typedef and the protocol `FILEPROVIDER_API_AVAILABILITY_V3_IOS`. No `@available` gate,
  no second item type, and no non-decorating enumeration path.

## Risks

- **R1** — The single-`Badge`-slot limit is a hard framework constraint, not a preference. Any later state
  that wants a badge (syncing, conflicted, read-only) must displace kept-offline or needs-attention rather
  than joining them. Clause 6's precedence function is the single place that decision gets made.
- **R2** — Badge refresh latency is not under our control. If Finder caches decorations more aggressively
  than clause 13 assumes, users see stale badges, which reads as "the pin did not work" and directly
  generates the support load `DESIGN.md` warns about. Q2 must be settled before this ships, not after.
- **R3** — Over-badging errors. Rate limiting during a large first sync touches many items at once; if the
  classification in SCR-0018 leaks a transient cause into clause 8's set, a first sync paints the whole
  Drive red. **AC3 does not guard this.** AC3 feeds the resolver a cause labelled "rate limiting" and
  checks it is declined; a classifier that has already mislabelled a 403 as `insufficientQuota` hands the
  resolver a cause the resolver is *correct* to badge, and AC3 passes while the Drive turns red. The guard
  has to live at the classifier boundary: clause 8 states the four-class contract, and SCR-0018 owes a
  test that its own output never maps a 403/429 or an eviction into those four. This spec's own guard is
  narrower and should be described as such — AC3 only proves the resolver does not invent an error from a
  transient signal it can see.
- **R4** — Custom UTI declaration is easy to get silently wrong: a UTI that does not actually conform to
  `com.apple.icon-decoration.badge`, or is declared in the host app rather than the extension bundle,
  produces no badge and no error. AC5 exists specifically to catch this at build time, which is why it
  asserts against the extension target's own `UTExportedTypeDeclarations` rather than "the bundle".
- **R5** — The `shared` decoration is the only one with an unresolved data source (Q1). Planning should
  sequence it last so the two decorations with settled sources are not blocked behind it.
- **R6** — Single-source risk on the whole mechanism. Every load-bearing fact here — the two-halves
  structure, the four plist keys, the three categories, the first-only rule, the UTI artwork route —
  traces to one Apple documentation page, read by two research backends and restated by a third
  document. There is no second witness in the corpus and no shipped-code exemplar was located. If that
  page is stale or incomplete on any point, nothing in this spec would have caught it. Q2, Q3 and Q5 are
  all really the same mitigation: measure on the machine before trusting the page.

## Review provenance

Adversarially reviewed 2026-08-15 against the brief and `docs/deep-research/SYNTHESIS.md`.

**Lane: in-family — logged downgrade.** This review would normally run out-of-family on
`codex gpt-5.6-sol`; that lane is rate-limited until 2026-08-20, so the same model family that wrote
the spec checked it. Shared-blind-spot risk is unmitigated on this pass. The findings above that turn
on *reading the corpus against the spec* (the false-independence claim, the `fields`-mask that SCR-0005
does not define, the `INSUFFICIENT_EVIDENCE` caveat, the A3 divergence, the R3 guard that does not
guard) are mechanical and would survive any reviewer. The findings that turn on *framework judgement*
— chiefly that the conformance belongs on the item rather than the extension, and the availability
floor in A2/Q5 — are the ones an out-of-family reviewer would most likely have caught differently or
additionally. Re-run this section against gpt-5.6-sol after 2026-08-20 if the plan has not already
settled Q2/Q3/Q5 by measurement, since measurement supersedes review on all three.

## Progress — built 2026-08-15

**Status:** In Review · branch `scr-0009-decorations` · gate green
(`pnpm install --frozen-lockfile` + `turbo run typecheck build --force`, 5/5 tasks, 0 cached;
`swift build` + `swift test` → **Executed 427 tests, with 19 tests skipped and 0 failures**,
against a `main` baseline of 375 / 16 / 0. No existing test was removed or weakened; the three
extra skips are this spec's own device lane, added rather than inherited.)

### Where it lives

| Layer | Files |
| --- | --- |
| Declaration | `apps/macos/Sources/AppCore/Decorations/DecorationDeclaration.swift` — the single Swift-side statement of what ships |
| Resolution | `.../Decorations/AttentionCause.swift`, `DecorationInput.swift`, `DecorationResolver.swift` — pure, no FileProvider import |
| Delivery | `.../Decorations/DecorationSource.swift`, `AttentionWorkingSet.swift` |
| Conformance | `.../Decorations/ItemDecorations.swift` — `EnumeratedItem: NSFileProviderItemDecorating`, the one file here that imports FileProvider |
| Emission | `.../Enumeration/Enumerators/DriveEnumerator.swift` — `decorated(_:)`, which every emit path goes through |
| Periodic caller | `.../Enumeration/DeltaLoop.swift` — one `AttentionWorkingSet.reconcile()` per tick, folded into clause 19's single signal |
| Bundle | `apps/macos/Signing/Info-Extension.plist`, `apps/macos/Resources/FileProviderDecorations.xcassets`, `apps/macos/project.yml` |
| Schema | `apps/macos/Sources/SyncStore/EnumerationModels.swift` (`WorkingSetReason.attention`), `Migrations.swift` (v2), `StoreReading.swift` (`pinMembers`, `errorClasses`) |

Two divergences from `docs/plans/plan-SCR-0009.md`, both deliberate:

- **The conformance lives in `AppCore/Decorations/`, not `Sources/FileProviderExtension/.`**
  `EnumeratedItem` is an AppCore type, so a conformance declared in the extension target would be
  retroactive, warned about under Swift 6, and invisible to the enumerators in AppCore that emit
  the item. The plan's intent — keep FileProvider out of the resolver — is met: that one file is
  the only thing in `Decorations/` that imports it.
- **The store reads are batch, not per item.** Resolving a 1,000-row enumeration page one item at a
  time would issue 2,000 statements where two will do, against SCR-0005 AC8's page budget.

### Acceptance criteria

| AC | State | Where |
| --- | --- | --- |
| AC1 pinned ⇒ kept-offline | met | `DecorationResolverTests.testAPinnedItemWithNoErrorIsExactlyKeptOffline` |
| AC2 one badge, right badge | met | `DecorationResolverTests` — two assertions over the same 48-cell cross-product, including the unpinned × cause rows the review found uncovered. Inverting the precedence fails two tests (checked by mutation) |
| AC3 transient causes decline | met, **and narrower than it reads** | `DecorationResolverTests.testTransientAndNormalOperationProduceNoBadge` proves the resolver invents nothing from a cause it can see. It does not guard R3: a classifier that has already mislabelled a 403 as Drive-quota hands the resolver a cause it is correct to badge. That guard is SCR-0018's |
| AC4 two categories at once | met | `DecorationResolverTests.testASharedPinnedItemCarriesOneBadgeAndTheSharingIdentifier`, skipped rather than failed if clause 12's fallback ever cuts the Sharing entry — the test reads the declaration to decide |
| AC5 the plist | met | `DecorationDeclarationTests` (7 tests), including the two a bundle-agnostic parse misses: `project.yml` binds that file as `ScrimFileProvider`'s `INFOPLIST_FILE`, and the host app declares neither UTI |
| AC6 empty case + alphabet | met | `DecorationResolverTests` — the empty case over all 8 upload/materialization combinations, the emittable set read from the shipped plist, and a reachability check so a constant listing unreachable identifiers cannot pass |
| AC7 badge appears in Finder | **partial — device-gated, unrun** | `DecorationDeviceLaneTests.testAC7…`. The mechanism it measures is under gate: `DecorationDeliveryTests` asserts the `attention` membership row appears and clears, and that exactly one working-set signal is sent per changed batch |
| AC8 unpin clears descendants | **partial — device-gated, unrun** | `DecorationDeviceLaneTests.testAC8…`. The store half gates: `DecorationDeliveryTests.testKeptOfflineFollowsPinMembershipAndNotTheLocalCache` |
| AC9 greyscale contact sheet | **partial — human visual gate, unrun** | `DecorationDeviceLaneTests.testAC9…`. `DecorationArtworkTests` holds the machine-checkable half: token fills in both appearances, and two different primitives rather than one primitive in two colours |

### Decisions taken during the build

- **`Label` ships on all three entries, alongside `LocalizedTitle`.** The header's key table names
  `Label` and states it is what mouse-over and VoiceOver read *regardless of which key draws the
  decoration*; the header's own XML example uses `LocalizedTitle`. Clause 2 already carried both on
  the `Sharing` entry for that reason; the same reasoning applies to the `Badge` entries, and there
  it is load-bearing rather than defensive — a `Badge` with only `LocalizedTitle` draws its picture
  and has no accessible name. Clause 2's "all four documented keys" is a corpus reading and is
  wrong on one of four.
- **`WorkingSetReason.attention`, and a v2 migration.** Every input to a decoration is local, and
  the only channel out is not. An item badged needs-attention while neither pinned, uploading nor
  conflicted had no membership reason at all, so a correct resolver produced a badge nobody could
  see. Registered in spec-SCR-0001's consolidated table. The v1 CHECK constraint was derived from
  `WorkingSetReason.allCases` at migration time, which made the schema named `v1` a function of the
  current source; v1's list is now a frozen snapshot and v2 rebuilds the table, recreating the index
  and the two tombstone triggers that go with the dropped one.
- **`AttentionCause` maps from `ErrorClass`, not from SCR-0018's `Cause`,** which does not exist in
  the tree yet. The mapping is an exhaustive switch, so a case added to `ErrorClass` fails to
  compile rather than falling silently into "no badge". Exactly two classes badge: `quotaPaused`
  (Drive's quota) and `diskFull` (this Mac's). Neither word is documented anywhere in the repo, so
  a test pins the reading. **It is not the fault set**: `quotaPaused` is recorded as a non-fault and
  badges anyway, while `transferFailed` is a fault and does not.
- **The conflict leg is a seam because a column is missing, not because a feature is.** `conflicts`
  carries `local_file_id` and `remote_file_id` and nothing saying which side is the original, so
  answering clause 8's third cause today would badge the conflict copy half the time — worse than
  not badging, since it sends the user to the file they did not create. `ConflictAttentionReading`
  is wired and proven against a double; `ConflictAttentionUnavailable` is the shipped answer. The
  column is registered in spec-SCR-0001's consolidated table for SCR-0017.
- **Clause 12 needed no work.** SCR-0005's field mask already requests `shared` and `ownedByMe` and
  SCR-0001's `items` already stores them, so the Sharing decoration is computed from rows that were
  already being written. Q5 re-confirmed against the shipping SDK:
  `FILEPROVIDER_API_AVAILABILITY_V3_IOS` expands to `API_AVAILABLE(macos(11.0), ios(16.0))`.
- **The delta loop reconciles membership once per tick, and it cannot be driven off the change
  journal.** A local `ENOSPC` or a Drive-quota rejection moves no Drive field, so the tick's
  changed-item list never contains the item that just failed. The candidate set is instead the
  union of "items carrying an error row" and "items already holding the `attention` reason" — the
  second half is the only thing that ever clears a badge. The reconciliation is handed a suppressed
  signaller so clause 19's "at most one signal per tick" decision stays in the loop, which is where
  AC7 asserts it. Without a caller the resolver would be correct, the plist correct, the item
  conforming, and no badge would ever appear on an item that was not already a working-set member
  for some other feature's reason.
- **Clause 1's `item(for:request:completionHandler:)` half is parked, not met.** That method still
  returns `NSFeatureUnsupportedError` — SCR-0005 left it stubbed and **no spec owns implementing
  it**; SCR-0013 clause 16 assumes it exists. The clause is satisfied in the only way available
  here: the item *type* conforms, so whichever feature implements the method returns a decorated
  item without touching this code. Implementing it on a guess would be deciding, on another
  feature's behalf, what a root/trash identifier resolves to and whether a store miss reaches
  Drive — and `ItemDecorationsTests.testTheItemTypeIsWhatConformsToTheDecoratingProtocol` is what
  keeps the conformance true when it lands.
- **`isUploading` / `isUploaded` are resolver inputs and not item properties.** AC6 varies them and
  requires an empty array, which is what clause 5 asks for. Returning them *on the item* needs
  upload state that does not exist yet — SCR-0007 owns it — and a property hardcoded to `false`
  would be a claim about the user's data rather than a feature.
