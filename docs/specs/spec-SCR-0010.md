# spec-SCR-0010 — The right-click menu (Finder custom actions)

**ID:** SCR-0010 · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P1
**Brief:** `docs/features-to-triage/consumed/SCR-finder-custom-actions.md`
**Mocks:** `design/mocks/html/finder-context-menu.html`, `design/mocks/html/finder-preflight-alert.html`
**Status:** Triaged

## Summary

Declare Scrim's Finder context-menu actions — Keep Offline, Free Up Space, Copy Drive Link, Open in
Google Drive, Export Copy…, Retry and Resolve Conflict — in `Info.plist` under
`NSExtensionFileProviderActions`, with activation predicates that read our own pin/conflict/error
state out of each item's `userInfo`; route fire-and-forget actions to the File Provider extension
and UI-bearing ones to a separate FileProviderUI extension; and gate a large pin behind a pre-flight
alert configured in `Info.plist`.

This feature owns **the menu surface and the dispatch**, not the work behind each action. Pinning
mechanics belong to SCR-0015, eviction to SCR-0016, Workspace export to SCR-0011, retry to SCR-0018,
conflict resolution to SCR-0017. Scrim calls into those; it does not reimplement them.

## Context & evidence

- Two mechanisms, chosen by whether the action needs UI: `NSFileProviderCustomAction`
  `performAction(identifier:onItemsWithIdentifiers:completionHandler:)` in the File Provider
  extension for fire-and-forget (macOS 11+), and `FPUIActionExtensionViewController`
  (`prepare(forAction:itemIdentifiers:)` → `completeRequest()` / `cancelRequest(withError:)`) in a
  separate FileProviderUI extension for anything presenting UI — `claude-local.md` §3.3.
- Both are declared identically under `NSExtensionFileProviderActions` with
  `NSExtensionFileProviderActionIdentifier`, `NSExtensionFileProviderActionName` and
  `NSExtensionFileProviderActionActivationRule` — `claude-local.md` §3.3.
- **"Your action must have a predicate or the system won't display it in the action menu. To always
  show an action, use `TRUEPREDICATE`"**, and predicates may test `userInfo` keys, e.g.
  `$fileproviderItem.userInfo."com.example.testBit" == YES` — `claude-local.md` §3.3, also recorded
  in `SYNTHESIS.md` ("A custom action with no predicate never appears").
- The rule is an `NSPredicate` format string over a dictionary with a single `fileproviderItems`
  key, shaped `SUBQUERY(fileproviderItems, $fileproviderItem, …).@count > 0` — `claude-local.md` §3.3.
- **Pre-flight alerts** are a real integration point from WWDC21: "allow you to warn the user before
  they take an action which may have unintended consequences. The alert UI and the criteria to
  activate the alert are configured in the Info.plist as well" — `claude-local.md` §3.3.
- `webViewLink` is the Drive field behind both Copy Drive Link and Open in Google Drive;
  `exportLinks` / `files.export` sit behind Export Copy — `openai-gpt56.md` §"REST Resource: files"
  and its recommended action set (Open in Google Drive, Copy Google Drive Link, Export Copy…, and
  explicitly **not** Keep Downloaded on a Workspace doc).
- A Workspace doc has no `md5Checksum`, no `sha256Checksum`, no `headRevisionId`, and
  `files.export` is capped at 10 MB — `SYNTHESIS.md`. This is why Keep Offline cannot succeed on one.
- Free Up Space and Keep Offline "are not siblings and must never be styled as a pair"; eviction is
  instant and reports partial success, pinning is a tracked commitment with a pre-flight size
  warning — `DESIGN.md` §"The asymmetry the interaction model must express".
- Nextcloud's shipping client is the precedent for the three-target split (FileProviderExt,
  FinderSyncExt, FileProviderUIExt) — `claude-local.md` §1.

### Two places the mock cannot be built as drawn

1. **`finder-context-menu.html` greys out Keep Offline on a Google Doc and on an already-pinned
   folder.** The activation rule decides *display*, not *enablement*; no disabled state is
   documented for `NSExtensionFileProviderActions`. A failing predicate removes the item entirely,
   which destroys the teaching moment DESIGN.md is explicit about. Resolved in R9/R10.
2. **`finder-context-menu.html` shows "Retry 2 failed items"** — a live count in the title.
   `NSExtensionFileProviderActionName` is documented as localizable; no `NSStringFormat` /
   `NSStringFormatValues` interpolation is documented for it (that pair is documented for
   *decoration* `LocalizedTitle` — `claude-local.md` §3.2). Resolved in R12.

The keyboard shortcuts in the mock (⌃⌘K, ⌃⌘F) have no corresponding documented plist key and are
treated as mock decoration — see Out of scope.

## Requirements

**Declaration**

1. Every action is declared under `NSExtensionFileProviderActions` with all three keys —
   `NSExtensionFileProviderActionIdentifier` (reverse-DNS, `app.scrim.action.*`),
   `NSExtensionFileProviderActionName`, `NSExtensionFileProviderActionActivationRule`.
2. No action ships without an activation rule. Where an action should always appear, the rule is
   literally `TRUEPREDICATE`.
3. Every activation rule is a `SUBQUERY(fileproviderItems, $fileproviderItem, <test>).@count > 0`
   form, or `TRUEPREDICATE`. Rules must not reference the item path.
4. Action names are localizable strings resolved from the declaring target's `InfoPlist.strings`,
   never hard-coded English in the plist body.
5. Actions are declared in the target that performs them: fire-and-forget in the File Provider
   extension, UI-bearing in the FileProviderUI extension. An action is declared exactly once.

**The state the predicates read**

6. The File Provider extension publishes, on every item it returns, a `userInfo` dictionary carrying
   at minimum: `app.scrim.isPinned` (Bool — this item or an ancestor holds an explicit pin),
   `app.scrim.isPinRoot` (Bool), `app.scrim.isWorkspaceDoc` (Bool), `app.scrim.hasLocalContent`
   (Bool), `app.scrim.hasConflict` (Bool), `app.scrim.hasFailedItems` (Bool),
   `app.scrim.needsPinPreflight` (Bool).
7. These keys are derived from the durable store (SCR-0001), not from in-memory extension state, so
   they survive an extension relaunch.
8. `app.scrim.needsPinPreflight` is computed by Scrim, not by the plist: the extension sets it on a
   folder whose recursive pinnable size or item count crosses the warn thresholds in A3. This is
   what lets a static plist criterion express a dynamic size test.

**Action inventory and predicates**

9. `app.scrim.action.keepOffline` — "Keep Offline". Rule matches items where
   `app.scrim.isPinned == NO` (Workspace docs included, per R10). Not offered on an item already
   covered by a pin.
10. Invoking Keep Offline on a selection containing a Workspace doc does not attempt a download. It
    routes to the FileProviderUI extension, which presents the explanation from the mock ("A Google
    Doc has no file to download") and completes with `cancelRequest(withError:)`. Mixed selections
    pin the blob items and name the skipped docs in the same sheet.
11. `app.scrim.action.freeUpSpace` — "Free Up Space". Rule matches items where
    `app.scrim.hasLocalContent == YES OR app.scrim.isPinned == YES`. Fire-and-forget; delegates to
    SCR-0016 and surfaces its partial-success result, never a boolean.
12. `app.scrim.action.retryFailed` — a statically-titled "Retry Failed Items". Rule matches
    `app.scrim.hasFailedItems == YES`. Fire-and-forget; delegates to SCR-0018. The count of affected
    items appears in the result surface and the menu bar, not in the menu title.
13. `app.scrim.action.copyDriveLink` — "Copy Drive Link". Rule is `TRUEPREDICATE`. Places the item's
    `webViewLink` on `NSPasteboard.general` and must not call `fetchContents` or otherwise
    materialize the item.
14. `app.scrim.action.openInDrive` — "Open in Google Drive". Rule is `TRUEPREDICATE`. Opens
    `webViewLink` in the default browser; must not materialize the item.
15. `app.scrim.action.exportCopy` — "Export Copy…". Rule matches
    `app.scrim.isWorkspaceDoc == YES`. UI-bearing (format choice) — declared in the FileProviderUI
    extension; delegates the export itself to SCR-0011.
16. `app.scrim.action.resolveConflict` — "Resolve Conflict…". Rule matches
    `app.scrim.hasConflict == YES`. UI-bearing — FileProviderUI extension; delegates to SCR-0017.
    Its copy must not imply that choosing deletes the other version.
17. For a multi-item selection, an action appears when *any* selected item satisfies the rule (the
    `@count > 0` form), and its handler tolerates items in the selection that do not.

**Dispatch and process boundaries**

18. Fire-and-forget actions are implemented in
    `performAction(identifier:onItemsWithIdentifiers:completionHandler:)` and call the completion
    handler exactly once, on every path including early error returns.
19. `performAction` must not block on network I/O for longer than it takes to enqueue durable work.
    Long-running work is handed to the durable queue and reported through the existing progress and
    error surfaces, not by holding the completion handler open.
20. Actions requiring the general pasteboard or opening a URL (R13, R14) are performed by the host
    app over the existing host↔extension channel, because an App Extension sandbox does not permit
    `NSWorkspace` URL opening. If the host is not reachable, the action fails with a user-visible
    error rather than silently succeeding.
21. UI-bearing actions present through `FPUIActionExtensionViewController.prepare(forAction:
    itemIdentifiers:)` and terminate with exactly one of `completeRequest()` or
    `cancelRequest(withError:)`. Cancelling must leave no partial work queued.

**Pre-flight alert**

22. A pre-flight alert is declared in `Info.plist` against `app.scrim.action.keepOffline`, with its
    activation criterion testing `app.scrim.needsPinPreflight == YES`.
23. The alert states the real byte count and item count of what will be downloaded, the resulting
    free space, and that the download resumes across sleep and restart — per
    `finder-preflight-alert.html`. Its confirm button reads "Keep offline", never "OK" (DESIGN.md
    §Writing).
24. If the plist alert's message string cannot interpolate per-item values (see Open questions),
    Keep Offline above the warn threshold is instead routed to the FileProviderUI extension, which
    presents the same content as a real view. The static plist alert is not shipped with a placeholder
    number in place of a real one.
25. When the pinnable subtree cannot fit (A3 block threshold), the pin is refused before any download
    is scheduled and the "Not enough room" state from the mock is shown with both real figures.
26. Cancelling the pre-flight alert schedules nothing and leaves the pin set unchanged.

**Packaging**

27. The FileProviderUI extension is a distinct target in `apps/macos/project.yml`, embedded in the
    host app, sharing the App Group and keychain access group with the File Provider extension.
28. `com.apple.developer.fileprovider.testing-mode` does not appear in either extension's release
    entitlements (`SYNTHESIS.md` §Entitlements).
29. All declared actions are available on macOS 14 and later; no action depends on a symbol
    introduced after macOS 14.

## Acceptance criteria

- **AC1** — Every declared action in `Info.plist` has a non-empty
  `NSExtensionFileProviderActionActivationRule`. Asserted by a unit test that parses both extensions'
  `Info.plist` and fails on any action missing the key or holding an empty string.
- **AC2** — Every activation rule parses as an `NSPredicate` (`NSPredicate(format:)` does not throw)
  and either equals `TRUEPREDICATE` or contains a `fileproviderItems` SUBQUERY. Unit test.
- **AC3** — Each rule evaluated against synthetic `fileproviderItems` dictionaries yields the
  expected visible/hidden result for: a cloud-only folder, a pinned folder, a Workspace doc, an item
  with a conflict, an item with failed uploads, a mixed selection. Table-driven unit test, no device.
- **AC4** — Every action identifier declared in a plist has a matching handler; every handler has a
  matching declaration. Test fails on either orphan.
- **AC5** — `performAction` calls its completion handler exactly once on success, on a Drive error,
  on an unknown identifier, and on an empty identifier set. Asserted with a counting spy.
- **AC6** — Keep Offline invoked on a Workspace doc produces zero `fetchContents` calls and zero
  download scheduling, and returns the explanatory cancellation.
- **AC7** — Copy Drive Link on a cloud-only item leaves `isDownloaded == false` afterwards and puts
  the item's exact `webViewLink` on the pasteboard. Device-gated for the pasteboard half; the
  no-materialization half is asserted against a fake provider off-device.
- **AC8** — Open in Google Drive on a cloud-only item produces zero `fetchContents` calls.
- **AC9** — Pinning a folder whose subtree exceeds the warn threshold presents the pre-flight alert
  carrying the same byte and item counts the pin set computes for that folder (equality assertion
  against the store, not a screenshot). Device-gated.
- **AC10** — Pinning a folder that exceeds the block threshold schedules no downloads and leaves the
  pin set unchanged.
- **AC11** — Cancelling the pre-flight alert leaves the pin set and the download queue unchanged.
- **AC12** — Export Copy… and Resolve Conflict… launch the FileProviderUI extension; the File
  Provider extension process performs no UI work and its `performAction` is not entered for those
  identifiers. Device-gated, asserted from the process log.
- **AC13** — Release archive of both extensions contains no
  `com.apple.developer.fileprovider.testing-mode` entitlement. Asserted in the build script.

## Out of scope

- The behaviour behind each action: pinning (SCR-0015), eviction (SCR-0016), Workspace export
  (SCR-0011), retry (SCR-0018), conflict resolution (SCR-0017). This spec covers declaration,
  predicates, dispatch and the pre-flight gate only.
- **Share…**, which appears in `finder-context-menu.html`. It is treated as Finder's own share item,
  not a Scrim-declared action. Declaring a Drive-permissions sharing UI is a separate feature.
- Keyboard shortcuts for context-menu actions — no documented plist key exists.
- Badges and decorations (SCR-0009), the menu bar surface (SCR-0008), FinderSync overlays.
- Toolbar or menu-bar-app equivalents of these actions.

## Assumptions

- **A1** — The user-facing name is "Keep Offline", per the brief, the mock and DESIGN.md;
  `INDEX.md` row 28's "Keep Downloaded" is the research's wording, not the product's.
- **A2** — A host↔extension channel already exists or is being built under SCR-0001/SCR-0008, and
  R20 uses it rather than defining one.
- **A3** — Thresholds, pending owner confirmation: **warn** when the pinnable subtree is ≥ 5 GB or
  ≥ 2,000 items; **block** when subtree bytes would leave less than 10 GB free. Both are constants in
  one place so they can be changed without touching predicates, since R8 keeps the size test out of
  the plist.
- **A4** — Recursive subtree size is already available from the durable store; this spec does not
  define how it is computed.
- **A5** — `userInfo` keys are namespaced `app.scrim.*` to match the bundle id, and predicates quote
  them (`$fileproviderItem.userInfo."app.scrim.isPinned"`) because they contain dots.
- **A6** — Workspace docs are identified by Drive MIME type upstream of this feature (SCR-0011).

## Open questions

- **Q1** — What size threshold triggers the pre-flight alert (the brief's own question): the A3
  defaults, a fraction of free disk, or a user-visible setting? `settings-offline.html` has no
  control for it today.
- **Q2** — Does the `Info.plist` pre-flight alert support `NSStringFormat` / `NSStringFormatValues`
  interpolation from `userInfo`, as decoration `LocalizedTitle` does? Undocumented for alerts.
  R24 is the fallback; this needs a device test before the plist route is committed to.
- **Q3** — Is there any documented or observable way to show a custom action **disabled** rather than
  absent? R10 assumes not. If one exists it is strictly better and R9/R10 should change.
- **Q4** — Does `NSExtensionFileProviderActionName` interpolate per-selection values, which would
  restore the mock's "Retry 2 failed items"?
- **Q5** — Is `NSPasteboard.general` writable from a File Provider extension's sandbox? R20 routes
  through the host on the assumption it is not; if it is, R20 can be simplified for R13.
- **Q6** — Ordering and separators: does the system honour plist declaration order for grouping, or
  is the mock's three-group layout unachievable?

## Risks

- **R-a** — The mock's disabled Keep Offline is not expressible as declared. R10's route (show it,
  then explain on invoke) trades a quieter menu for a click. If the owner prefers the item hidden on
  Workspace docs, the DESIGN.md teaching moment is lost and the copy needs rewriting.
- **R-b** — The pre-flight alert may not carry dynamic numbers (Q2), in which case the plist route
  degrades to a static warning and the real alert has to come from the UI extension — moving Keep
  Offline across the process boundary and changing its latency profile.
- **R-c** — Predicate evaluation happens in Finder against the `userInfo` last published for an item.
  Stale `userInfo` yields a menu that disagrees with reality (Free Up Space on an item with nothing
  local). Every state change that flips a key in R6 must republish the item.
- **R-d** — `userInfo` is carried on every enumerated item, so seven keys per item is a size cost at
  100k+ items and a memory cost in an extension with no documented limit (`SYNTHESIS.md`). Keep the
  dictionary to booleans; no strings, no nested payloads.
- **R-e** — Predicate string errors fail silently by hiding the action. Without AC1–AC3 the failure
  mode is an invisible menu that looks like a build problem, which is exactly the "cost people days"
  case the research names.
- **R-f** — Most acceptance criteria that matter (pre-flight, UI extension launch, pasteboard) are
  device-gated; off-device tests can only prove declaration and predicate logic.
