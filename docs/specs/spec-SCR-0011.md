# spec-SCR-0011 — Google Docs, Sheets and Slides

**Status:** In Review — built 2026-08-15 · **Surface:** macos · **Pipeline:** native / logic-only · **Priority:** P1
**Brief:** `docs/features-to-triage/consumed/SCR-workspace-docs.md` · **Mocks:** `design/mocks/html/finder-workspace-doc.html`, `settings-workspace-docs.html`, `finder-context-menu.html` (Google Doc specimen)

## Summary

Workspace-native Drive objects (`application/vnd.google-apps.*`) are represented in the Scrim domain as
small web-shortcut stubs that open the document in the browser, never as editable local blobs. They are
excluded from the version, conflict and offline-pinning machinery entirely. A separate, explicit
**Export Copy…** action produces a read-only converted copy in a user-chosen format, guarded against
Drive's 10 MB export ceiling. Drive shortcuts (`vnd.google-apps.shortcut`) resolve to their target.

## Context & evidence

- `docs/deep-research/claude-local.md` §2.4: Docs Editors files carry no `md5Checksum` ("only applicable
  to files with binary content"), no `sha256Checksum` ("excluded for Docs Editors or shortcut files") and
  no `headRevisionId`. Its strategy table rates the web shortcut **"Recommended default… matches Google
  Drive for desktop's own behaviour; zero conflict surface"**, and the export snapshot "Offline-read only;
  must be marked read-only or users will lose edits". `files.export` is **"limited to 10 MB"**.
- `claude-local.md` §2.4 export-target matrix (verbatim from Google's `ref-export-formats`): Docs →
  `.docx`, `.odt`, `.rtf`, `.pdf`, `.txt`, zipped HTML, `.epub`, `.md`; Sheets → `.xlsx`, `.ods`, `.pdf`,
  zipped HTML, `.csv` **(first sheet only)**, `.tsv` (first sheet only); Slides → `.pptx`, `.odp`, `.pdf`,
  `.txt`, `.jpg`/`.png`/`.svg` **(first slide only)**. Per-user availability comes from `about.get` with
  `fields=exportFormats`.
- `claude-local.md` §2.4 on shortcuts: `shortcutDetails.targetId` is settable only at create time and
  `targetMimeType` is "a snapshot at creation", so a shortcut's target type can go stale. Map to
  `symlinkTargetPath` where the target is in-domain.
- `docs/deep-research/openai-gpt56.md` §1.8: Workspace docs get a "`.webloc`-like read-only link or a
  dedicated URL shortcut item"; pin stores link metadata, not document bytes. Use `webViewLink` for open,
  `exportLinks`/`files.export` only after the user chooses a format. Partial downloads are not supported
  for exported Workspace documents. Recommended actions: **Open in Google Drive**, **Copy Google Drive
  Link**, **Export Copy…** — and explicitly *not* "Keep Downloaded".
- `docs/deep-research/SYNTHESIS.md`: all five backends agree Workspace docs ship as web shortcuts with a
  separate read-only export. Also: a File Provider custom action **with no predicate never appears**;
  download costs 200 quota units against 325,000 units/min/user; the extension must stream to disk and
  never buffer file bodies, because no documented memory limit exists.
- `DESIGN.md`: the interface must never imply "that a Google Doc is a file you can edit offline"; copy is
  about Drive and this Mac, not the sync engine; per-row transfer state is always mono.

## Requirements

**Classification**

1. An item is *Workspace-native* when its Drive `mimeType` matches `application/vnd.google-apps.*` and is
   neither `…folder` nor `…shortcut`. Folders remain folders; shortcuts are handled by clauses 22–24.
2. Classification is derived from `mimeType` on every enumeration and change record, and is recorded in
   the shared store (SCR-0001) so the extension does not re-derive it per `fetchContents`.

**Finder representation**

3. A Workspace-native item is enumerated as a regular file whose content is a stub: UTF-8 JSON whose only
   required key is `url`, the Drive `webViewLink`. `doc_id` (the Drive `fileId`) is also written.
   `resource_key` and `email` are **deferred to Open question 6** and are not written until that question is
   settled — no source in the corpus establishes either key, and `email` would place an account identifier
   into a file body that is itself uploaded to Drive.
   The corpus supports only "a small JSON/plist stub containing `webViewLink`" (`claude-local.md` §2.4);
   the exact key names Google Drive for desktop uses are **not** documented there, so this spec does not
   claim byte-compatibility with it (see Open question 6).
4. Stub filename extension is `.gdoc` (document), `.gsheet` (spreadsheet), `.gslides` (presentation),
   `.gdraw` (drawing), `.glink` (every other `vnd.google-apps.*` type, including script, form, site, map
   and jam). This mapping is Scrim's own; it deliberately does not attempt to reproduce Google Drive for
   desktop's full extension set, which is undocumented in the corpus.
5. The host app declares one UTI per extension in clause 4, conforming to `public.data`, with a localised
   description matching the Finder Kind column in `finder-workspace-doc.html` ("Google Doc", "Google Sheet",
   "Google Slides"). Each is declared as an **imported** type (`UTImportedTypeDeclarations`), not an
   exported one — Scrim does not own the `.gdoc` family. Scrim requests handler association for these types
   but does **not** force itself to the front of LaunchServices; where Google Drive for desktop is present
   and already claims them, the user's existing association wins. See Risk "LaunchServices contention" and
   Open question 7.
6. Opening a stub launches the default browser at the stub's `url`. The host app performs the open; the
   extension never launches a browser.
7. The item reports `fileSystemFlags` with `.pathExtensionHidden` set, so Finder shows "Quarterly plan"
   rather than "Quarterly plan.gdoc".
8. `documentSize` is the byte length of the generated stub. Workspace-native items are excluded from the
   offline pre-flight size total (SCR-0015/0016) and reported separately as a count, never as bytes.
9. `fetchContents` for a Workspace-native item **is the `WorkspaceContentProviding` implementation
   SCR-0006 clause 15 reserves** — that seam was named there and never claimed here, so its AC12 had
   no implementer. It is satisfied entirely from stored metadata, issues no network request, stages a
   regular file in the directory returned by `temporaryDirectoryURL()` (a *suitable* location on the
   user-visible volume, per the header — not a normative anchor), calls the completion handler
   **before the method returns**, and returns a **finished** `Progress`
   (`totalUnitCount == completedUnitCount`).

   **Returning no `Progress` is not possible and an earlier draft required it.** The signature is
   `- (NSProgress *)fetchContentsForItemWithIdentifier:…` with no `_Nullable`, so the Swift return
   type is non-optional; the criterion asserting "returns no `Progress` object" could never have
   passed. What actually suppresses Finder's download indicator is the completion handler having
   already been called before the method returns, together with a progress that is already finished —
   the pie is a side effect of an *open* fetch, not of the object's existence. A non-nil `Progress`
   is also what the header attaches the cancellation contract to.
10. `contentVersion` for a Workspace-native item is a **fixed-width digest** — SHA-256 truncated to
    32 bytes, or equivalent — over the exact stub bytes clause 3 writes, **plus `thumbnailVersion`**.
    It changes when and only when those inputs change.

    **Fixed-width is a hard requirement, not a style choice.** `NSFileProviderItemVersion` states
    that "components are limited to 128 bytes in size", and a `webViewLink` carrying a resource key
    is frequently past 128 bytes of UTF-8 on its own — so concatenating `url` + `doc_id` as the
    version data, as an earlier draft implied, produces an oversized component for which the header
    documents no recovery behaviour. The version must never be the raw stub or the raw `webViewLink`.

    `modifiedTime` and Drive `version` stay excluded, which is what this clause was written to
    prevent: they move on every server-side change and would invalidate every local stub. But
    `thumbnailVersion` **is** included (added 2026-08-15 after SCR-0012's review), because without it
    a Doc's `contentVersion` never moves when the document is edited in the browser — and the
    system's thumbnail cache invalidates on `contentVersion` alone, so macOS would hold the *first*
    preview of every Google Doc forever and never ask for another, even while our own cache held the
    correct new bytes. Including it moves `contentVersion` exactly when the preview goes stale, and
    the `fetchContents` that follows is clause 9: the local stub, no network, no progress pie.
11. `metadataVersion` is derived from Drive `version` plus `modifiedTime`.
12. Workspace-native items never enter the conflict path (SCR-0017). The prevention is **two gates
    then a restore, never an auth error**:

    a. `capabilities` include `AllowsReading`, `AllowsRenaming`, `AllowsReparenting`,
       `AllowsTrashing` and `AllowsDeleting`, and **omit `AllowsWriting`** (and therefore
       `AllowsAddingSubItems`). Capabilities "control the list of actions that the UI will allow"
       (`NSFileProviderItem.h`), so this is what actually stops the write.
    b. `fileSystemFlags` omit `.userWritable` — the POSIX bit, and on its own only that. An earlier
       draft relied on it alone, which left the "a write nonetheless reaches the extension" path as
       the *common* path rather than the Terminal edge case the clause is written for.

    If a `.contents` write still arrives, `modifyItem` completes **successfully** with the current
    stub item, `stillPendingFields` empty and **`shouldFetchContent == YES`**, issues no Drive
    request, and creates no conflict copy. The `fetchContents` that follows (clause 9) restores the
    stub over the edit. This is the header's own mechanism for "what is on disk is not what I have".

    **It returns none of `notAuthenticated`, `cannotSynchronize`, `excludedFromSync` or
    `noSuchItem`.** An earlier draft specified a "`notAuthenticated`-class rejection": that code is
    `-1000`, "The user credentials cannot be verified", and reporting it on `modifyItem` makes the
    system present an error and **back off the whole domain until it is next signalled** — so one
    TextEdit save on a Google Doc would tell a signed-in user they are signed out and stall every
    other modification in the domain. FileProviderUI reads the same code as the cue to show a sign-in
    sheet. `excludedFromSync` deletes the document outright, and `cannotSynchronize` marks the item
    permanently broken until the next disk change. There is no "write not allowed" terminal error in
    the `modifyItem` taxonomy; the success-plus-`shouldFetchContent` path is the answer.

    Rename and move of a stub are *not* content writes and are handled normally by SCR-0007; trashing
    a stub trashes the Drive document.

**Offline**

13. **Keep Offline never downloads a Workspace-native item — but it is still offered, so the product
    can say why.** The rule is a `SUBQUERY(fileproviderItems, …).@count > 0` predicate
    (`claude-local.md` §3.3), so on a *mixed* selection the action appears and, when invoked, applies
    only to the non-Workspace members and names the skipped items.

    **On a selection of only Workspace-native items the action is still shown**, and invoking it
    issues zero `fetchContents` and ends in `completeRequest()` after presenting SCR-0010 R11's
    explanation ("A Google Doc has no file to download"). An earlier draft had the predicate match
    nothing so the action vanished, which directly contradicted SCR-0010 R10/R11 — the two could not
    both be built. This spec now follows SCR-0010.

    The reason for that direction: `DESIGN.md` forbids the interface from implying a Google Doc is a
    file you can edit offline, and a menu item that silently disappears teaches the user nothing
    about why, whereas naming the reason at the moment they ask for it is the house voice
    ("Say what the system did and what it means"). SCR-0010 R11 owns the sheet; this clause owns the
    predicate that lets it run.
14. The reason is discoverable without invoking anything: the Settings → Google Docs pane
    (`settings-workspace-docs.html`) states it. The `finder-context-menu.html` mock shows **Keep Offline
    greyed out** on a Doc *and* **Export Copy…** as a separate row below it; the framework offers presence,
    not a disabled state, so the shipped menu omits Keep Offline where the mock greys it. That is a known
    mock-vs-build divergence, owned by Open question 2 and SCR-0010, not a fidelity defect.
15. Marking a *folder* offline does not download any Workspace-native descendant; the pre-flight and the
    completion report state how many were skipped and why.

**Export Copy**

16. The Finder custom action **Export Copy…** appears on a Workspace-native item only when Drive reports at
    least one export target for its MIME type. Because a File Provider activation rule is a static
    `NSPredicate` in `Info.plist` and cannot call an API at menu time (`claude-local.md` §3.3), the
    exportability is resolved *ahead* of the menu: the host app calls `about.get` with
    `fields=exportFormats` once per account per session, stores the resulting MIME-type set in the shared
    store (SCR-0001), and each Workspace-native item carries a boolean `userInfo` key
    (**`app.scrim.canExport`** — SCR-0010's `app.scrim.*` namespace, which its A5 predicate-quoting
    rule requires; an earlier draft used `scrim.fledgeling.app.canExport`, in a namespace no predicate there
    can quote) that the activation predicate tests. The key is now declared in SCR-0010 R6's
    dictionary rather than slipped in under a different prefix — R6 has been reopened from a closed
    set to this spec's predicate dictionary, so adding it is legitimate.

    **The export sheet is presented by the FileProviderUI extension, not by the host app.** SCR-0010
    R16 declares Export Copy there and R5 makes the declaring target the receiver; the system
    instantiates `FPUIActionExtensionViewController` and calls `prepare(forAction:itemIdentifiers:)`.
    "The action signals the host app, which presents the sheet" is not a File Provider action path at
    all — the host is not a possible receiver — so an earlier draft's mechanism could not have been
    built.
17. The sheet defaults to the Settings → Google Docs export format and lists only targets Drive reports for
    that MIME type. The Settings control is a *family* (Microsoft Office / OpenDocument / PDF / Markdown —
    `settings-workspace-docs.html`), not an extension, so the sheet resolves family → extension per MIME
    type (Office → `.docx`/`.xlsx`/`.pptx`; Markdown → `.md`, documents only) and falls back to PDF where
    the family has no member for that type. Lossy targets are labelled inline — Sheets `.csv`/`.tsv` as
    first sheet only, Slides image targets as first slide only (`claude-local.md` §2.4).
    The `finder-workspace-doc.html` mock shows four targets for a Doc where Drive reports eight; the mock
    is a curated illustration and the shipped sheet lists Drive's full reported set for that MIME type.
18. The export streams `files.export` to disk under a byte ceiling and never buffers the body
    (`SYNTHESIS.md`). Exceeding the ceiling — or receiving Drive's own size-limit rejection — aborts the
    export, deletes the partial file, and reports: the document exceeds Google's 10 MB export limit, the
    browser link still works. The generic transfer-error path must not be used for this case.
    Google's wording is "limited to 10 MB" (`claude-local.md` §2.4) and does not say whether that is
    10,000,000 or 10,485,760 bytes. The ceiling constant is therefore **Open question 8**; until it is
    settled empirically the guard uses the conservative 10,000,000 bytes, and no acceptance criterion may
    depend on behaviour between the two values.

    **Every `files.export` and `files.get` on this path sends `X-Goog-Drive-Resource-Keys`.** Google's
    resource-keys documentation states that a user holding only link-based access (`type=anyone` or
    `type=domain`) "might require a resource key", supplied as `fileId/resourceKey`. Without the
    header a link-shared Doc simply fails to export. This is easy to miss because `webViewLink`
    embeds the key, so clause 6's open-in-browser path keeps working while export does not — the two
    fail independently. A missing key is omitted, never synthesised.
19. **Provisional on Open question 3.** The exported copy is written into the source document's own folder
    in the Scrim domain as `<document name>.<ext>`; a name collision appends ` 2`, ` 3`. In a replicated
    domain that makes it a real Drive upload, and the sheet says so plainly. If Open question 3 resolves to
    Downloads instead, this clause and clauses 20 and the corresponding acceptance criteria are replaced,
    and the upload dependency on SCR-0007 disappears. Do not begin the plan for this block until it is
    answered.
20. The exported item reports `fileSystemFlags` without `.userWritable`, and the export provenance is
    persisted so the flag survives a restart and a re-enumeration. This is a Finder-level read-only marking
    only; it does not change Drive permissions, and a user who deliberately restores write permission is
    not prevented from editing the copy.
21. The sheet states that the copy is a snapshot and that editing it does not change the document in Drive
    (`finder-workspace-doc.html`).

**Drive shortcuts**

22. A `vnd.google-apps.shortcut` item is resolved by a `files.get` on `shortcutDetails.targetId`;
    `shortcutDetails.targetMimeType` is treated as a stale create-time snapshot and never trusted for
    representation. The resolution is cached in the shared store and re-issued when the shortcut appears in
    a `changes.list` delta, when its target does, or when the cached resolution is older than 24 hours —
    not once per enumeration. `files.get` costs 5 units against 325,000 units/min/user (`SYNTHESIS.md`), so
    a per-enumeration resolution on a shortcut-heavy Drive is an N+1 the quota budget cannot absorb.

    Shortcut resolution sends the resource key too, as `targetId/targetResourceKey` from
    `shortcutDetails`. Without it a link-shared target 404s and falls through to clause 24's `.glink`
    fallback even though the user can open the same file in a browser.

    **`resourceKey` must be persisted on the item row**, which SCR-0001's `items` table does not
    currently have — the same class of gap as SCR-0004's missing `domainIdentifier`. It is already in
    `files.list`'s default field set, so capturing it costs nothing extra at enumeration; the schema
    column and the field-set change belong to SCR-0001 and SCR-0005.
23. Where the resolved target is in-domain, the shortcut is enumerated with `contentType`
    `UTTypeSymbolicLink` (`public.symlink`) **and** `symlinkTargetPath` set to the target's path in
    the domain. Both halves are required: the header scopes the field to that content type — *"If a
    replicated extension expose an item with the contentType public.symlink (UTTypeSymbolicLink),
    this field should contain the target of the symlink"* — so setting the path on an item of any
    other type is ignored and produces no symlink at all. SCR-0005 clause 7 has the same omission
    where it maps Drive `shortcut` items; this spec owns the representation and that clause should
    follow it.
24. Where the target is out of domain, deleted, or the `files.get` returns 403/404, the shortcut is
    presented as a `.glink` stub opening the target's `webViewLink`, and never as a broken symlink. Where
    no `webViewLink` is obtainable (404 on the target), the stub carries the shortcut's own `webViewLink`.

**Settings**

25. Settings → Google Docs exposes the export-format default from `settings-workspace-docs.html` and the
    10 MB explanation. The "In Finder, show them as" control ships with a **single** stated behaviour —
    "Links that open in your browser" — rendered as static explanatory text rather than as a radio group
    with one live option; the mock's second radio (mirrored export) is not built (see Out of scope). This
    pane is not named in the brief; it is included because `settings-workspace-docs.html` exists and
    clause 14 depends on it for discoverability.

## Acceptance criteria

- A Drive file with `mimeType: application/vnd.google-apps.document` enumerates as one item, filename with
  no visible extension, Kind "Google Doc", size equal to the stub byte length.
- Opening that item opens the default browser at exactly the `url` value in the stub, which is byte-equal
  to the `webViewLink` Drive returned for that `fileId`; no browser is launched from the extension process.
- `fetchContents` on a Workspace-native item records **zero outbound HTTP requests**, invokes the
  completion handler **before `fetchContents` returns**, and returns a `Progress` that is non-nil and
  already finished. The old form asserted it "returns no `Progress` object", which the non-nullable
  signature makes impossible — so a correct implementation failed the criterion and no implementation
  could pass it.
- `contentVersion` for a Workspace-native item is byte-identical before and after a `changes.list` delta
  that alters only `modifiedTime` and `version`; `metadataVersion` differs.
- A write to a stub's contents is rejected with the designated error, produces zero Drive requests and no
  conflict copy. A rename of a stub succeeds and renames the Drive document.
- **Keep Offline is offered on a Workspace-native item and downloads nothing.** The predicate matches
  it (SCR-0010 R10 is `app.scrim.isPinned != YES`, Workspace docs included and explicitly overriding
  this spec's earlier reading), the FileProviderUI controller presents the explanation from
  `settings-workspace-docs.html`, and the invocation produces zero `fetchContents` calls and zero
  download scheduling. **This replaces an earlier criterion asserting the predicate evaluates false
  for every Workspace-native item** — that criterion and clause 13's body said opposite things, and
  clause 13 is the one the product ships: an action that silently vanishes teaches the user nothing,
  where an action that appears and explains itself is the whole point of the row. A
  `vnd.google-apps.shortcut` resolving to a binary blob remains pinnable in the ordinary way.
- Pinning a folder containing 3 Docs and 2 PDFs downloads 2 items and reports 3 skipped.
- Export Copy of a document whose export stream exceeds the clause-18 ceiling by one byte leaves no file on
  disk and returns the specific 10 MB message, not the generic transfer error. (Written against the
  constant clause 18 settles, not against a literal, because Open question 8 is open.)
- Export Copy of a 1.4 MB document with format `.docx` produces `<name>.docx` in the same folder, and the
  item's `fileSystemFlags` omit `.userWritable`. (Provisional on Open question 3 — see clause 19.)
- Export Copy is absent from the menu for an item whose stored `canExport` `userInfo` key is false, and
  that key is false for a MIME type absent from the account's `about.get` `exportFormats` set.
- A shortcut whose *stored* `targetMimeType` in the shared store says `application/pdf` while the live
  `files.get` returns `application/vnd.google-apps.document` is presented as a Google Doc. (The fixture
  seeds the stale snapshot into the store directly; a Drive file's MIME type cannot be mutated in place, so
  the staleness cannot be produced through the API.)
- A shortcut whose `files.get` returns 404 presents as a `.glink` stub, and Finder shows no broken alias.
- A lint over this feature's user-facing string catalogue — the host app's `.strings`/String Catalog
  entries, the `Info.plist` action names and UTI descriptions, and the Settings and export-sheet copy —
  asserts that no string reachable from a Workspace-native item **promises** a local copy: the
  denylist covers "download", "available offline", "edit locally" and equivalents (`DESIGN.md`).

  **The action name "Keep Offline" is explicitly allowed**, because clause 13 now shows that action on
  a Workspace-only selection so SCR-0010 R11 can explain it. A blanket ban on the substring "offline"
  would have made the shipped menu fail its own lint — the earlier draft banned the word rather than
  the promise, which is the distinction that matters here: what must never appear is copy claiming the
  doc *is* available offline or editable locally. The denylist and the file set are named in the plan;
  "no string anywhere in this feature" is not assertable and is not the criterion.

## Schema this feature needs, which SCR-0001 does not have

Named here rather than assumed, because three clauses currently write state with nowhere to put it —
the same gap that produced SCR-0004's missing `domainIdentifier` and SCR-0012's missing
`thumbnailLink`. **These are SCR-0001 schema changes; this spec states what the rows are.**

- **`export_formats`** — account-scoped, holding the MIME-type set from `about.get` (clause 16).
- **A shortcut-resolution cache** keyed `(domain_id, shortcutFileId)`, holding target id, resolved
  MIME type, resolved `webViewLink`, `targetResourceKey`, and a resolved-at timestamp (clause 22).
- **`resourceKey` and `webViewLink` on `items`** (clauses 18 and 22; `webViewLink` is also
  SCR-0010 R9's). Both are in `files.list`'s default field set, so capturing them costs no quota —
  see `docs/plans/plan-SCR-0005.md`, which carries the consolidated field-mask contract.

Export provenance (clause 20) needs **no** column: the decision that the export copy lands outside
the domain (see Decisions) means there is no in-domain item to carry a flag.

**`WorkspaceContentProviding` is this feature's `fetchContents` implementation.** SCR-0006 clause 15
reserves that seam and says "SCR-0011 supplies the real one"; this spec had never named the type, so
SCR-0006's AC12 had no implementer. Clause 9 is that implementation.

## Out of scope

- The mirrored-export mode ("Also keep an exported copy… refreshed when the document changes",
  `settings-workspace-docs.html` second radio). It requires locally-synthesised items with no Drive
  counterpart and a refresh loop; it does not ship in this feature.
- Export + re-import round-tripping. `claude-local.md` §2.4 rates it "not advisable — conversion is lossy".
- The right-click menu's structure, ordering and other actions (SCR-0010); conflict machinery (SCR-0017);
  the shared store schema (SCR-0001); upload mechanics for the exported copy (SCR-0007); recursive offline
  mechanics (SCR-0015).
- Quick Look / thumbnails for Workspace items (SCR-0012), and Spotlight (SCR-0013).

## Assumptions

- The `.gdoc`-family JSON stub is preferable to `.webloc` because it yields the correct Finder Kind;
  `openai-gpt56.md` §1.8 permits either ("`.webloc`-like link or a dedicated URL shortcut item").
  Interoperability with Google Drive for desktop is **not** assumed — the corpus does not document that
  client's stub schema (Open question 6).
- "Beside the original" in the brief means the document's own Drive folder, so an export is a Drive upload
  rather than a local-only artifact — a replicated domain has no local-only items. This is the reading the
  spec builds on and it is the widest single scope step in it, because it pulls in SCR-0007's upload path,
  the 750 GB/day budget and shared-folder write permission. Open question 3 is the check on it, and until
  it is answered clause 19 is provisional.
- "Marked read-only" is implemented as `fileSystemFlags` without `.userWritable`, not as a Drive permission
  change.
- **Drive does populate `size` for Google Workspace editor files.** Google's `files` resource, read
  2026-08-15: *"`size` — Output only. Size in bytes of blobs **and Google Workspace editor files**.
  Won't be populated for files that have no size, like shortcuts and folders."* An earlier assumption
  here said the opposite, on a mis-citation: `claude-local.md` §2.4 applies "only applicable to files
  with binary content" to **`md5Checksum`**, not to `size`.

  The correction does **not** rescue the mock, though — it changes why. Drive's `size` is the
  document's size, **not the `files.export` payload size**, so it still cannot pre-flight the 10 MB
  export cap. The sheet may show Drive's `size` when present, **labelled as Drive's size**, and it
  states the export cap separately. The mock's unlabelled "This one is 1.4 MB" is redrawn to that
  distinction rather than deleted.
- One export per user action is quota-trivial and needs no throttling in this feature. **Note the
  provenance:** `SYNTHESIS.md` documents `download = 200` units but says nothing about how `files.export`
  is charged. That an export is billed as a download is an inference, not a cited fact. The conclusion —
  no throttling needed — holds under any plausible per-call charge at one call per user action, so nothing
  downstream depends on the inference being right.

## Decisions

Both blockers were settled on 2026-08-15 by out-of-family review
(`docs/reviews/review-SCR-0011.md`), which carries the full reasoning for all eight questions.

- **Q3 — where the export copy lands. Decided: outside the domain**, defaulting to the user's
  Downloads folder via an `NSSavePanel` whose accessory is the format picker. Saving *into* the Scrim
  domain stays allowed and simply becomes an ordinary SCR-0007 `createItem`. The sheet's default
  directory is deliberately **not** the source document's folder: the brief's stated reason for this
  whole feature is that presenting an export as the authoritative document causes "misleading edit
  semantics and silent data loss", and same-folder placement is exactly that arrangement. It would
  also drag in SCR-0007, the 750 GB/day upload cap and shared-folder write permission, and fail
  *after* the export had already been paid for.
- **Q8 — is "10 MB" 10,000,000 or 10,485,760? Decided: the local guard is 10,000,000 bytes.** Every
  official Google page says "10 MB", and in Google's API documentation that phrase is decimal unless
  they write MiB. This is the conservative direction: we abort a handful of exports Drive might have
  served, rather than open a stream Drive will cut. Drive's own rejection is authoritative whenever it
  fires first, and the acceptance criteria already forbid depending on the band between the two
  values, so the constant can move later without rewriting a test.

## Open questions — none remain open

Kept as the record of what was asked and why: all eight were decided by the out-of-family review; the two that blocked this spec are written out under **Decisions** above, and the rest are decided with their reasoning in `docs/reviews/review-SCR-0011.md` §Job 2. **Nothing below blocks planning or
implementation.** Where a decision and the text beneath it disagree, the decision wins.

### As originally asked

1. Does `files.export` return a distinguishable error at the 10 MB boundary, or is the streamed byte guard
   the only reliable detector? `claude-local.md` lists this as an unresolved gap.
2. Can a File Provider custom action render as disabled, or is presence the only lever? The mock greys out
   Keep Offline on a Doc; the framework documents predicate-driven presence only. Resolution belongs to
   SCR-0010 and changes clause 14.
3. **Blocking clause 19.** Should the export copy land in the Drive folder (uploaded, against the
   750 GB/day budget and possibly a shared folder the user cannot write to) or outside the domain in
   Downloads? Note the tension the brief itself creates: its "Why" warns that presenting an export as the
   authoritative document causes "misleading edit semantics and silent data loss", and placing the export
   in the same Drive folder as the original is the arrangement most likely to produce exactly that.
4. What share of a real Drive is Workspace-native? It bounds what "offline" can honestly promise
   (`SYNTHESIS.md`: audit a real corpus before promising offline).
5. Does the mirrored-export mode ship at all, and under which feature id?
6. What schema does Google Drive for desktop actually write into a `.gdoc`, and which extensions does it
   use for forms, sites, maps and Apps Script? Nothing in the corpus establishes either. Until this is
   answered from a real installation, clause 3 writes only `url` and `doc_id`, `resource_key`/`email` are
   not written, and no interoperability claim is made in copy or marketing.
7. Should Scrim claim the `.gdoc` family in LaunchServices at all when Google Drive for desktop is
   installed, or defer entirely and open stubs via the host app's own double-click handling? Bears on
   clause 5 and on the LaunchServices risk below.
8. **Blocking the clause-18 constant and its acceptance criterion.** Is Google's "10 MB" export cap
   10,000,000 or 10,485,760 bytes? The spec previously asserted the MiB reading with no source. Measure it.

## Risks

- **LaunchServices contention.** A machine with Google Drive for desktop installed already claims the
  `.gdoc` family; the stub may open the wrong handler or none. Needs a check on a machine with both, and
  the mitigation in clause 5 (imported type, no forced association) is untested.
- **The sheet promises a number the API cannot supply.** Docs Editors files have no `size`, so any
  pre-export size claim is unobtainable — a fidelity trap between mock and implementation.
- **Export into a shared folder can fail on permissions** after the export has already been paid for in
  quota and time; the failure lands at the end of the operation, not the start.
- **Stale `targetMimeType`** makes a shortcut render as the wrong class until the `files.get`; clause 22's
  cache is what makes a mis-resolution persist across restarts, so its invalidation rules are the
  load-bearing part, not the resolution itself.
- **contentVersion basis.** Tying it to `modifiedTime` would cause a refetch storm on active documents;
  tying it to nothing would leave a renamed/relinked document pointing at a stale URL forever.
- **Streaming discipline.** Buffering a near-10 MB export in the extension process risks an unattributable
  crash — no documented macOS memory limit exists for File Provider extensions (`SYNTHESIS.md`).

## Review log

- **2026-08-15 — adversarial spec review, in-family lane (logged downgrade).** The out-of-family reviewer
  (codex `gpt-5.6-sol`) is rate-limited until 2026-08-20, so this spec was reviewed by the same model
  family that wrote it. Findings on internal contradictions, uncited claims and untestable acceptance
  criteria were applied above; the shared-family blind spot — a shared prior about how the File Provider
  and Drive APIs behave — is *not* covered by this pass. Re-run out-of-family before the plan is trusted,
  particularly clauses 5, 12, 16 and 22, where the spec asserts framework behaviour no cited source states.

## Progress — built 2026-08-15

**Status:** In Review · branch `scr-0011-workspace` · gate green
(`pnpm install --frozen-lockfile` + `turbo run typecheck build --force`, 5/5 tasks, 0 cached;
`swift build` + `swift test` → **Executed 666 tests, with 33 tests skipped and 0 failures**,
against a `main` baseline of 613 / 28 / 0. No existing test was removed or weakened; the five extra
skips are this spec's own device lane, added rather than inherited.)

### Where it lives

| Layer | Files |
| --- | --- |
| Classification | `apps/macos/Sources/AppCore/Workspace/WorkspaceKind.swift` — clauses 1 and 4, the only place a `vnd.google-apps.*` string is interpreted |
| The stub | `.../Workspace/WorkspaceStub.swift` (clause 3's bytes, hand-encoded for a fixed key order), `WorkspaceItemVersion.swift` (clause 10) |
| The refusals | `.../Workspace/WorkspaceItemShape.swift` (clause 12's two gates + the `userInfo` key), `WorkspaceWriteRejection.swift` (clause 12's success-shaped rejection), `WorkspaceStubProvider.swift` (clause 9) |
| Export | `.../Workspace/ExportFormatCatalog.swift`, `ExportFormatRefresh.swift`, `ExportSizeGuard.swift`, `ExportSession.swift` |
| Shortcuts | `.../Workspace/ShortcutResolver.swift` (clauses 22–24) |
| Offline | `.../Workspace/OfflineSelectionPlan.swift` (clauses 8, 13, 15) |
| The item | `.../Enumeration/EnumeratedItem.swift`, `.../Enumeration/ItemMapping.swift` |
| Drive | `.../Drive/DriveListing.swift`, `DriveClient.swift`, `DriveFile.swift` — `about.get` and `files.get` |
| Surfaces | `apps/macos/Sources/AppUI/Workspace/` — `WorkspaceDocsCopy.swift`, `WorkspaceCopyLint.swift`, `WorkspaceDocsSettingsView.swift`, `ExportCopyAccessoryView.swift` |
| Bundle | `apps/macos/Signing/Info-App.plist` (five imported UTIs), `Sources/AppUI/Resources/Localizable.xcstrings` |
| Schema | `Sources/SyncStore/WorkspaceModels.swift`, `Migrations.swift` (v3), `StoreReading.swift`, `ExtensionStore.swift`, `AppGroupContainer.swift` |

### Divergences from `docs/plans/plan-SCR-0011.md`, all deliberate

- **`files.export` streams through SCR-0006's `ContentDownloading`, not through `DriveListing`.**
  The plan named `DriveListing` for both new Drive calls. `about.get` is there; the export is not,
  because `DriveListing` returns decoded values from `Data` and clause 18 forbids exactly that — no
  documented memory limit exists for a File Provider extension, so a near-10 MB body held in memory
  is an unattributable crash waiting to happen. The transport that already streams to disk and
  never buffers is the one that carries the export.
- **`export_formats` is written in the extension role, not by the host.** Clause 16 says the host
  calls `about.get` and stores the result. SCR-0001 R4 makes the extension the sole writer of sync
  state and `writeSyncState` enforces it at runtime, so the write lives where it is legal. Nothing
  observable in the clause depends on which process issued the HTTP request; the read is on
  `StoreReading`, so the host still renders the pane and the sheet from the same rows.
- **Clause 11 has no function of its own.** SCR-0005's `metadataVersion` already derives from
  `version + name + parents + trashed` plus the capability subset, and clause 11's two inputs are a
  strict subset. Narrowing it for Workspace items would stop a renamed Doc's new name reaching
  Finder.
- **The export column is `read_at`, not `refreshed_at`.** `CredentialAuditTests` denies any schema
  name containing "refresh" — a column called `refreshed_at` reads as somewhere a refresh *token*
  might live. The gate is worth more than the nicer word.

### Two bugs this work surfaced in shipped code

- **v1's tombstone-trigger loop read the live `StoreLayout.tombstoneGuardedTables`**, so adding a
  table to that list made the *v1* migration try to create a trigger on a table v3 creates. It is
  now a frozen `v1TombstoneGuardedTables` snapshot, exactly like `v1WorkingSetReasons`, and the
  reason is recorded next to it.
- **`upsertShortcutResolution` must not stamp `resolvedAt` with the store's clock.** Every other
  timestamp in `ExtensionStore` is bookkeeping; this one is the input to the 24-hour freshness
  rule the resolver reads, and stamping it with a second clock made the cache permanently stale.

### Acceptance criteria

| AC | State | Where |
| --- | --- | --- |
| One item, no visible extension, Kind "Google Doc", stub-length size | **partial — the Kind column is device-gated** | `WorkspaceItemTests` (name, `.pathExtensionHidden`, `documentSize`, declared identifier) + `WorkspaceDeclarationTests` (the imported declaration and its description); rendering is `WorkspaceDeviceLaneTests` |
| Opening the stub opens `webViewLink`; no browser from the extension | met, structurally | `WorkspaceItemTests` (the stub's `url` is byte-equal to `webViewLink`); the open is SCR-0002's `BrowserOpening` in the host, and no Workspace file imports AppKit or `NSWorkspace` |
| `fetchContents`: zero HTTP, completion before return, finished `Progress` | met | `WorkspaceStubProviderTests` — `isFinished`, never the equality, on the 0/0 measurement recorded in the plan; zero-HTTP asserted structurally |
| `contentVersion` stable across a `modifiedTime`/`version`-only delta | met | `WorkspaceItemTests`, with the two holes closed: it moves on `thumbnailVersion` and on the stub bytes, so a constant does not pass |
| A `.contents` write is refused, no Drive request, no conflict copy | met | `WorkspaceItemTests` — five assertions, including `error == nil`, which is what rules out `excludedFromSync` |
| Keep Offline offered on a Workspace item and downloads nothing | **partial — the menu is SCR-0010's** | `OfflineSelectionTests` (the plan is zero downloads plus something to say) + `WorkspaceDocsCopy.keepOffline*`; predicate evaluation needs a registered domain |
| A folder of 3 Docs and 2 PDFs downloads 2 and reports 3 skipped | met | `OfflineSelectionTests`, verbatim |
| One byte over the ceiling leaves no file and returns the 10 MB message | met | `ExportTests`, plus a well-over case that proves the guard cancels mid-stream and a 500 that proves the mapper is not a constant |
| A 1.4 MB `.docx` lands read-only, with zero uploads | met, **relocated by Q3** | `ExportTests` — the injected Downloads directory, `NSURLIsUserImmutableKey` set, zero Drive writes |
| Export Copy absent when `canExport` is false | met | `ExportTests` — false for `vnd.google-apps.video`, with no special case written for it |
| A stale `targetMimeType` presents as a Google Doc | met | `ShortcutResolutionTests`, seeding the store row directly |
| A 404 target presents as `.glink`, no broken alias | met | `ShortcutResolutionTests` — no `symlinkTargetPath`, not `public.symlink`, the link family's Kind |
| No string promises a local copy | met | `WorkspaceDocsCopyTests` — the lint bans the promise rather than the word, is driven with strings that must fail, and asserts the audited set names every shipped constant |
