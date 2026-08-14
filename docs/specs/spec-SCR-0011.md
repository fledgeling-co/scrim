# spec-SCR-0011 — Google Docs, Sheets and Slides

**Status:** Triaged · **Surface:** macos · **Pipeline:** native / logic-only · **Priority:** P1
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
   neither `…folder` nor `…shortcut`. Folders remain folders; shortcuts are handled by clauses 18–21.
2. Classification is derived from `mimeType` on every enumeration and change record, and is recorded in
   the shared store (SCR-0001) so the extension does not re-derive it per `fetchContents`.

**Finder representation**

3. A Workspace-native item is enumerated as a regular file whose content is a stub: UTF-8 JSON carrying
   `{ url, doc_id, resource_key?, email? }`, where `url` is the Drive `webViewLink` and `doc_id` the Drive
   `fileId`. The format matches Google Drive for desktop's own `.gdoc` stub so the two clients interoperate.
4. Stub filename extension is `.gdoc` (document), `.gsheet` (spreadsheet), `.gslides` (presentation),
   `.gdraw` (drawing), `.gscript` (script), `.glink` (every other `vnd.google-apps.*` type).
5. The host app declares an exported UTI per extension in clause 4, conforming to `public.data`, with a
   localised description matching the Finder Kind column in `finder-workspace-doc.html` ("Google Doc",
   "Google Sheet", "Google Slides"), and registers itself as the handler.
6. Opening a stub launches the default browser at `webViewLink`; where a `resourceKey` is present it is
   included in the opened URL. The host app performs the open; the extension never launches a browser.
7. The item reports `fileSystemFlags` with `.pathExtensionHidden` set, so Finder shows "Quarterly plan"
   rather than "Quarterly plan.gdoc".
8. `documentSize` is the byte length of the generated stub. Workspace-native items are excluded from the
   offline pre-flight size total (SCR-0015/0016) and reported separately as a count, never as bytes.
9. `fetchContents` for a Workspace-native item is satisfied from the stored metadata with no network call,
   returns a file on the same volume as `temporaryDirectoryURL()`, and completes synchronously enough that
   no download progress is shown.

**Versioning and conflict exclusion**

10. `contentVersion` for a Workspace-native item is derived only from the stub-bearing fields
    (`fileId` + `webViewLink` + `resourceKey`). It must not incorporate `modifiedTime` or Drive `version`,
    so editing the document in the browser does not invalidate every local stub.
11. `metadataVersion` is derived from Drive `version` plus `modifiedTime`.
12. Workspace-native items never enter the conflict path (SCR-0017): a local write to a stub is rejected
    rather than uploaded, and no conflict copy is ever created for one.

**Offline**

13. **Keep Offline** must not be invocable on a Workspace-native item, individually or as part of a
    multi-item selection. The custom action's activation predicate excludes them; where a selection mixes
    types, the action applies only to the non-Workspace members and the result names the skipped items.
14. The reason is discoverable without invoking anything: the Settings → Google Docs pane
    (`settings-workspace-docs.html`) states it, and the Finder menu offers **Export Copy…** in the position
    the mock greys out. See Open question 2 — the framework offers presence, not a disabled state.
15. Marking a *folder* offline does not download any Workspace-native descendant; the pre-flight and the
    completion report state how many were skipped and why.

**Export Copy**

16. The Finder custom action **Export Copy…** appears on a Workspace-native item only when Drive reports at
    least one export target for its MIME type (`about.get`, `fields=exportFormats`). The action signals the
    host app, which presents the export sheet; the extension presents no UI.
17. The sheet defaults to the Settings → Google Docs export format, lists only targets Drive reports for
    that MIME type, and labels lossy targets inline — Sheets `.csv`/`.tsv` as first sheet only, Slides
    image targets as first slide only (`claude-local.md` §2.4).
18. The export streams `files.export` to disk with a hard 10,485,760-byte ceiling. Exceeding the ceiling —
    or receiving Drive's own size-limit rejection — aborts the export, deletes the partial file, and
    reports: the document exceeds Google's 10 MB export limit, the browser link still works. The generic
    transfer-error path must not be used for this case.
19. The exported copy is written into the source document's own folder in the Scrim domain as
    `<document name>.<ext>`; a name collision appends ` 2`, ` 3`. It is a real Drive upload and the sheet
    says so plainly.
20. The exported item reports `fileSystemFlags` without `.userWritable`, and the export provenance is
    persisted so the flag survives a restart and a re-enumeration.
21. The sheet states that the copy is a snapshot and that editing it does not change the document in Drive
    (`finder-workspace-doc.html`).

**Drive shortcuts**

22. A `vnd.google-apps.shortcut` item is resolved by a live `files.get` on `shortcutDetails.targetId`;
    `shortcutDetails.targetMimeType` is treated as a stale create-time snapshot and never trusted for
    representation.
23. Where the resolved target is in-domain, the shortcut is presented with `symlinkTargetPath` pointing at
    the target's path in the domain.
24. Where the target is out of domain, deleted, or the `files.get` returns 403/404, the shortcut is
    presented as a `.glink` stub opening the target's `webViewLink`, and never as a broken symlink.

**Settings**

25. Settings → Google Docs exposes the export-format default from `settings-workspace-docs.html` and the
    10 MB explanation. The representation radio ships with "Links that open in your browser" selected and
    the mirrored-export option not offered (see Out of scope).

## Acceptance criteria

- A Drive file with `mimeType: application/vnd.google-apps.document` enumerates as one item, filename with
  no visible extension, Kind "Google Doc", size equal to the stub byte length.
- Opening that item opens the default browser at exactly the `webViewLink` returned by Drive for that
  `fileId`; no browser is launched from the extension process.
- `contentVersion` for a Workspace-native item is byte-identical before and after a `changes.list` delta
  that alters only `modifiedTime` and `version`; `metadataVersion` differs.
- A local write to a stub is rejected and produces no Drive request and no conflict copy.
- Keep Offline's activation predicate evaluates false for every `vnd.google-apps.*` MIME type other than
  `folder`; pinning a folder containing 3 Docs and 2 PDFs downloads 2 items and reports 3 skipped.
- Export Copy of a document whose export stream reaches 10,485,761 bytes leaves no file on disk and returns
  the specific 10 MB message, not the generic transfer error.
- Export Copy of a 1.4 MB document with format `.docx` produces `<name>.docx` in the same folder, reported
  without `.userWritable`, and a `chmod`-free write attempt to it fails.
- Export Copy is absent from the menu for a MIME type Drive reports no export targets for.
- A shortcut whose stored `targetMimeType` is `application/pdf` but whose target is now a Google Doc is
  presented per the live `files.get` result, not the stored snapshot.
- A shortcut whose `files.get` returns 404 presents as a `.glink` stub, and Finder shows no broken alias.
- No string anywhere in this feature describes a Workspace document as downloadable, offline-capable or
  editable locally (`DESIGN.md`).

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

- The `.gdoc`-family JSON stub is preferable to `.webloc` because it yields the correct Finder Kind and
  interoperates with Google Drive for desktop; `openai-gpt56.md` §1.8 permits either ("`.webloc`-like link
  or a dedicated URL shortcut item").
- "Beside the original" in the brief means the document's own Drive folder, so an export is a Drive upload
  rather than a local-only artifact — a replicated domain has no local-only items.
- "Marked read-only" is implemented as `fileSystemFlags` without `.userWritable`, not as a Drive permission
  change.
- Drive returns no `size` for Docs Editors files ("only applicable to files with binary content",
  `claude-local.md` §2.4), so the export sheet cannot state the document's size before exporting. The
  mock's "This one is 1.4 MB" line is therefore only truthful post-export; the shipped sheet states the
  cap without a document size unless one is already known.
- Export quota is charged as a download (200 units, `SYNTHESIS.md`); one export per user action is
  quota-trivial and needs no throttling in this feature.

## Open questions

1. Does `files.export` return a distinguishable error at the 10 MB boundary, or is the streamed byte guard
   the only reliable detector? `claude-local.md` lists this as an unresolved gap.
2. Can a File Provider custom action render as disabled, or is presence the only lever? The mock greys out
   Keep Offline on a Doc; the framework documents predicate-driven presence only. Resolution belongs to
   SCR-0010 and changes clause 14.
3. Should the export copy land in the Drive folder (uploaded, against the 750 GB/day budget and possibly a
   shared folder the user cannot write to) or outside the domain in Downloads?
4. What share of a real Drive is Workspace-native? It bounds what "offline" can honestly promise
   (`SYNTHESIS.md`: audit a real corpus before promising offline).
5. Does the mirrored-export mode ship at all, and under which feature id?

## Risks

- **LaunchServices contention.** A machine with Google Drive for desktop installed already claims the
  `.gdoc` family; the stub may open the wrong handler or none. Needs a check on a machine with both.
- **The sheet promises a number the API cannot supply.** Docs Editors files have no `size`, so any
  pre-export size claim is unobtainable — a fidelity trap between mock and implementation.
- **Export into a shared folder can fail on permissions** after the export has already been paid for in
  quota and time; the failure lands at the end of the operation, not the start.
- **Stale `targetMimeType`** makes a shortcut render as the wrong class until the live `files.get`; a
  cached mis-resolution would persist across restarts.
- **contentVersion basis.** Tying it to `modifiedTime` would cause a refetch storm on active documents;
  tying it to nothing would leave a renamed/relinked document pointing at a stale URL forever.
- **Streaming discipline.** Buffering a near-10 MB export in the extension process risks an unattributable
  crash — no documented macOS memory limit exists for File Provider extensions (`SYNTHESIS.md`).
