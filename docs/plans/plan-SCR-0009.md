# plan-SCR-0009 — The states macOS does not draw

**Spec:** `docs/specs/spec-SCR-0009.md` (all five questions decided 2026-08-15 by
`docs/reviews/review-SCR-0009.md`) · **Surface:** macos ·
**Mock:** `design/mocks/html/finder-item-states.html` (needs the two corrections below)
**Depends on:** SCR-0004 (the extension target and its `Info.plist`), SCR-0001 (pin membership, error
rows), SCR-0005 (the item type, the field mask, `SyncSignalling`, the working set), SCR-0018 (`Cause`)

## Shape

The resolver is the easy half. Three inputs, one precedence rule, a pure function — a morning's work
and a table test. **The design tension is that every input to it is local and the only channel out of
it is not.**

A pin, an `ENOSPC` and a quota failure move no Drive field. Nothing in `changes.list` fires, no
`metadataVersion` moves (SCR-0005 clause 5 derives it from `version + name + parents + trashed`), and
`contentVersion` must not move — the header is explicit that a `contentVersion` change makes the
system "assume that the contents have changed and will trigger a redownload if necessary", so using it
to redraw a badge would refetch every pinned file on unpin. That leaves one delivery path:

> "When using `NSFileProviderReplicatedExtension`, only call this method with
> `NSFileProviderWorkingSetContainerItemIdentifier`. Other container identifiers are ignored. The
> system will automatically propagate working set changes to the UI."
> — `NSFileProviderManager.h`, verified in `MacOSX.sdk` on 2026-08-15

So a decoration change reaches Finder **only if the item is in the working set**, and the signal is a
single working-set call. Per-container signalling is discarded by the system; the review that
recommended it was wrong and clause 13 already carries the correction.

**That is what this plan is mostly about, and it is not resolver work.** SCR-0005 clause 20 writes one
membership reason, `materialized`, and reserves a vocabulary (`pinned`, `favorite`, `recent`,
`pending_upload`, `conflict`) for the features that own the others. Walk our three badge states through
it:

| Badge state | In the working set? |
|---|---|
| kept-offline on a cloud-only folder | only once SCR-0015 writes `pinned` — **not this feature's write, and not optional** |
| needs-attention from an open conflict | yes, SCR-0017 writes `conflict` |
| needs-attention from quota on an upload | yes, SCR-0007 writes `pending_upload` |
| needs-attention from `ENOSPC` or quota on an item that is neither pinned, uploading nor conflicted | **no reason in the vocabulary exists** |

The last row is a real hole, not a hypothetical: a correct resolver produces a badge nobody can see,
and AC7 fails with every unit test green. This feature therefore writes one membership reason of its
own — `attention` — added to the reason column's accepted vocabulary. That is an additive change to a
column SCR-0001 and SCR-0005 already own (clause 20 designed the vocabulary to be extended exactly this
way, and made the removal rule "remove when no reason remains" so a second writer is safe); it is not a
schema fork here.

The second, smaller tension is that the three decorations share one plist array and share nothing else:
`Badge` is an image looked up from a UTI, `Sharing` is a string taken from `Label`, and treating them
uniformly is precisely the error the review caught. The declaration table is built as three
heterogeneous entries from the start rather than one shape with a category field.

## Header findings the spec does not carry

Read from `$(xcrun --show-sdk-path)/System/Library/Frameworks/FileProvider.framework/Headers/`.

1. **`Label`, not `LocalizedTitle`, is the documented key — for `Badge` too.**
   `NSFileProviderItemDecoration.h`'s key table lists `Identifier`, `BadgeImageType`, `Label`,
   `Category`. `LocalizedTitle` appears only in the XML example. The header then says: *"Note that
   regardless of the dictionary key used for the visual decoration, the Label key will be used for
   mouse over / voice over."* The spec's Context calls `Identifier / BadgeImageType / Category /
   LocalizedTitle` the four keys "verbatim" — that is the corpus, and the header disagrees on one of
   the four. Clause 2's own reasoning for the `Sharing` entry (two first-party sources disagree, so
   carry both keys) applies identically to the `Badge` entries, and there it is load-bearing rather
   than defensive: `Label` is the VoiceOver string. **All three entries carry `Label` and
   `LocalizedTitle` set to the same literal.** This satisfies AC5 as written and closes an
   accessibility hole AC5 would not have caught.
2. **How a UTI gets its icon is unattested anywhere.** The header says only that the icon "will be
   looked up" and that the UTI must conform to `com.apple.icon-decoration.badge`; the corpus says "set
   its icon". Neither names the key. We ship `UTTypeIconFile` in the exported declaration pointing at
   the asset name. It is the conventional key and it is unverified until AC7 puts a badge on screen —
   R4's failure mode (no badge, no error) covers a wrong icon key exactly as it covers a wrong UTI.
3. **`isShared` / `isSharedByCurrentUser` are live on this item type.** `NSFileProviderItem.h` 539–540
   carry no replicated-extension exclusion, unlike `isDownloaded` / `isDownloading` at 523–531. They
   are populated from the same two Drive fields at zero cost and are set. They are not a substitute for
   the Sharing decoration and no criterion is moved onto them.
4. Everything else the spec rests on is confirmed: the protocol refines `NSFileProviderItem` and the
   `decorations` property is on the item; `FILEPROVIDER_API_AVAILABILITY_V3_IOS` is
   `API_AVAILABLE(macos(11.0), ios(16.0))`, below the 14.0 target, so Q5 needs no `@available` gate;
   the category table's first-only rule and the `Sharing`-is-a-string row are verbatim as the spec
   quotes them.

## Files

**Add — `apps/macos/Sources/AppCore/Decorations/`** (pure Swift, no FileProvider import, so it all runs
under `swift test`)

| File | Holds |
|---|---|
| `DecorationDeclaration.swift` | the three entries as data — identifier, category, label, and the badge UTI where the category has one. The **single** Swift-side statement of what clause 2 declares; AC5 and AC6 both read it against the shipped plist rather than against each other |
| `AttentionCause.swift` | the Finder-badge set and nothing else: `driveFull`, `diskExhausted`, `openConflictOnOriginal`. The mapping from SCR-0018's `Cause` lives here and is deliberately lossy — `rateLimited`, `offline` and eviction map to nothing. Keeping this a separate closed type is what stops SCR-0018's five-case enum widening the badge set by accident |
| `DecorationInput.swift` | the pure input: pin membership, `AttentionCause?`, `isSharedByMe`, plus `isUploading` / `isUploaded` / `isMaterialized` which are present **only** so AC6 can vary them and prove they change nothing |
| `DecorationResolver.swift` | clause 6's precedence, `needsAttention > keptOffline > none`, returning at most one `Badge` identifier, plus the independent `Sharing` identifier |
| `DecorationSource.swift` | builds a `DecorationInput` from SCR-0001 rows — `pin_membership`, `errors` keyed `(domain_id, file_id, class)`, and the item's `shared` / `ownedByMe` columns. Protocol + fixture double; the conflict leg is a seam because SCR-0017 is unplanned |
| `AttentionWorkingSet.swift` | writes and clears this feature's `attention` membership reason. One place, so the "remove when no reason remains" rule is honoured rather than reimplemented |

**Add — `apps/macos/Sources/FileProviderExtension/ItemDecorations.swift`** — the
`NSFileProviderItemDecorating` conformance and the bridge from our identifier strings to
`NSFileProviderItemDecorationIdentifier`. Nothing else in this file.

**Add — `apps/macos/Resources/FileProviderDecorations.xcassets`** — the two `Badge` artworks. Placed
outside `Sources/FileProviderExtension/` on purpose: that directory is an SPM target with no
`resources:` declaration, and an unhandled catalog inside it breaks `swift build`. Added to the
`ScrimFileProvider` Xcode target only.

**Extends (owned elsewhere — do not redeclare):**

- The concrete `NSFileProviderItem` type, owned by SCR-0005 (`ItemMapping.swift` and the four
  enumerators). It gains one stored field carrying the resolved decoration array; the conformance
  itself is an extension in our own file. **No plan has named this type yet** — take SCR-0005's name,
  do not mint one.
- `Signing/Info-Extension.plist` (SCR-0004) — `NSFileProviderDecorations` under `NSExtension`, and two
  `UTExportedTypeDeclarations`. Both go in the **extension** plist; a UTI in `Signing/Info-App.plist`
  is R4's silent failure.
- `apps/macos/project.yml` (SCR-0004) — the asset catalog joins `ScrimFileProvider`'s sources.
- SCR-0005's field mask already lists `shared` and `ownedByMe` "for SCR-0009", and SCR-0001's
  consolidated table already carries the columns. Clause 12 is satisfied by consuming them. **If either
  is absent when this starts, add it there** — a local re-request would be the per-item `files.get`
  clause 12 exists to refuse.
- SCR-0001 / SCR-0005's working-set reason vocabulary gains `attention` (see Shape).
- `design/mocks/html/finder-item-states.html` — row 1's "macOS, from `isDownloaded`" is wrong for a
  replicated extension (clause 5), and Shared and Needs-attention are the same filled circle, which
  AC9(a) cannot pass. Shared is no longer a badge at all.

## Order

1. **`DecorationDeclaration` and the plist entries together, with AC5's parse test.** First because the
   declaration is the resolver's alphabet: build the resolver first and it defines its own set, after
   which AC6's static assertion compares two things written to match instead of checking either against
   what ships. It is also the only part whose failure mode is silent — a malformed UTI produces no
   badge and no error, at runtime, on a device, months later.
2. `AttentionCause` and its mapping from `Cause` — before anything can feed the resolver a cause.
3. `DecorationResolver` + AC1/AC2/AC3/AC6.
4. `DecorationSource` against fixture rows.
5. `AttentionWorkingSet` and the signalling call.
6. The item conformance and the extension bridge.
7. Artwork, then AC9's contact sheet. Last of the buildable work: it is the only part a failed AC9
   re-does, and it is the part that cannot be corrected by reasoning.
8. `Sharing` last (R5) — the two decorations with settled sources must not queue behind it.

## Tests (`Tests/AppCoreTests/Decorations/`)

- **AC5 — the declaration.** Parse the committed `Signing/Info-Extension.plist`: three entries,
  `Category` multiset `{Badge, Badge, Sharing}`; both `Badge` entries carry non-empty `Identifier`,
  `BadgeImageType`, `Category`, `LocalizedTitle` and `Label`; the `Sharing` entry carries `Identifier`,
  `Category`, `Label`, `LocalizedTitle` and **no** `BadgeImageType`; each `BadgeImageType` appears in
  the same file's `UTExportedTypeDeclarations` with `com.apple.icon-decoration.badge` in its
  `UTTypeConformsTo`. Two additions that make it mean what AC5 says: assert `project.yml` binds that
  path as `ScrimFileProvider`'s `INFOPLIST_FILE`, and assert `Signing/Info-App.plist` declares neither
  UTI. *Passes while broken without them:* a bundle-agnostic parse is green with both UTIs in the host
  app, which is R4 exactly.
- **AC1 / AC2 — precedence.** Two assertions over pinned × {no cause, each of the three causes} ×
  {shared, not shared}: exactly one `Badge` identifier per cell, and the right one per cell. Plus the
  rows the review found uncovered — **unpinned × each cause** must still return `needsAttention`.
  *Passes while broken:* the count assertion alone is green on a resolver that always returns
  `keptOffline`; the winner assertion alone is green on one that returns both identifiers.
- **AC3 — declines.** `rateLimited`, eviction and offline each produce no `needsAttention`. Scoped
  honestly per R3: this proves the resolver invents nothing from a cause it can see. A 403 already
  mislabelled `driveFull` upstream is a `FailureClassifier` defect and SCR-0018 owes that test.
- **AC6 — the empty case.** `isUploading` × `isUploaded` × `isMaterialized`, unpinned, no cause, not
  shared ⇒ empty array. Plus: the set of identifiers the resolver can emit equals the `Identifier` set
  read from the shipped plist. *Passes while broken:* a resolver returning `[]` unconditionally passes
  AC6 outright — AC1/AC2 are its positive control and must be written before it, which is why the order
  above puts them in the same step.
- **AC4 — two categories.** Shared and pinned ⇒ one `Badge` plus the `Sharing` identifier. Skipped, not
  failed, when the plist ships two entries; the test reads the plist to decide, so a silently dropped
  Sharing entry turns a pass into a skip rather than into a green.
- **Delivery, which is the criterion AC7 actually measures.** With a fixture item that is cloud-only,
  unmaterialized and carries an `ENOSPC` row: an `attention` working-set membership reason exists after
  resolution, and clearing the error removes that reason and no other. Then, over `SyncSignalling`:
  exactly one `signalEnumerator(for:)` carrying `NSFileProviderWorkingSetContainerItemIdentifier` and
  **zero** calls carrying a folder identifier — same shape and same reason as SCR-0005's AC7, since a
  per-folder call is discarded and asserting it would make the suite green over nothing.
- **No content refetch.** A pin and an unpin leave the item's `itemVersion.contentVersion` bytes
  identical. This is the assertion that stops the badge mechanism refetching a user's pinned Drive.
- **Artwork colour.** The catalog's sRGB values match `AppCore/Generated/DesignTokenValues.swift`
  (`--lamp` for kept-offline, `--bad` for needs-attention). `.xcassets` is JSON, so the existing
  no-colour-literal source scan in `docs/TESTING.md` does not reach it — without this test the one
  place in the repo that may hardcode a brand colour is the one place nothing checks.

**Manual gates (device, signed Debug build, testing-mode entitlement).** AC7 and AC8 exactly as the
spec states them, recorded with screenshots. AC7 is also the Q2 measurement: a failure is a finding
about delivery, and the first thing to check is working-set membership, not the resolver. The
documented remedy — a local component in SCR-0005's `metadataVersion` derivation — does not help an
item that is not in the working set, so check membership first and re-measure before changing 0005.
AC9's contact sheet is a blocker per cell, and reads the three titles against `DESIGN.md`'s writing
rules in the same pass (clause 15, which AC9 as written never mentions).

## Boundaries stubbed, and why

| Boundary | Protocol | Unverified until a device |
|---|---|---|
| `signalEnumerator` | `SyncSignalling` (SCR-0005) | that the signal reaches Finder at all — AC7 |
| Working-set membership → Finder redraw | our own membership rows | that membership is what delivers it; the inference is from the header, not measured |
| Badge rendering on a **folder** icon | — | Q3 is decided from the category table, but only AC7 shows it; A1's `FolderBadge` fallback fires here |
| `UTTypeIconFile` as the icon-binding key | — | unattested in header and corpus alike (finding 2) |
| `Sharing` rendering as an adjacent string | — | the header and Apple's published page disagree; the header is followed and the page is what the mock was drawn from |
| Conflict records | `DecorationSource`'s conflict leg | SCR-0017 lands; it is unplanned, so this is a fixture today |
| Pin writes | SCR-0001's `pin_membership` | SCR-0015 lands; this feature reads the set and never writes it |

## Carried decisions

Q1–Q5 are settled in the spec and none is reopened. Two consequences to hold on to while building.
**The one `Badge` slot is a hard framework limit** — `DecorationResolver` is the single place any
future state gets to displace kept-offline or needs-attention, and adding a case elsewhere is how R1
goes wrong. And **needs-attention is three causes, not four**: revoked authorization is account-level
and would badge every item in the domain at once, which is the failure R3 names arriving by a different
door. SCR-0018 still owes the edit striking "which consumes clause 15's set" from its Out of scope —
the menu-bar set and this set are different sets and always were.

## Manual checklist (device, signed Debug build, testing-mode entitlement)

Present and skipped in `Tests/AppCoreTests/Decorations/DecorationDeviceLaneTests.swift`, each
naming its reason in the skip message. **Unrun as of the merge.**

- **AC7 — the Q2 measurement and the ship gate.** Pin a folder; the kept-offline badge appears
  within 30 s with no Finder relaunch, remount or domain re-add. Inject a quota error on one child;
  it becomes needs-attention within 30 s while its siblings stay kept-offline. Clear it; it reverts.
  **On failure, check working-set membership before touching the resolver** — the documented remedy
  (a local component in SCR-0005's `metadataVersion` derivation) does not help an item that is not
  in the working set. Screenshots into this section.
- **AC8** — unpin the folder; the badge clears from every descendant that had no independent pin,
  within 30 s, no relaunch. The fixture tree needs at least one independently-pinned descendant,
  which must keep its badge.
- **AC9** — the greyscale contact sheet: both `Badge` artworks over a file icon and a folder icon
  at 16, 32 and 512 pt, light and dark, plus one greyscale sheet. Blocker per cell. Read the three
  titles against `DESIGN.md`'s writing rules in the same pass (clause 15, which AC9 never mentions).
- **Q3 / A1's fallback** — AC7's pinned-folder check is also the measurement that settles whether
  `Badge` draws on a directory. If it does not, the fix is an additional `FolderBadge` declaration
  with the same artwork and the same resolver output; that is additive to clause 2 and moves the
  shipped count to 4.
- **`UTTypeIconFile`** — unattested in header and corpus alike. AC7 showing a badge is what confirms
  the key binds artwork at all; no badge with no error is the failure mode, and it is
  indistinguishable from a wrong UTI.
- **`Sharing` rendering** — the header says a string from `Label`, Apple's published page says a
  badge image. The header shipped; confirm which one macOS actually draws.
