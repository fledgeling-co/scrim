# plan-SCR-0011 — Google Docs, Sheets and Slides

**Spec:** `docs/specs/spec-SCR-0011.md` (all eight questions decided 2026-08-15;
`docs/reviews/review-SCR-0011.md` carries the reasoning) · **Surface:** macos
**Mocks:** `finder-workspace-doc.html`, `settings-workspace-docs.html`, `finder-context-menu.html`
**Depends on:** SCR-0001 (rows), SCR-0005 (field mask, `DriveListing`, item mapping), SCR-0006
(`WorkspaceContentProviding`, `StagingLocation`), SCR-0010 (the menu surface and the FileProviderUI
extension), SCR-0007 (only if the user points the save panel back into the domain)

## Shape

This feature's whole job is to make a thing that is **not** a file behave itself inside an API that
assumes every item is one — and the framework has no vocabulary for "not a file". There is no
disabled menu item, no read-only error on `modifyItem`, no nil `Progress`. So **every refusal has to
be spelled as a success**, and in all four cases the affirmative-looking alternative is destructive:

| The refusal | How it is spelled | What the plausible alternative does |
|---|---|---|
| Don't write my contents | `modifyItem` **succeeds** with `shouldFetchContent == YES` | `excludedFromSync` downloads the item then issues `deleteItem` — it deletes the Doc from Drive (`NSFileProviderError.h` 138–143). `notAuthenticated` is −1000, "credentials cannot be verified", and backs the **whole domain** off until it is next signalled; FileProviderUI reads the same code as its sign-in cue. `cannotSynchronize` bricks the item until the next disk change |
| Don't draw a download pie | completion handler called **before** `fetchContents` returns, plus an already-finished `Progress` | returning nil is not expressible — `- (NSProgress *)fetchContentsForItemWithIdentifier:` has no `_Nullable` (`NSFileProviderReplicatedExtension.h` 412) |
| Don't offer Export Copy where it cannot work | a stored boolean the static predicate reads | there is no way to ask Drive at menu time; an activation rule is an `NSPredicate` in `Info.plist` |
| Don't start an export Drive will cut | a streamed byte guard at 10,000,000 | Google documents no error reason for the cap; `handle-errors` (2026-07-22) does not list `exportSizeLimitExceeded` |

Because each refusal's wrong neighbour costs a user their document or their domain, the plan puts
every one of them in a **pure function in `AppCore`** with its own table test, and leaves the
extension and the FileProviderUI controller as adapters that cannot make the choice themselves.

The second tension is smaller and shapes the file list: **three processes touch this feature and only
one of them can run under `swift test`.** The File Provider extension shapes the item and answers
`fetchContents`; the FileProviderUI extension (SCR-0010's target) presents the sheet and the save
panel; the host app calls `about.get`. Every decision any of them makes lives in `AppCore/Workspace/`
so the gate sees it; the sheet is an `AppUI` view for the same reason views live there at all.

### One header claim the spec's review got wrong

`review-SCR-0011.md` finding 4 says the finished `Progress` should be
`totalUnitCount == completedUnitCount`, "**both 0**". Measured on this machine, Swift 6.3.x,
2026-08-15: `Progress(totalUnitCount: 0)` reports `isFinished == false` and
`fractionCompleted == 0.0`. A 0/0 progress therefore satisfies the equality the spec writes while
being an *unfinished, 0%* progress — the exact object a progress-reading UI would draw a pie from.
**Use 1/1**, and assert `isFinished`, never the equality. The spec's clause 9 body says only
"`totalUnitCount == completedUnitCount`" and is not wrong; the review's parenthetical is.

Everything else the spec rests on was re-read from
`$(xcrun --show-sdk-path)/…/FileProvider.framework/Headers` and holds: the 128-byte version cap
(`NSFileProviderItem.h` 85), `contentVersion` invalidating the thumbnail cache (90–98),
`symlinkTargetPath` scoped to `public.symlink` (564–571), capabilities controlling "the list of
actions that the UI will allow" (380–387), `AllowsWriting` as the write gate (138–139), the
`modifyItem` error taxonomy and its back-off sentence, and `shouldFetchContent` as the documented way
to say "what is on disk is not what I have" (610–615).

## Files

**Add — `Sources/AppCore/Workspace/`**

| File | Holds |
|---|---|
| `WorkspaceKind.swift` | clause 1 and clause 4 as one total function: Drive `mimeType` → `.document/.spreadsheet/.presentation/.drawing/.other` or `nil` for folder, shortcut and every binary type; the extension (`.gdoc`/`.gsheet`/`.gslides`/`.gdraw`/`.glink`) and the Kind string hang off the case. **The only place a `vnd.google-apps.*` string is interpreted** |
| `WorkspaceStub.swift` | clause 3's bytes: UTF-8 JSON, `url` + `doc_id` only, fixed key order so the same item yields the same bytes on every run. Its byte length is clause 8's `documentSize` |
| `WorkspaceItemVersion.swift` | clause 10's fixed-width digest — SHA-256 over (stub bytes ‖ `thumbnailVersion`), truncated to 32 — and clause 11's `metadataVersion` from Drive `version` + `modifiedTime`. The only constructor of Workspace version data, mirroring `SyncAnchor`'s rule |
| `WorkspaceItemShape.swift` | clause 12's two gates in one place: `capabilities` = Reading ∪ Renaming ∪ Reparenting ∪ Trashing ∪ Deleting (no `AllowsWriting`, therefore no `AllowsAddingSubItems`); `fileSystemFlags` = `.userReadable` ∪ `.pathExtensionHidden`, **no `.userWritable`**; the `app.scrim.canExport` `userInfo` entry |
| `WorkspaceWriteRejection.swift` | the `modifyItem` disposition: given `changedFields` containing `.contents`, return (current item, empty `stillPendingFields`, `shouldFetchContent = true`, no error) and a marker that no Drive request may be issued. Separate file because it is the one that deletes a user's Google Doc if it grows an error return |
| `WorkspaceStubProvider.swift` | conforms to `WorkspaceContentProviding` (**protocol and file owned by SCR-0006**, plan-SCR-0006 "Files"). Writes the stub through SCR-0006's `StagingLocation`, calls the completion handler before returning, returns a 1/1 `Progress` |
| `ExportFormatCatalog.swift` | the `about.get` `exportFormats` set → per-MIME target list; clause 17's family → extension resolution (Office → `.docx`/`.xlsx`/`.pptx`, Markdown → documents only) with the PDF fallback; the inline lossy labels; and the `canExport` boolean the predicate reads |
| `ExportSizeGuard.swift` | the 10,000,000-byte streamed ceiling, the partial-file delete, and the 403-`exportSizeLimitExceeded` mapper — one outcome type, deliberately **not** SCR-0006's transfer-error type, so the generic path cannot be reached for this case |
| `ExportSession.swift` | streams `files.export` to a destination URL, never buffering; sets `NSURLIsUserImmutableKey` on success; on any abort removes the partial file before reporting |
| `ShortcutResolver.swift` | clause 22: `files.get` on `shortcutDetails.targetId`, the cache read/write, the three invalidation triggers (shortcut delta, target delta, 24 h), and the clause 23/24 branch — in-domain ⇒ `contentType = UTTypeSymbolicLink` **and** `symlinkTargetPath`; out-of-domain/403/404 ⇒ `.glink` stub |

**Add — `Sources/AppUI/Workspace/`:** `WorkspaceDocsSettingsView.swift` (clause 25's pane — "In
Finder, show them as" as static explanatory text, the export-format family picker, the 10 MB
explanation) and `ExportCopyAccessoryView.swift` (the format picker used as the `NSSavePanel`
accessory, plus the snapshot sentence from clause 21). Views live in `AppUI` so `swift build`
compiles them; SCR-0010's `FPUIActionExtensionViewController` subclass hosts this one.

**Consumed, not declared.** `WorkspaceContentProviding` and `StagingLocation` are SCR-0006's;
`DriveListing`, `DriveClient`, `ItemMapping`, `ItemIdentifier` and the field mask are SCR-0005's;
`BrowserOpening` (clause 6's host-app open) is SCR-0002's, already shipped in
`Sources/AppCore/Auth/BrowserOpening.swift`; `ExtensionStore` / `HostStore` / `ContentComparison` are
SCR-0001's; the FileProviderUI extension target, the action declarations and `app.scrim.*` are
SCR-0010's. This plan **extends** `DriveListing` (owned by SCR-0005) with `about.get` and a streaming
`files.export`, and extends `ItemMapping` (SCR-0005) with the Workspace branch — it does not restate
either.

**Change**

| File | Change |
|---|---|
| `Sources/AppCore/Drive/DriveListing.swift` (SCR-0005) | `about.get?fields=exportFormats`; `files.export` as a streaming call; `X-Goog-Drive-Resource-Keys` already applied centrally there, now fed from the item row |
| `Sources/AppCore/Enumeration/ItemMapping.swift` (SCR-0005) | the Workspace branch — kind, stub, versions, shape — delegating to the files above |
| SCR-0001 schema | `export_formats` (account-scoped MIME set), `shortcut_resolutions` keyed `(domain_id, shortcut_file_id)` holding target id, resolved MIME, resolved `webViewLink`, `target_resource_key`, resolved-at, and **`web_view_link` on `items`** (also SCR-0010 R9). `resource_key` is already booked by plan-SCR-0005's prerequisite 3; `is_workspace_doc` and `is_shortcut` already exist (SCR-0001 R5) so clause 2 needs no new flag |
| `apps/macos/Signing/Info-App.plist` | five `UTImportedTypeDeclarations`, `public.data`-conforming, with the localised Kind descriptions. **Imported, never exported**, and no forced LaunchServices ordering (clause 5, Q7) |
| `Sources/AppUI/Resources/Localizable.xcstrings` | the settings, sheet and save-panel copy, plus the action name |
| `design/mocks/html/finder-workspace-doc.html` | two copy revisions the decisions force: "Saves a copy beside the original" becomes the Downloads/save-panel wording (Q3), and "This one is 1.4 MB" becomes Drive's size, labelled as Drive's size and not as the export payload |
| `docs/MARKETING-FEATURES.md` | the "Google Docs that don't lie" row leaves `spec'd (SCR-0011)` only when this merges |

## Order

1. **`WorkspaceKind` first.** Every other file in the feature branches on its answer, and it is the
   only decision here that is irreversible in the user's Finder: an item classified wrong gets the
   wrong extension, the wrong Kind, and either a stub where bytes belong or a download attempt on a
   thing with no bytes. Its two exclusions (folder, shortcut) are also what keep the binary fetch
   path and the shortcut path out of this feature entirely.
2. `WorkspaceStub`, then `WorkspaceItemVersion` **with the 128-byte assertion** — before anything can
   mint an oversized version the header documents no recovery from.
3. `WorkspaceItemShape` and `WorkspaceWriteRejection` — the two gates and the restore, together,
   because gate (a) is what makes the rejection the rare Terminal path instead of the common one.
4. `WorkspaceStubProvider` against SCR-0006's seam.
5. `ExportFormatCatalog` — before any export UI, because the predicate input is a stored boolean and
   the sheet's contents are derived from the same set.
6. `ExportSizeGuard`, then `ExportSession`.
7. `ShortcutResolver` and the cache.
8. UTI declarations, the settings pane, the sheet and the save-panel accessory.
9. The copy lint over the string catalogue and the `Info.plist` scan.

## Tests (`Tests/AppCoreTests/Workspace/`, `Tests/AppUITests/Workspace/`)

- **Version digest** (AC: `contentVersion` stable across a `modifiedTime`/`version`-only delta).
  Assert byte-identity across that delta, that it **differs** when `thumbnailVersion` moves, and that
  the component is ≤ 128 bytes for a `webViewLink` 4 KB long. Stability alone passes on an
  implementation that returns a constant — which would freeze every Doc's preview forever, the exact
  defect clause 10's `thumbnailVersion` addition exists to prevent.
- **`fetchContents`** (AC: zero HTTP, completion before return, finished `Progress`). Record the
  outbound request count against SCR-0005's recording client; capture a flag set inside the
  completion handler and assert it is already true at the point the method returns; assert
  `progress.isFinished == true`. Asserting `totalUnitCount == completedUnitCount` instead passes on
  a 0/0 progress, which measures as unfinished.
- **Write rejection** (AC: a `.contents` write produces no Drive request and no conflict copy).
  Assert all five together: success, `shouldFetchContent == true`, `stillPendingFields` empty, zero
  Drive requests, zero conflict rows — **and** that no `NSError` is returned at all. A test asserting
  only "no conflict copy" passes on an implementation returning `excludedFromSync`, which deletes the
  document from Drive.
- **Capabilities and flags** with a positive control: Reading, Renaming, Reparenting, Trashing and
  Deleting are each present *and* `AllowsWriting` is absent; `.pathExtensionHidden` present and
  `.userWritable` absent. Without the positive half, an all-zero bitmask passes.
- **`canExport`** (AC: absent from the menu when the key is false). False for a MIME type with no
  `exportFormats` row — including `vnd.google-apps.video`, which `files.export` rejects with
  `fileNotExportable` and which clause 1 otherwise makes Workspace-native. No special case is
  written for Vids; the empty row is the mechanism, and this test is what proves it.
- **Export ceiling** (AC: one byte over leaves no file and returns the specific message). Three
  cases, and the third is the one that matters: a stream one byte past 10,000,000; a 403 whose
  `reason` is `exportSizeLimitExceeded`; and a 500. The first two return the 10 MB outcome, the third
  returns the transfer error. Without the 500 case a mapper that returns the 10 MB message for
  everything passes.
- **Export streaming** as a source scan — no `Data(contentsOf:)`, no accumulating buffer on this path
  — with a positive control that the scan found `ExportSession.swift` at all. Same shape and same
  reason as SCR-0006's memory test; a byte-count assertion passes on an implementation that buffers.
- **Export destination** (AC, replacing the withdrawn same-folder one). A 1.4 MB `.docx` left at the
  panel default lands in the injected Downloads directory, has `NSURLIsUserImmutableKey` set, and
  issues **zero** `files.create`/`files.update`. A second case pointing the panel at a folder inside
  the domain issues exactly one SCR-0007 `createItem`.
- **Shortcut staleness** (AC: stale `application/pdf` in the store, live `…document` from
  `files.get`, presents as a Google Doc). Fixture seeds the store row directly — Drive cannot mutate
  a file's MIME in place.
- **Shortcut cache**, which the review flagged as having no covering AC and the spec's Risks call the
  load-bearing part: a warm cache issues zero `files.get` on a second enumeration; a `changes.list`
  delta naming the shortcut issues exactly one; a delta naming the **target** issues exactly one; a
  resolution older than 24 h issues one; and the cache survives a store reopen. Without the last, an
  implementation that re-resolves on every launch passes the freshness tests.
- **Symlink shape** (clause 23): an in-domain resolution sets `symlinkTargetPath` **and**
  `contentType == UTTypeSymbolicLink`. Asserting the path alone passes on an item that produces no
  symlink, because the header scopes the field to that content type.
- **`.glink` fallback**: a 404 on the target presents the shortcut's own `webViewLink` and never a
  symlink.
- **Resource keys** (clause 18/22): every `files.get` and `files.export` this feature issues carries
  `X-Goog-Drive-Resource-Keys` as `fileId/resourceKey` when the row has one, and **omits the header
  entirely** when it does not — never `fileId/`. A shortcut resolution sends
  `targetId/targetResourceKey`. This is the failure that hides: `webViewLink` embeds the key, so
  open-in-browser keeps working while export and resolution fail.
- **Copy lint** (AC: no string promises a local copy) over the named file set — the String Catalog,
  the `Info.plist` action names and UTI descriptions, the settings and sheet copy — with "download",
  "available offline", "edit locally" denied and **"Keep Offline" explicitly allowed**. Positive
  control that the lint parsed the catalogue at all, per `docs/TESTING.md`'s note that SwiftPM ships
  `.xcstrings` uncompiled.
- **UTI declarations**: `Info-App.plist` carries the five types under `UTImportedTypeDeclarations`
  and none under `UTExportedTypeDeclarations`. The review noted nothing greps this today.

## Boundaries stubbed, and why

| Boundary | Seam | What stays unverified until a device |
|---|---|---|
| Drive HTTP (`about.get`, `files.export`) | SCR-0005's `DriveListing` | whether Drive ever actually sends `exportSizeLimitExceeded` — it is field-observed, not documented, so the byte guard is the detector and the mapper is the bonus |
| `temporaryDirectoryURL()` | SCR-0006's injected directory | that a stub staged there is accepted; and that SCR-0006's `fetch-*.partial` sweeper covers our staged file — which is why this plan uses `StagingLocation` rather than its own naming |
| Finder's Kind column and hidden extension | — | that an *imported* UTI's description renders as "Google Doc"; nothing in the headers or corpus establishes it |
| LaunchServices with Drive-for-desktop installed | — | clause 5's whole mitigation. A machine with both clients is the only place "the user's existing association wins" can be observed |
| `NSSavePanel` presented from a FileProviderUI extension | a save-destination closure | that a save panel presents at all from that host, and that the accessory view appears. If it does not, the sheet becomes a directory-less format picker writing to Downloads |
| Whether a Terminal write reaches `modifyItem` once `AllowsWriting` is dropped | — | device. The tests assert what we return *given* the call; they cannot prove the call arrives |
| `NSURLIsUserImmutableKey` shown as locked in Finder | — | device |
| Predicate evaluation against `userInfo` | SCR-0010's action surface | a registered domain; we can assert the key's value, not that the menu reads it |

## Carried decisions

Q3 (Downloads via `NSSavePanel`, not the source folder — so SCR-0007 leaves this feature's critical
path), Q8 (10,000,000 bytes), Q6 (no `email`, no `resource_key` in the stub body) and Q7 (imported
UTIs, no forced association) are settled in the spec and are not reopened. Two contradictions the
spec still carries are resolved here rather than silently:

- **Keep Offline on a Workspace-only selection.** Clause 13's body says the action **is** shown and
  routes to SCR-0010 R11's explanation; the spec's own acceptance criterion still says the predicate
  "evaluates false for every Workspace-native item", which is the abandoned direction, and
  `review-SCR-0011.md` finding 1 argued for that abandoned direction. SCR-0010 R10 says its rule
  "**overrides** SCR-0011", and clause 13 was rewritten to follow it and states why. **Clause 13
  wins; that AC is a leftover.** This plan builds the shown-and-explained path, contributes no
  predicate of its own (SCR-0010 owns it), and the mixed-selection behaviour — pin the blobs, name
  the skipped Docs — is the only part this feature computes.
- **The finished `Progress`.** 1/1, not the review's 0/0, on the measurement recorded under Shape.

Three cross-spec edits are prerequisites, not preferences: **SCR-0010 R6 and SCR-0009** must admit
`app.scrim.canExport` as the eighth `userInfo` key before the predicate can be written; **SCR-0001**
must carry `export_formats`, `shortcut_resolutions` and `web_view_link`; **SCR-0006**'s Context
paragraph still says Workspace `contentVersion` is `version + modifiedTime`, which clause 10 now
contradicts. If any is unapplied when this item starts, apply it first — each is a live disagreement
between shipped specs, and building over one produces code that satisfies this plan and violates
another.

`about.get` runs once per account per session, so `canExport` is published onto items at enumeration
and a change in the account's export set is only reflected on the next enumeration. That is accepted:
Drive's export matrix changes on Google's release cadence, not the user's.
