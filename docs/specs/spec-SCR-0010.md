# spec-SCR-0010 — The right-click menu (Finder custom actions)

**ID:** SCR-0010 · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P1
**Brief:** `docs/features-to-triage/SCR-finder-custom-actions.md`
**Mocks:** `design/mocks/html/finder-context-menu.html`, `design/mocks/html/finder-preflight-alert.html`
**Status:** In Review — built 2026-08-15 on `scr-0010-actions`. See **Progress** at the foot.

## Summary

Declare Scrim's Finder context-menu actions — Keep Offline, Free Up Space, Copy Drive Link, Open in
Google Drive, Export Copy…, Retry and Resolve Conflict — in `Info.plist` under
`NSExtensionFileProviderActions`, with activation predicates that read our own pin/conflict/error
state out of each item's `userInfo`; route fire-and-forget actions to the File Provider extension
and UI-bearing ones to a separate FileProviderUI extension; and gate a large pin behind a pre-flight
alert configured in `Info.plist`.

This feature owns **the menu surface and the dispatch**, not the work behind each action. Eviction
belongs to SCR-0016, Workspace export to SCR-0011, retry to SCR-0018, conflict resolution to
SCR-0017. Scrim calls into those; it does not reimplement them.

**Pinning now has an implementing owner: SCR-0019.** SCR-0015 remains a measurement spike — its own
spec states "Nothing user-facing ships from this spike. No Finder action, no menu-bar surface, no
settings row" — and produces a decision between Arm A and Arm B, not a shipping pin store. That gap
was Q9, and it was real: seven specs read or render the pin set and none wrote it.
`docs/features-to-triage/SCR-0019-shipping-pin-set.md` now owns it. **This spec declares the action
and presents the FileProviderUI gate; it does not write the pin set**, and the criteria here that
asserted store equality have moved to SCR-0019 because an empty pin set compared to itself is
unchanged, so they would have passed on a feature nobody had built.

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
  activate the alert are configured in the Info.plist as well" — `claude-local.md` §3.3. The
  research establishes that the mechanism exists and nothing whatever about its string-substitution
  surface.
- `webViewLink` is the Drive field behind both Copy Drive Link and Open in Google Drive;
  `exportLinks` / `files.export` sit behind Export Copy — `openai-gpt56.md` §1.8 ("Use `webViewLink`
  for 'Open in Google Drive,' and retrieve `exportLinks` or call `files.export` only after the user
  chooses a format"), whose recommended action set is Open in Google Drive, Copy Google Drive Link
  and Export Copy…, and explicitly **not** Keep Downloaded on a Workspace doc.
- A Workspace doc has no `md5Checksum`, no `sha256Checksum`, no `headRevisionId`, and
  `files.export` is capped at 10 MB — `SYNTHESIS.md` §"What all five agree on". This is why Keep
  Offline cannot succeed on one.
- Free Up Space and Keep Offline "are not siblings and must never be styled as a pair"; eviction is
  instant and reports partial success, pinning is a tracked commitment with a pre-flight size
  warning and "durable resume across a restart" — `DESIGN.md` §"The asymmetry the interaction model
  must express". `DESIGN.md` §"What the interface must never imply" additionally forbids implying
  the two are opposites.
- Nextcloud's shipping client is the precedent for the three-target split (FileProviderExt,
  FinderSyncExt, FileProviderUIExt) — `claude-local.md` §1.3. **Weak-tier evidence:** its sole
  source is deepwiki.com, a third-party wiki, not Apple or Nextcloud first-party. It corroborates
  that the shape is buildable; it establishes nothing about its correctness.

### Three places the mock cannot be built as drawn

1. **`finder-context-menu.html` greys out Keep Offline on a Google Doc.** The activation rule
   decides *display*, not *enablement*; no disabled state is documented for
   `NSExtensionFileProviderActions`. A failing predicate removes the item entirely, which destroys
   the correction `DESIGN.md` §"What the interface must never imply" asks for — the interface must
   not imply a Google Doc is a file you can edit offline, and an absent menu item teaches nothing.
   **Resolved in R11:** show the action, explain on invoke.
2. **`finder-context-menu.html` greys out Keep Offline on an already-pinned folder, and Free Up
   Space on a cloud-only folder.** Both are **accepted divergences, not resolved ones**: R10 hides
   Keep Offline where `isPinned == YES`, and R12 hides Free Up Space where nothing is local, so in
   both specimens the item is absent rather than disabled. That is the same outcome case 1 calls a
   problem; it is accepted here because neither absence misleads — there is no false model of Drive
   to correct, only an action with nothing to do. **The mock must be redrawn** to show these two
   items missing rather than greyed. If the owner instead wants them shown-and-explained for
   consistency with R11, that is a copy and predicate change, not a framework limit.
3. **`finder-context-menu.html` shows "Retry 2 failed items"** — a live count in the title.
   `NSExtensionFileProviderActionName` is documented as localizable; no `NSStringFormat` /
   `NSStringFormatValues` interpolation is documented for it (that pair is documented for
   *decoration* `LocalizedTitle` — `claude-local.md` §3.2). Resolved in R13.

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
   form, or `TRUEPREDICATE`. **Scrim design rule, not a framework constraint:** rules test
   `userInfo` keys only and must not reference the item path or filename, because item identity is
   the Drive `fileId` and never a path, and File Provider compares filenames case-insensitively
   while Drive does not (`SYNTHESIS.md` §"What all five agree on" and §"Facts to design against").
   No documented predicate restriction forbids path references; this one is ours.
4. Action names are localizable strings. `claude-local.md` §3.3 establishes that
   `NSExtensionFileProviderActionName` is localizable and nothing more; **the resolution mechanism
   is a Scrim decision** — names resolve from the declaring target's `InfoPlist.strings`, never
   hard-coded English in the plist body. If a device test shows that route does not resolve, the
   fallback is a `Localizable.strings` lookup performed by the handler for any user-visible echo of
   the name, with the plist carrying the base-language string.
5. Actions are declared in the target whose process **receives** the invocation: fire-and-forget in
   the File Provider extension, UI-bearing in the FileProviderUI extension. An action is declared
   exactly once. The host app is never a declaring target — it is not an app extension and cannot
   carry `NSExtensionFileProviderActions` — so an action the host ultimately performs (R14, R15) is
   still declared in, and received by, the File Provider extension.

5a. **`NSExtensionFileProviderAllowsContextualMenuDownloadEntry` is set to `0`.** Left at its
   default the system draws its own "Download Now" contextual item, which would sit in the same menu
   as our Keep Offline and mean something different: a one-off materialization that the system may
   evict again at any moment, beside a commitment that survives. Two controls that look like the same
   promise and are not is exactly the false model `DESIGN.md` forbids. The cost of turning it off is
   real and accepted — a user who wants a single file now, without pinning it, opens it, which is
   what materializes a dataless file anyway.

**The state the predicates and handlers read**

6. The File Provider extension publishes, on every item it returns, a `userInfo` dictionary carrying
   the boolean keys **this spec's predicates read**: `app.scrim.isPinned.inherited`,
   `app.scrim.isWorkspaceDoc`, `app.scrim.hasLocalContent`, `app.scrim.hasConflict`,
   `app.scrim.hasFailedItems`, `app.scrim.needsPinPreflight`, and `app.scrim.canExport`
   (SCR-0011 clause 16's key, which the old closed set forbade even though SCR-0011's own acceptance
   criteria require the predicate).

   **Pin state is inherited by the framework, not flattened by us.** The header provides exactly this:
   any `userInfo` key ending in `.inherited` is visible to descendants via `inheritedUserInfo`, and
   `resolvedUserInfo` merges an item's own `.inherited` keys with its ancestors' — with each value
   taken from the *nearest* ancestor that defines it, so a subfolder can override. Action predicates
   are explicitly in that audience. An earlier draft defined `app.scrim.isPinned` as "this item **or
   an ancestor** holds an explicit pin", which meant republishing every descendant when a folder was
   pinned: pinning a 10,000-child folder became a 10,000-item metadata burst to compute something
   the system already derives.

   **The set is this spec's predicate dictionary, not a cross-spec lock.** It was written as closed
   on the grounds that SCR-0009 reads "this same dictionary" and requires every referenced key to be
   populated — but SCR-0009 resolves its badges from the durable pin set and error rows (its clauses
   8 and 10), ships literal decoration titles (clause 14), and never names these keys at all. The
   lock therefore protected nothing and blocked SCR-0011. `app.scrim.isPinRoot` is dropped: no rule
   in this spec and no decoration in SCR-0009 reads it, and R-d prices every key on every enumerated
   item.
7. These keys are derived from the durable store (SCR-0001), not from in-memory extension state, so
   they survive an extension relaunch.
8. `app.scrim.needsPinPreflight` is computed by Scrim, not by the plist: the extension sets it on a
   folder whose recursive pinnable size or item count crosses the warn thresholds in A3. This is
   what lets a static plist criterion express a dynamic size test.
9. The durable store persists each item's Drive `webViewLink` alongside its metadata, so R14 and R15
   can read it without a network call and without materializing the item. **This is a change to
   SCR-0005's persisted field set, which does not name `webViewLink` today** — SCR-0005 must add it
   or R14/R15 cannot be met alongside R20's no-blocking-I/O rule (Q8). The link lives in the record,
   never in `userInfo`, which R-d restricts to booleans. Where the field is absent for an item, the
   action fails with a user-visible error naming the item; it never falls back to a synthesised
   `https://drive.google.com/…` URL built from the `fileId`.

**Action inventory and predicates**

10. `app.scrim.action.keepOffline` — "Keep Offline". Rule matches items where
    **`app.scrim.isPinned != YES`** (Workspace docs included, per R11 — this **overrides** SCR-0011
    clause 13's earlier "the predicate matches nothing" on a Workspace-only selection, and that spec
    has been amended to follow; mixed selections already agreed, pinning only the blob members).
    Not offered on an item already covered by a pin — accepted divergence from the mock, case 2
    above.

    **`!= YES`, not `== NO`, and the difference is the whole feature.** A `userInfo` key that is
    absent reads as nil, and `nil == NO` evaluates false, so the `== NO` form this clause used to
    carry hides Keep Offline on every item whose key has not been written — which is every item
    until the pin engine ships, and every item the engine has not reached afterwards. The failure is
    silent: a correct predicate, a correct action, and an empty menu. `!= YES` treats absent and
    false alike, which is the intended reading of "not currently pinned".
11. Invoking Keep Offline on a selection containing a Workspace doc does not attempt a download.
    **`app.scrim.action.keepOffline` is declared only in the FileProviderUI extension** (R5: the
    declaring target *is* the receiver, and an action is declared exactly once), so the same
    controller that handles every other Keep Offline invocation presents the explanation from the
    mock ("A Google Doc has no file to download") and finishes with `completeRequest()` once the user
    acknowledges. There is no hand-off from a `performAction` in the File Provider extension into
    `prepare(forAction:)` — that route does not exist, and declaring the identifier in both targets
    would contradict R5's "exactly once". Every Keep Offline invoke is therefore a UI action, which
    is what the FileProviderUI header already asks for: "Provide some sort of feedback, even if the
    action doesn't require interaction.".
    `cancelRequest(withError:)` is reserved for a genuine user cancellation: nothing failed here —
    the user asked and we answered — and returning an error invites Finder to draw a second system
    error over our sheet (Q10). Mixed selections pin the blob items and name the skipped docs in the
    same sheet.
12. `app.scrim.action.freeUpSpace` — "Free Up Space". Rule matches items where
    `app.scrim.hasLocalContent == YES OR app.scrim.isPinned == YES`. Fire-and-forget; delegates to
    SCR-0016 and surfaces its partial-success result, never a boolean.
13. `app.scrim.action.retryFailed` — a statically-titled "Retry Failed Items". Rule matches
    `app.scrim.hasFailedItems == YES`, where that key is true on an item that itself has a
    non-terminal failed transfer **or** is a folder with at least one such descendant (the mock's
    folder specimen). Fire-and-forget: the handler enqueues one `retryTransfer` command per failed
    item in the selection — the same host-legal `commands` row SCR-0008 clause 11 uses and SCR-0001
    R13 already represents — and completes. **SCR-0007 executes those rows; SCR-0018 is not on this
    path.**

    An earlier draft said this action "delegates to SCR-0018", which named no callee that exists:
    SCR-0018's own out-of-scope list hands retry machinery to SCR-0007, and nothing in SCR-0018
    accepts a Finder identifier set. AC5 would still have counted one completion, so the gap was
    invisible to the criterion. The count of affected items appears in the result surface and the
    menu bar, not in the menu title.
14. `app.scrim.action.copyDriveLink` — "Copy Drive Link". Rule is `TRUEPREDICATE`. Places the
    stored `webViewLink` (R9) on `NSPasteboard.general` and must not call `fetchContents` or
    otherwise materialize the item.
15. `app.scrim.action.openInDrive` — "Open in Google Drive". Rule is `TRUEPREDICATE`. Opens the
    stored `webViewLink` (R9) in the default browser; must not materialize the item.
16. `app.scrim.action.exportCopy` — "Export Copy…". Rule matches **`app.scrim.canExport == YES`**,
    which is `isWorkspaceDoc` ANDed with the account's cached `about.get exportFormats` reporting at
    least one target for that MIME type (SCR-0011 clause 16 already fetches and caches that set).
    UI-bearing (format choice) — declared in the FileProviderUI extension, which also presents the
    sheet; SCR-0011 supplies the sheet's contents and performs the export.

    **The predicate was `isWorkspaceDoc` and that could not satisfy SCR-0011's own criterion**: a
    Workspace type with an empty `exportFormats` row still matches `isWorkspaceDoc`, so Export Copy
    would appear on an item Drive cannot export and SCR-0011's assertion that it is "absent from the
    menu for an item whose `canExport` key is false" could never pass. The two specs also disagreed
    on the namespace (`app.scrim.*` vs `scrim.fledgeling.app.*` — only the former is quotable by A5's
    predicate rule) and on the process (FileProviderUI vs "signals the host app", which is not a File
    Provider action path at all). All three are settled here, and SCR-0011 clause 16 follows.
17. `app.scrim.action.resolveConflict` — "Resolve Conflict…". Rule matches
    `app.scrim.hasConflict == YES`. UI-bearing — FileProviderUI extension; delegates to SCR-0017.
    Its copy must not imply that choosing deletes the other version (`DESIGN.md` §"What the
    interface must never imply" — "Both versions survive; the user deletes one").
18. For a multi-item selection, an action appears when *any* selected item satisfies the rule (the
    `@count > 0` form), and its handler tolerates items in the selection that do not. A mixed
    selection can therefore show Keep Offline and Free Up Space together; when it does they are
    placed in different plist declaration groups and neither is styled as the other's counterpart,
    per `DESIGN.md` §"What the interface must never imply". Whether declaration order actually
    produces separated groups is Q6; if it does not, this requirement reduces to naming and copy.

**Dispatch and process boundaries**

19. Fire-and-forget actions are implemented in
    `performAction(identifier:onItemsWithIdentifiers:completionHandler:)` and call the completion
    handler exactly once, on every path including early error returns.
20. `performAction` must not block on network I/O for longer than it takes to enqueue durable work.
    Long-running work is handed to the durable queue and reported through the existing progress and
    error surfaces, not by holding the completion handler open.
21. **Neither of the two actions that needed a host round-trip needs one, so no extension→host
    channel is built here.** The two are split by mechanism, settled in review Q5:
    - **Copy Drive Link** writes `NSPasteboard.general` directly from `performAction` in the File
      Provider extension. Sandboxed macOS processes write the general pasteboard without a special
      entitlement.
    - **Open in Google Drive** is declared in FileProviderUI and calls
      `-[NSExtensionContext openURL:completionHandler:]` — "Asks the host to open a URL on the
      extension's behalf" (`NSExtensionContext.h`). `FPUIActionExtensionContext` inherits it and does
      **not** mark it unavailable, though it does mark `completeRequestReturningItems` unavailable,
      so the absence is meaningful rather than an oversight.

    An earlier draft had both actions performed by the host over an extension→host mechanism that no
    spec owned, on the assumption that an App Extension sandbox permits neither. Do not reintroduce
    it: SCR-0008 owns Darwin notifications plus App Group request rows **if** a device check shows
    either arm above is wrong, and SCR-0008's `NSFileProviderServicing` pair stays host→extension. A
    fourth IPC path invented here would duplicate SCR-0008 and leave two owners.
22. Because neither action crosses to the host, the host not running is not a failure mode for them
    and nothing launches it. A failure in either arm is reported where it happened: a denied
    pasteboard write or a refused `openURL` shows a user-visible error and leaves the pasteboard
    unmodified. That is the test to write — never a "host unreachable" test, which would be
    exercising a path this spec no longer has. If a device check does fail, the actions are blocked
    until SCR-0008 adds the request row, which is a sequencing cost rather than lost work.
23. UI-bearing actions present through `FPUIActionExtensionViewController.prepare(forAction:
    itemIdentifiers:)` and terminate with exactly one of `completeRequest()` or
    `cancelRequest(withError:)`. Cancelling must leave no partial work queued and no pin-set write
    committed.

**Pre-flight alert**

24. **The pre-flight is a view in the FileProviderUI controller, not a plist alert. There is no
    plist pre-flight for a custom action.** An earlier draft declared one in `Info.plist` against
    `app.scrim.action.keepOffline` with an activation criterion on `needsPinPreflight`. That
    mechanism does not exist: Apple's *Adding Actions to the Context Menu* lists three keys and stops
    — identifier, name, activation rule — and the `Info.plist` alert the WWDC line points at is
    `NSFileProviderUserInteractions`, whose `action` values are a **closed set** (`Move`, `MoveOut`,
    `MoveIn`, `Copy`, `CopyOut`, `CopyIn`, `Trash`, `Create`, `Delete`, `ExcludeFromSync`, `Rename`).
    Keep Offline is a custom action and is not among them, so no activation criterion can attach to
    it, and its `Alert` substitution tokens are `matchingItemsCount` / `firstMatchingItem.filename`
    and similar — not `userInfo` byte totals.

    Since R11 already makes the FileProviderUI extension the receiver of **every** Keep Offline
    invocation, the pre-flight is simply what that controller presents before scheduling: it has the
    selection, it can compute the aggregate, and it can render real numbers. `needsPinPreflight`
    survives as the cheap per-folder hint that tells the controller a single-folder invocation is
    worth pre-flighting; it is no longer a plist criterion.
25. The pre-flight view states the real byte count and item count of what will be downloaded, the resulting
    free space (`finder-preflight-alert.html`), and that the download resumes across sleep and
    restart — sleep per the mock ("resumes if you close the lid"), restart per `DESIGN.md`
    §"The asymmetry the interaction model must express" ("durable resume across a restart"); the
    mock alone does not support the restart half. Its confirm button reads "Keep offline", never
    "OK" (`DESIGN.md` §Writing — "Buttons say the outcome, never 'OK'").
26. **The per-item flag does not cover a multi-item selection.** `needsPinPreflight` is set per
    folder (R8), so a selection of many individually-small unpinned items — 3,000 files at 20 MB is
    60 GB — sets it on none of them and no plist criterion fires. Keep Offline's handler therefore
    computes the selection aggregate before scheduling anything, and where the aggregate crosses a
    warn or block threshold in A3 the **same FileProviderUI controller** (R11 — it already receives
    every invocation) presents the same content as R25 and R28 as a real view. The plist alert is an
    optimisation for the single-folder case, never the only gate.
27. ~~If the plist alert's message string cannot interpolate per-item values…~~ **Withdrawn.** The
    question it answered (Q2: does the plist pre-flight support `NSStringFormat` from `userInfo`?)
    was the wrong question — there is no custom-action plist alert to interpolate into (clause 24).
    Every Keep Offline invocation, above or below the warn threshold, is presented by the
    FileProviderUI controller, which has the real numbers by construction.
28. When the pinnable subtree or the selection aggregate cannot fit (A3 block threshold), the pin is
    refused before any download is scheduled and the "Not enough room" state from the mock is shown
    with both real figures.
29. Cancelling the pre-flight alert schedules nothing and leaves the pin set unchanged.

**Packaging**

30. The FileProviderUI extension is a distinct target in `apps/macos/project.yml`, embedded in the
    host app, sharing the App Group and keychain access group with the File Provider extension.
31. `com.apple.developer.fileprovider.testing-mode` does not appear in either extension's release
    entitlements — `SYNTHESIS.md` §"Facts to design against", Entitlements paragraph ("dev-only and
    **must be stripped before TestFlight/MAS**").
32. All declared actions are available on macOS 14 and later, matching
    `apps/macos/project.yml` (`options.deploymentTarget.macOS: "14.0"`); no action depends on a
    symbol introduced after macOS 14. This does not contradict `SYNTHESIS.md`'s "Target the macOS 15
    API set" — that names the newest API set worth relying on given Tahoe adds nothing to File
    Provider, not a deployment floor. Both mechanisms here predate 14; `NSFileProviderCustomAction`
    is macOS 11+ (`claude-local.md` §3.3).

## Acceptance criteria

- **AC1** — Every declared action in `Info.plist` has a non-empty
  `NSExtensionFileProviderActionActivationRule`. Asserted by a unit test that parses the
  `Info.plist` of both declaring targets — the File Provider extension and the FileProviderUI
  extension; the host declares none (R5) — and fails on any action missing the key or holding an
  empty string.
- **AC2** — Every activation rule parses as an `NSPredicate` and either equals `TRUEPREDICATE` or
  contains a `fileproviderItems` SUBQUERY. **`NSPredicate(format:)` is not throwing in Swift** — a
  malformed format string raises `NSInvalidArgumentException`, which Swift cannot catch, so a test
  written as "`NSPredicate(format:)` does not throw" either crashes the test process or passes
  vacuously. The assertion runs each rule through an Objective-C `@try`/`@catch` shim compiled into
  the test target and fails on a caught exception. That shim is a deliverable of this spec.
- **AC3** — Each rule evaluated against synthetic `fileproviderItems` dictionaries yields the
  expected visible/hidden result for: a cloud-only folder, a pinned folder, a Workspace doc, an item
  with a conflict, an item with failed uploads, a mixed selection. Table-driven unit test, no device.
- **AC4** — Every action identifier declared in a plist has a matching handler — a `performAction`
  branch or an FPUI view-controller case — and every handler has a matching declaration. Test fails
  on either orphan.
- **AC5** — `performAction` calls its completion handler exactly once on success, on a Drive error,
  on an unknown identifier, and on an empty identifier set. Asserted with a counting spy. **A fifth
  case: the returned `NSProgress` is cancelled mid-action**, and the handler is still called exactly
  once, with `NSUserCancelledError`. The header obliges that completion; without the case, an action
  that returns a progress nobody completes passes the other four while hanging Finder.
- **AC6** — Keep Offline invoked on a Workspace doc produces zero `fetchContents` calls and zero
  download scheduling, and terminates in `completeRequest()` after the explanation is acknowledged
  (R11) — not in `cancelRequest(withError:)`. Asserted with a spy on the FPUI request lifecycle.
- **AC7** — Copy Drive Link on a cloud-only item **triggers no materialization** — asserted as zero
  `fetchContents` calls and zero download requests against a fake provider, **not** by reading
  `isDownloaded`, which a replicated extension ignores ("downloaded and downloading are ignored, as
  they can be inferred from the result of calls to `fetchContentsForItemWithIdentifier`") and which
  would therefore report the same value whatever the action did. It puts
  on the pasteboard the exact string the durable store holds in that item's `webViewLink` field
  (R9), read from the store inside the assertion rather than compared against a literal.
  Device-gated for the pasteboard half; the no-materialization half is asserted off-device.
- **AC8** — Open in Google Drive on a cloud-only item produces zero `fetchContents` calls and zero
  Drive API calls, reading the URL from the store (R9). Fake provider, off-device.
- **AC9** — Pinning a folder whose subtree exceeds the warn threshold presents a pre-flight carrying
  the same byte and item counts the pin set computes for that folder, asserted by equality against
  the store rather than by screenshot. **There is no route branch**: clause 24 established that the
  plist pre-flight does not exist for a custom action, so every invocation goes through the
  FileProviderUI controller. Assert on the view model that controller is handed — byte count, item
  count, free-space-after — and on the branch it takes (proceed / warn / block).
- **AC10** — Pinning a folder that exceeds the block threshold schedules no downloads and leaves the
  pin set unchanged.
- **AC11** — Cancelling the pre-flight alert leaves the pin set and the download queue unchanged.
- **AC12** — Export Copy… and Resolve Conflict… run in the FileProviderUI extension. Asserted by
  three checks, none of which is "the extension performs no UI work" — an absence a process log
  cannot establish: the File Provider extension's `performAction` is not entered for those two
  identifiers (counting spy, off-device); those two identifiers appear only in the FileProviderUI
  extension's `Info.plist` (AC4's parser); and an `FPUIActionExtension` process exists for the
  request while the File Provider extension binary links no AppKit window entry point (device-gated,
  from the process list plus a linked-framework check).
- **AC13** — Release archive of both extension targets contains no
  `com.apple.developer.fileprovider.testing-mode` entitlement. Asserted in the build script.
- **AC14** — Every FPUI action path terminates in exactly one of `completeRequest()` or
  `cancelRequest(withError:)` — counting spy across the success, user-cancel and error paths — and a
  cancelled path leaves the durable queue empty and the pin set byte-identical to its pre-invocation
  state (R23).
- **AC15** — Keep Offline on a multi-item selection whose aggregate crosses the warn threshold
  presents the pre-flight even though no single item carries `needsPinPreflight` (R26); the same
  selection crossing the block threshold schedules nothing. Off-device against a fake provider with
  a synthetic 3,000-item selection.
- **AC16** — Copy Drive Link with the pasteboard write refused, and Open in Google Drive with
  `openURL` refused, each produce a user-visible error and leave the pasteboard unmodified (R22).
  Asserted with those two calls stubbed to fail. **Not** a "host unreachable" test: clause 21
  removed the host round-trip, so a test stubbing a host channel would be exercising a path this
  spec no longer has and would pass while both real arms were broken.

## Out of scope

- The behaviour behind each action: eviction (SCR-0016), Workspace export (SCR-0011), retry
  (SCR-0018), conflict resolution (SCR-0017), and pinning (no owner — Q9). This spec covers
  declaration, predicates, dispatch and the pre-flight gate only.
- **Share…**, which appears in `finder-context-menu.html`. It is treated as Finder's own share item,
  not a Scrim-declared action. Declaring a Drive-permissions sharing UI is a separate feature.
- Keyboard shortcuts for context-menu actions — no documented plist key exists.
- Badges and decorations (SCR-0009), the menu bar surface (SCR-0008), FinderSync overlays.
- Toolbar or menu-bar-app equivalents of these actions.
- Defining the extension→host channel R21 depends on. This spec states the requirement and the
  direction; Q7 assigns the owner.

## Assumptions

- **A1** — The user-facing name is "Keep Offline", per the brief, the mock and DESIGN.md;
  `INDEX.md` row 28's "Keep Downloaded" is the research's wording, not the product's.
- **A2** — ~~A host↔extension channel already exists or is being built under SCR-0001/SCR-0008.~~
  **Withdrawn on review.** The channel SCR-0008 defines runs host→extension only; no extension→host
  path exists in any spec. R21 and R22 now carry the gap explicitly and Q7 assigns it.
- **A3** — Thresholds, pending owner confirmation: **warn** when the pinnable subtree or the
  selection aggregate is ≥ 5 GB or ≥ 2,000 items; **block** when the bytes would leave less than
  10 GB free. Both are constants in one place so they can change without touching predicates, since
  R8 keeps the size test out of the plist. Consistent with the mock's block specimen (41.8 GB
  wanted, 12 GB free). Unconfirmed — see Q1.
- **A4** — Recursive subtree size is already available from the durable store; this spec does not
  define how it is computed. It is not named in SCR-0001 or SCR-0005 either — if it is still absent
  when planning starts it joins Q9's dependency set.
- **A5** — `userInfo` keys are namespaced `app.scrim.*` to match the bundle id, and predicates quote
  them (`$fileproviderItem.userInfo."app.scrim.isPinned"`) because they contain dots.
- **A6** — Workspace docs are identified by Drive MIME type (`application/vnd.google-apps.*`)
  upstream of this feature, under SCR-0011.

## Decisions

All ten open questions were settled on 2026-08-15 by out-of-family review
(`docs/reviews/review-SCR-0010.md`), which carries the reasoning and the cost-if-wrong for each. The
three that blocked this spec:

- **Q1 — pre-flight thresholds. A3 ships as written:** warn at ≥5 GB **or** ≥2,000 pinnable items;
  block when the download would leave less than 10 GB free. No Settings control (`settings-offline.html`
  has none) and **no fraction-of-free-disk rule** — a fraction makes the same folder warn on one Mac
  and not another, which is not something a user can reason about. The mock's block specimen (41.8 GB
  wanted, 12 GB free) is a plain does-not-fit block, which A3 already produces.
- **Q7 — extension→host channel. No new channel.** Finding 2 and Q5 removed the two actions that
  created the gap. SCR-0016 A4 already uses Darwin plus the store for extension→host *results*, and
  SCR-0008 clause 11 already writes host-legal `commands` rows; a fourth IPC path would be invented
  for nothing. If Q5's device check fails for pasteboard or `openURL`, SCR-0008 owns the fallback.
- **Q9 — who productionises pinning. SCR-0019**, allocated the same day (see above).

## Open questions — none remain open

Kept as the record of what was asked and why: all ten were decided by the out-of-family review; the three that blocked this spec are written out under **Decisions** above, and the remaining seven are decided with their reasoning in `docs/reviews/review-SCR-0010.md` §Job 2. **Nothing below blocks planning or
implementation.** Where a decision and the text beneath it disagree, the decision wins.

### As originally asked

- **Q1** — What size threshold triggers the pre-flight alert (the brief's own question): the A3
  defaults, a fraction of free disk, or a user-visible setting? `settings-offline.html` has no
  control for it today. **Blocking** — A3 is unconfirmed and AC10/AC15 assert against it.
- **Q2** — Does the `Info.plist` pre-flight alert support `NSStringFormat` / `NSStringFormatValues`
  interpolation from `userInfo`, as decoration `LocalizedTitle` does? Undocumented for alerts.
  R27 is the fallback; this needs a device test before the plist route is committed to.
- **Q3** — Is there any documented or observable way to show a custom action **disabled** rather than
  absent? R11 assumes not. If one exists it is strictly better and R10, R11 and both mock
  divergences should change.
- **Q4** — Does `NSExtensionFileProviderActionName` interpolate per-selection values, which would
  restore the mock's "Retry 2 failed items"?
- **Q5** — Is `NSPasteboard.general` writable from a File Provider extension's sandbox, and is
  `NSWorkspace` URL activation permitted there? R21 routes through the host on the assumption
  neither is; if either is, R21/R22 simplify and Q7 shrinks.
- **Q6** — Ordering and separators: does the system honour plist declaration order for grouping, or
  is the mock's three-group layout unachievable? R18's separation clause depends on the answer.
- **Q7** — Which spec owns the extension→host channel R21 depends on, and is a Darwin notification
  plus an App Group request record the right shape? SCR-0008's `NSFileProviderServicing` pair runs
  the other way. **Blocking** — two of seven actions have no dispatch mechanism until this is
  answered.
- **Q8** — Does SCR-0005 add `webViewLink` to its persisted field set (R9), or does this spec carry
  its own sidecar table? Its spec does not name the field today, and R14/R15 cannot meet R20 without
  it.
- **Q9** — Which id productionises pinning? SCR-0015 is a spike that ships nothing user-facing and
  `LEDGER.md` allocates no successor, yet Keep Offline, the pre-flight gate and AC9/AC10/AC11/AC15
  all read or write a pin set no shipping spec creates. **Blocking** — needs a new ledger id
  allocated at triage.
- **Q10** — Does returning `cancelRequest(withError:)` from an FPUI controller cause Finder to draw
  its own error alert over the presented sheet? R11 sidesteps the question by completing instead; a
  device test would confirm the reasoning.

## Risks

- **R-a** — The mock's disabled Keep Offline is not expressible as declared. R11's route (show it,
  then explain on invoke) trades a quieter menu for a click. If the owner prefers the item hidden on
  Workspace docs, the DESIGN.md correction is lost and the copy needs rewriting.
- **R-b** — The pre-flight alert may not carry dynamic numbers (Q2), in which case the plist route
  degrades to a static warning and the real alert has to come from the UI extension — moving Keep
  Offline across the process boundary and changing its latency profile. R26 already forces that
  route for multi-item selections, so the UI-extension path is on the critical path regardless of
  how Q2 resolves.
- **R-c** — Predicate evaluation happens in Finder against the `userInfo` last published for an item.
  Stale `userInfo` yields a menu that disagrees with reality (Free Up Space on an item with nothing
  local). Every state change that flips a key in R6 must republish the item.
- **R-d** — `userInfo` is carried on every enumerated item, so seven keys per item is a size cost at
  100k+ items and a memory cost in an extension with no documented limit (`SYNTHESIS.md` §"What
  nobody knows"). Keep the dictionary to booleans; no strings, no nested payloads — which is why R9
  puts `webViewLink` in the store rather than here.
- **R-e** — Predicate string errors fail silently by hiding the action. Without AC1–AC3 the failure
  mode is an invisible menu that looks like a build problem, which is exactly the "cost people days"
  case the research names. AC2's exception shim is what makes that gate real rather than vacuous.
- **R-f** — Most criteria that matter over the plist route (pre-flight rendering, UI extension
  launch, pasteboard) are device-gated; off-device tests can only prove declaration, predicate logic
  and dispatch routing.
- **R-g** — Two of seven actions (Copy Drive Link, Open in Google Drive) depend on a process the
  product elsewhere treats as optional. `DESIGN.md` states quitting the menu bar app must not stop
  sync; it says nothing about menu actions, and under R22 quitting it does break these two. If that
  is unacceptable, Q5 has to resolve in favour of the extension acting directly, or the two actions
  leave this release.
- **R-h** — This spec reaches beyond "the menu surface and the dispatch" in three places it cannot
  avoid: R6 imposes a `userInfo` contract on every enumerated item (shared with SCR-0009), R9 changes
  SCR-0005's persisted fields, and R21 needs a channel no spec owns. Each is named rather than
  absorbed, but a planner should expect cross-spec edits, not a self-contained feature.

## Review log

- **2026-08-15 — adversarial spec review, in-family (Claude).** The out-of-family lane
  (`codex gpt-5.6-sol`) is rate-limited until 2026-08-20, so this spec was reviewed by the same
  model family that wrote it. **Logged downgrade:** shared-family blind spots — a plausible-sounding
  API claim, a shared misreading of a cited section — are the failure mode this review is least able
  to catch. Re-run out-of-family after 2026-08-20 before this spec is treated as evidence-complete.
  Changes made: withdrew A2; added R9, R22, R26 and AC14–AC16; rewrote AC2, AC9 and AC12 into
  assertable form; split the mock-divergence section from two cases to three; opened Q7, Q8, Q9, Q10;
  relabelled R3, R4 and R21 as design decisions rather than cited framework constraints; corrected
  five citation locators.

## Progress — 2026-08-15

Built on `scr-0010-actions`. `swift build` and `pnpm install --frozen-lockfile && turbo run
typecheck build --force` both clean; `swift test` reports **472 tests, 24 skipped, 0 failures**
against a 375/16 baseline — 97 added, 8 of them the device lane below, and nothing removed.

### Measured before anything was written

**A quoted dotted `userInfo` key path resolves, including the three-segment `.inherited` form.**
That was the one question that would have forced a rename of every key, and it was answered against
`NSPredicate.evaluate(with:)` on this toolchain rather than reasoned about. The same probe confirmed
the trap R10 names: on an item whose key was never published,
`…userInfo."app.scrim.isPinned" == NO` evaluates **false** and `!= YES` evaluates **true**. The
`== NO` spelling is therefore unrepresentable — `ActivationRule` has no case for it — and
`ActivationRuleEvaluationTests` carries the bare-`userInfo` specimen plus a control proving the two
spellings differ.

**The plist nesting is `NSExtension` → `NSExtensionFileProviderActions`**, taken from Nextcloud's
shipping `FileProviderUIExt/Info.plist`. Apple's own sample shows the key with its enclosing context
stripped, so this is a shipping precedent rather than a documented one, and it is first on the
device checklist.

### Delivered

`Sources/AppCore/Actions/` holds the whole decision surface — `ActionIdentifier` (the seven, and
each one's receiver), `ActionCatalog` (the single list both plists are checked against),
`ActivationRule`, `ItemUserInfo`, `ActionHandlers` + `CustomActionRouter`, `KeepOfflineSelection`,
`PinPreflight`, `DriveLinkAction`, `PasteboardWriting`, `ExtensionURLOpening`,
`ActionRequestTerminating` and `UIActionCoordinator`. `Sources/PredicateExceptionShim` is AC2's
Objective-C `@try`/`@catch`. `Sources/FileProviderUIExtension/ActionViewController.swift` is the
third process's shell, wired as an SPM target as well as an Xcode one, so the gate compiles it;
`Sources/AppUI/Actions/` carries the three views and their copy. `EnumeratedItem` now publishes
`userInfo`. R5a's `NSExtensionFileProviderAllowsContextualMenuDownloadEntry = 0` is set.

Two prerequisites this feature does not own were applied first, as their own commit:
`ExtensionStoring.enqueue(_:)` (R13's route onto SCR-0007's queue) and the clarification that the
FPUI extension is a **host-role** store client (SCR-0019 clause 3) — both recorded in
spec-SCR-0001's consolidated table. SCR-0005's `webViewLink`/`resourceKey` and SCR-0011's clauses 13
and 16 were already in their shipped form.

### Criteria

| AC | State | Note |
|---|---|---|
| AC1, AC2, AC4 | met | `ActionDeclarationTests`, both directions, with a refuses-to-run-on-zero guard and the shim's positive control |
| AC3 | met | `ActivationRuleEvaluationTests`, including the never-published-key row |
| AC5 | met | five cases including the cancelled `NSProgress`. `Progress.cancellationHandler` is dispatched **asynchronously** — `cancel()` returns first — so the test waits rather than asserting inline |
| AC6, AC9, AC10, AC11, AC14, AC15 | met | `UIActionCoordinatorTests`; every zero-count assertion is paired with a control that reaches a non-zero one |
| AC7, AC8, AC16 | met off-device | materialization asserted as zero queued transfers plus zero Drive requests, never by reading `isDownloaded`. The pasteboard and `openURL` halves are device-gated |
| AC12 | partial | the two off-device checks pass; the process-list and linked-framework check is device work |
| AC13 | met for the committed files | the signed-binary read is device work |

### Parked, with reasons — `Tests/AppCoreTests/Actions/ActionDeviceLaneTests.swift`

Eight criteria are present and explicitly skipped: the menu actually appearing (plist nesting),
`NSExtensionFileProviderActionName` resolving through `InfoPlist.strings`, `NSPasteboard.general`
from the `fileproviderd` sandbox, `extensionContext.open` from a view service (tested with the menu
bar app **quit**, which is R-g's point), AC12's third check, AC13's signed half, Q6's grouping and
Q10's double-alert question.

### Deliberate divergences from the spec text

- **A3's figures are a floor, not a total, until SCR-0019 ships.** A4 assumes a recursive subtree
  size the store does not have. `PinnableEstimate.isExact` carries that into the sheet and the copy
  says "at least"; a floor presented as a total would be a false claim in the one place this
  product puts a number in front of a decision. No inexact-implies-warn rule was invented — that
  would make every pin noisy while enumeration ran.
- **Free Up Space and Export Copy report unimplemented** rather than succeeding silently: SCR-0016
  and SCR-0011 own the work, and an empty success would be a claim about the user's data.
- **A presented failure completes rather than cancelling.** `cancelRequest(withError:)` is reserved
  for a genuine user cancellation (R11's reasoning, extended): we have already shown the error, and
  returning one as well invites Finder to draw a second alert over our sheet (Q10).
