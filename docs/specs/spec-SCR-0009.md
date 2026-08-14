# spec-SCR-0009 — The states macOS does not draw

- **Status:** Triaged — ready to plan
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
clause 12) **shared**. Cloud-only, downloading and on-this-Mac get no custom badge; they are conveyed
by returning correct `isDownloaded` / `isDownloading` / `isUploading` and letting Finder draw what it
elects to draw.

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
  Same section again recommends reserving the custom budget for states the system does not model, since
  cloud-only and downloading come free from `isDownloaded`/`isDownloading`.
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

1. The extension shall conform to `NSFileProviderItemDecorating`, and each item returned by enumeration
   shall expose a `decorations` array of `NSFileProviderItemDecorationIdentifier` values.
2. Exactly three decorations shall be declared, under `NSExtension` → `NSFileProviderDecorations` in the
   File Provider extension's `Info.plist`, each with all four documented keys (`Identifier`,
   `BadgeImageType`, `Category`, `LocalizedTitle`):
   - `app.scrim.mac.fileprovider.keptOffline` — Category `Badge` — "Kept offline"
   - `app.scrim.mac.fileprovider.needsAttention` — Category `Badge` — "Needs attention"
   - `app.scrim.mac.fileprovider.shared` — Category `Sharing` — "Shared with others"
3. Three UTIs shall be declared as exported types conforming to `com.apple.icon-decoration.badge`, one per
   decoration, each carrying its icon. No decoration shall reference an image file path.
4. Badge artwork shall follow `DESIGN.md`: kept-offline uses `--lamp` (the accent is reserved for
   materialization and pinned state), needs-attention uses `--bad`, shared uses `--cool` (informational,
   never success). Each badge shall be legible at Finder's 16pt icon size and at 512pt.
5. No custom decoration shall be declared or returned for cloud-only, downloading, uploading or
   on-this-Mac. Those states are conveyed by returning correct `isDownloaded` / `isDownloading` /
   `isUploading` on the item, which the system draws itself.
6. Badge resolution shall be a pure function of durable item state, returning **at most one** `Badge`
   identifier per item, with fixed precedence: needs-attention > kept-offline > none.
7. `Sharing` is an independent category, so an item may return one `Badge` identifier and the `shared`
   identifier simultaneously.
8. Needs-attention shall be returned only for durable, user-actionable failure on that item: revoked
   authorization for the item's domain, `insufficientQuota` (Drive full), local disk exhaustion, or an
   unresolved conflict copy. It shall **not** be returned for rate limiting, automatic eviction, or the
   host being offline, per `DESIGN.md`.
9. Needs-attention shall clear when the underlying condition clears (including via
   `signalErrorResolved(_:)` paths owned by SCR-0018), without user action on the badge itself.
10. Kept-offline shall be returned when, and only when, the item is in the durable pin set (SCR-0001) —
    either pinned directly or inheriting from a pinned ancestor. It shall not be returned merely because
    an item happens to be materialized.
11. Removing a pin shall remove the kept-offline decoration from the item and from every descendant that
    was only inheriting it.
12. The `shared` decoration shall be driven only from a field already obtainable in the existing
    enumeration/change `fields` mask (SCR-0005), at no additional Drive request per item. If no such field
    exists, the `shared` decoration is dropped from the release rather than paying `files.get` per item.
13. A change in an item's decoration set shall be published as a metadata change: the item's
    `metadataVersion` shall differ from the previously reported value, and the extension shall call
    `signalEnumerator(for: .workingSet)` so Finder re-reads the item. No Finder relaunch, remount or
    domain re-add may be required for a badge to update.
14. `LocalizedTitle` for each decoration shall use `NSStringFormat` with `NSStringFormatValues`
    referencing `item.userInfo.*` keys, and every referenced key shall be populated by the extension for
    every item that can carry that decoration.
15. All decoration strings visible to the user shall follow `DESIGN.md` writing rules — about the user's
    Drive and this Mac, never about the sync engine.

## Acceptance criteria

- **AC1** — Given an item in the pin set with no error, the resolver returns exactly
  `[app.scrim.mac.fileprovider.keptOffline]` in the `Badge` category. Unit-assertable on the pure resolver.
- **AC2** — Given an item that is both pinned and in a durable error state, the resolver returns exactly
  one `Badge` identifier and it is `needsAttention`. Assert `count(Badge identifiers) == 1` for the whole
  state cross-product (pinned × {no error, each of the four error causes} × {shared, not shared}).
- **AC3** — Given an item whose only failure signal is rate limiting, eviction, or host-offline, the
  resolver returns no `needsAttention`. Table-driven test over those three causes.
- **AC4** — Given a shared, pinned item, the resolver returns two identifiers in two distinct categories
  (`Badge` + `Sharing`).
- **AC5** — A test over the built extension's `Info.plist` asserts: `NSFileProviderDecorations` exists
  under `NSExtension`, has exactly three entries, each entry has all four keys, the `Category` values are
  `Badge`, `Badge`, `Sharing`, and every `BadgeImageType` UTI is declared in the bundle as conforming to
  `com.apple.icon-decoration.badge`.
- **AC6** — A test asserts no declared decoration identifier maps to cloud-only, downloading, uploading or
  on-this-Mac (guards clause 5 against regression).
- **AC7** — Integration: pin a folder in a live domain, confirm the kept-offline badge appears in Finder
  without relaunching Finder; inject a quota error on one child, confirm that child's badge becomes
  needs-attention while its siblings stay kept-offline; clear the error, confirm it reverts.
- **AC8** — Integration: unpin the folder; the kept-offline badge disappears from the folder and every
  descendant that had no independent pin.
- **AC9** — Visual: each badge is distinguishable from the others and from the system's cloud/pie glyphs
  at 16pt, 32pt and 512pt Finder icon sizes, in both light and dark appearance.

## Out of scope

- The context-menu actions that set the pin (`SCR-0010`) and the pin engine itself (`SCR-0015`).
- The menu-bar error surface, error classification and `signalErrorResolved` orchestration (`SCR-0018`).
- Conflict-copy creation (`SCR-0017`) — this spec only badges an item that SCR-0017 has already marked.
- Thumbnails, QuickLook and Spotlight (`SCR-0012`, `SCR-0013`).
- `FolderBadge` (the embossed, folders-only category) — no state in this release needs a third slot.
- Any decoration for Google Workspace-native items as a class (`SCR-0011` owns their representation).

## Assumptions

- **A1** — A `Badge` decoration renders on directory icons, not only files, so the acceptance sketch's
  "pinned folder shows the kept-offline badge" is satisfiable without `FolderBadge`. If measurement shows
  otherwise, directories fall back to a fourth declaration in the `FolderBadge` category with the same
  artwork and the same resolver output; that is an additive change to clause 2.
- **A2** — `NSFileProviderItemDecorating` and the three categories are available at the project's macOS
  14.0 deployment target (`apps/macos/project.yml`). The research corpus does not state an availability
  floor; if it is above 14.0, the conformance is gated with `@available` and the badges are simply absent
  below it — no other behaviour changes.
- **A3** — "Shared with others" means an item the signed-in user owns that is shared outward, not an item
  shared *with* the user. Items inside a shared drive do not all badge as shared.
- **A4** — Badge artwork is authored as vector/PDF or a multi-resolution asset in the extension bundle's
  asset catalog; `packages/design-tokens` supplies the colour values, not literal hex in the asset.
- **A5** — Durable per-item error state and the pin set are readable synchronously from the shared store
  (SCR-0001) while building an item, so decoration resolution adds no network call to enumeration.

## Open questions

- **Q1** — Which Drive field carries "shared with others" cheaply enough to satisfy clause 12, and does it
  distinguish shared-by-me from shared-with-me (A3)? Resolve against the Drive v3 files-resource reference
  during planning; if nothing qualifies, clause 12's fallback applies and the Sharing decoration is cut.
- **Q2** — Does a decoration change alone reliably cause Finder to redraw, or does the item's content
  version also have to move? Clause 13 assumes `metadataVersion` + `signalEnumerator` is sufficient; the
  corpus does not document decoration refresh semantics. Measure on a live domain.
- **Q3** — Is `Badge` drawn on folders (A1)? Same measurement session as Q2.
- **Q4** — Does a `LocalizedTitle` referencing a `userInfo` key that is absent on some items render an
  empty string, fall back, or drop the decoration entirely? Determines whether clause 14 needs a default.

## Risks

- **R1** — The single-`Badge`-slot limit is a hard framework constraint, not a preference. Any later state
  that wants a badge (syncing, conflicted, read-only) must displace kept-offline or needs-attention rather
  than joining them. Clause 6's precedence function is the single place that decision gets made.
- **R2** — Badge refresh latency is not under our control. If Finder caches decorations more aggressively
  than clause 13 assumes, users see stale badges, which reads as "the pin did not work" and directly
  generates the support load `DESIGN.md` warns about. Q2 must be settled before this ships, not after.
- **R3** — Over-badging errors. Rate limiting during a large first sync touches many items at once; if the
  classification in SCR-0018 leaks a transient cause into clause 8's set, a first sync paints the whole
  Drive red. The table-driven AC3 is the guard.
- **R4** — Custom UTI declaration is easy to get silently wrong: a UTI that does not actually conform to
  `com.apple.icon-decoration.badge`, or is declared in the host app rather than the extension bundle,
  produces no badge and no error. AC5 exists specifically to catch this at build time.
- **R5** — The `shared` decoration is the only one with an unresolved data source (Q1). Planning should
  sequence it last so the two decorations with settled sources are not blocked behind it.
