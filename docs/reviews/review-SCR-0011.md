# Out-of-family spec review — SCR-0011

**Reviewer:** grok-4.6 at high effort — a DIFFERENT MODEL FAMILY.
**Why it matters:** the spec's own Review log records that the only adversarial
pass was in-family (logged downgrade), and flags clauses 5, 12, 16 and 22 as
asserting framework behaviour no cited source states. Codex (`gpt-5.6-sol`) is
rate-limited until 2026-08-20. This lane is not Codex; it is outside Claude's
family, which is the property that pass was buying. Recorded as a substitution,
not as the original gate.
**Date:** 2026-08-15
**Scope:** `docs/specs/spec-SCR-0011.md` in full, plus `spec-SCR-0001.md`,
`spec-SCR-0004.md`, `spec-SCR-0005.md`, `spec-SCR-0006.md`, `spec-SCR-0007.md`
R24/AC17, `spec-SCR-0010.md`, `spec-SCR-0015.md` R10, `spec-SCR-0017.md`
clause 13, `DESIGN.md`, the three named mocks, the brief, and — re-derived,
not taken from the corpus — the shipping
`MacOSX26.5.sdk` FileProvider / FileProviderUI headers and Google's current
Drive v3 reference (`files`, `files.export`, `ref-export-formats`,
`manage-downloads`, `handle-errors`, `limits`, `resource-keys`).

---

## Job 1 — Refute

### Claims that are correct

These were re-read from the headers and from Google's pages, not from the
spec's paraphrase or from `claude-local.md`.

**File Provider (MacOSX26.5.sdk)**

- `NSFileProviderFileSystemUserWritable` and
  `NSFileProviderFileSystemPathExtensionHidden` exist as named flags
  (`NSFileProviderItem.h` 227–238). Clause 7's Kind-column trick and
  clause 12's POSIX read-only bit are real flags.
- `userInfo` values must be String / Number / Bool / Date, and they are
  accessible to FileProviderUI and non-UI action predicates via the
  `userInfo` context key (`NSFileProviderItem.h` 573–609). A boolean
  `canExport` key is a legal predicate input. There is still no documented
  disabled state for `NSExtensionFileProviderActions`; presence is the
  lever. Clause 14's mock-vs-build note is right about the framework.
- `symlinkTargetPath` exists (`NSFileProviderItem.h` 564–571).
- `NSFileProviderItemVersion` content/metadata components are capped at
  **128 bytes** (`NSFileProviderItem.h` 85–86). Content-version changes
  invalidate the thumbnail cache and trigger a redownload (90–98).
- `fetchContents` is declared `- (NSProgress *)` with no `_Nullable`
  (`NSFileProviderReplicatedExtension.h` 412–416). The pie is a live
  `Progress` whose completion handler has not yet been called (397–403,
  331–332). Calling the completion handler before return is what suppresses
  the pie; returning no object is not a documented option.
- `modifyItem` non-retry errors are `noSuchItem`, `filenameCollision`,
  `notAuthenticated`, `cannotSynchronize`, `excludedFromSync`
  (708–739). Anything else, including `NSFileWriteNoPermissionError`, is
  transient and retried. `excludedFromSync` downloads the item and then
  issues `deleteItem` (`NSFileProviderError.h` 138–143) — SCR-0007 R24 is
  right to ban it. `notAuthenticated` is documented as “current state of
  the system / domain” and backs off until `signalErrorResolved`
  (`NSFileProviderReplicatedExtension.h` 731–737). FileProviderUI's
  `prepare(forError:)` is the sign-in UI for that same code
  (`FPUIActionExtensionViewController.h` 65–73).
- UI-bearing custom actions are `FPUIActionExtensionViewController`
  (`FileProviderUI.framework`). `NSFileProviderCustomAction` is
  fire-and-forget (`NSFileProviderReplicatedExtension.h` 1118–1138). The
  host app is not a declaring target.
- Capabilities, not `fileSystemFlags`, “control the list of actions that
  the UI will allow” (`NSFileProviderItem.h` 380–387).
  `AllowsWriting` is the write gate (138–139). POSIX / Terminal writes
  still arrive (`NSFileProviderReplicatedExtension.h` 641–643).

**Drive (Google's pages, not the corpus)**

- `files.export` is “limited to 10 MB”
  (`files/export`, `manage-downloads`). No official page says whether that
  is 10,000,000 or 10,485,760. Official `handle-errors` (updated 2026-07-22)
  does **not** list `exportSizeLimitExceeded`; that reason is observed in
  the field as HTTP 403.
- Export MIME matrix on `ref-export-formats` (updated 2026-07-22) matches
  clause 17's lossy labels: Sheets `.csv`/`.tsv` first-sheet only; Slides
  images first-slide only. `about.get?fields=exportFormats` is the
  documented per-user source.
- Partial downloads are not supported while exporting Workspace documents
  (`manage-downloads`).
- `shortcutDetails.targetId` is create-time only;
  `targetMimeType` is “a snapshot of the target's MIME type, captured when
  the shortcut is created”; `targetResourceKey` is the target's resource
  key (`files` resource).
- `md5Checksum` is “only applicable to files with binary content”;
  `headRevisionId` is “only available for files with binary content”;
  `sha256Checksum` is “not populated for Docs Editors or shortcut files”.
  Those three absences are still true. The spec's versioning reason holds.
- `webViewLink` is “a link for opening the file in a relevant Google
  editor or viewer in a browser”. `exportLinks` are “links for exporting
  Docs Editors files to specific formats” and include `resourceKey` when
  one applies.
- `files.get` costs **5** units; `files.download` costs **200**; the
  per-user ceiling is 325,000 units/min (`limits`, updated 2026-07-31).
  `files.export` is still not a named row. The spec's “inference, not a
  cited fact” note is honest.
- Link-shared access requires `X-Goog-Drive-Resource-Keys`
  (`resource-keys`). `webViewLink` / `exportLinks` embed the key; a
  `files.get` / `files.export` call does not, unless the header is set.
- Google Vids rejects `files.export` with `fileNotExportable` and wants
  `files.download` (`handle-errors`). Under clause 1 a Vid is
  Workspace-native; it must not go down the `files.export` path.

### Findings

**1. Clause 13 and its Keep Offline AC contradict SCR-0010 R10/R11/AC6.**

Clause 13: “On a selection containing only Workspace-native items the
predicate matches nothing and the action is absent.”

Keep Offline AC: “Keep Offline's activation predicate evaluates false for
every Workspace-native item as clause 1 defines it.”

SCR-0010 R10: “Rule matches items where `app.scrim.isPinned == NO`
**(Workspace docs included, per R11)**.”

SCR-0010 R11: “Invoking Keep Offline on a selection containing a Workspace
doc does not attempt a download. It routes to the FileProviderUI extension,
which presents the explanation… Mixed selections pin the blob items and
name the skipped docs in the same sheet.”

SCR-0010 AC6 requires that invoke path.

These cannot both ship. The brief's own acceptance sketch says “Keep Offline
is unavailable on these items”, which is clause 13, not R11. `DESIGN.md`
(“never imply that a Google Doc is a file you can edit offline”) is broken
by showing the action: the implication happens at menu-draw time, and the
explanation arrives one click too late. Clause 14 already names Settings as
the discoverability path. Presence-not-enablement is a framework fact, not
a reason to offer a lie.

**Correction.** Clause 13 stands. SCR-0010 R10's parenthetical is struck;
the Keep Offline rule is `isPinned == NO AND isWorkspaceDoc == NO`. R11's
Workspace-only sheet is deleted. Mixed selections keep the “skipped Docs”
report (clause 13 already says this). AC6 in SCR-0010 becomes: Keep Offline
is absent on a Workspace-only selection; a mixed selection pins only the
non-Workspace members and names the skipped items. The Settings pane
(clause 14/25) is the teaching surface.

**2. Clause 16 contradicts SCR-0010 on both the process and the `userInfo`
contract, and it misreads FileProviderUI.**

Clause 16: “each Workspace-native item carries a boolean `userInfo` key
(`scrim.fledgeling.app.canExport`) that the activation predicate tests. The action
signals the host app, which presents the export sheet; the extension
presents no UI.”

SCR-0010 R6: the extension publishes “**exactly** these seven boolean keys”
under `app.scrim.*`. “An eighth key is a change to a contract two specs
share [this and SCR-0009] and needs a named owner across both before it is
added.”

SCR-0010 R16: Export Copy's rule is `app.scrim.isWorkspaceDoc == YES`,
declared in the FileProviderUI extension, which “presents the format
choice”.

The host app cannot be the declaring target (SCR-0010 R5; FileProviderUI
header: the system instantiates `FPUIActionExtensionViewController` and
calls `prepare(forAction:itemIdentifiers:)`). “Signals the host app” is
not a File Provider action path. The key name `scrim.fledgeling.app.canExport`
is also in the wrong namespace for SCR-0010 A5's predicate quoting rule.

Hiding Export Copy on types with an empty `exportFormats` row is the right
product (same “never imply” argument as finding 1). That does need an
eighth boolean. It has to be added to SCR-0010 R6 and SCR-0009, not slipped
in under a different prefix.

**Correction.** Replace the last two sentences of clause 16 with:

> The action is declared on the FileProviderUI extension
> (`app.scrim.action.exportCopy`, SCR-0010 R16). That extension presents
> the sheet; the File Provider extension and the host present no UI for
> this action. Exportability is the boolean `userInfo` key
> `app.scrim.canExport`, derived from the account's stored `exportFormats`
> set. This is an eighth key: SCR-0010 R6 and SCR-0009 add it to the
> closed set under the `app.scrim.*` prefix. The activation rule is
> `app.scrim.canExport == YES`. A MIME type with no `exportFormats` row
> publishes `NO` and the action is absent.

**3. Clause 12's `notAuthenticated` rejection is the wrong `modifyItem`
code, and it never drops `AllowsWriting`.**

Clause 12: “the stub reports `fileSystemFlags` without `.userWritable`, and
if a write nonetheless reaches the extension, `modifyItem` with `.contents`
in the changed fields returns `NSFileProviderError.notAuthenticated`-class
rejection (exact error code is a plan decision)”

SCR-0007 R24 pins the same code and says this spec owns the disposition.

The header does not have a “class” of notAuthenticated-like errors. The
code `-1000` means “The user credentials cannot be verified”
(`NSFileProviderError.h` 22–23). On `modifyItem` it presents an
appropriate error and backs off the **domain** until
`signalErrorResolved` (`NSFileProviderReplicatedExtension.h` 731–737).
FileProviderUI treats that same code as the prompt to show the sign-in
sheet. A TextEdit save on a stub would tell a signed-in user they are
signed out and stall every other modify in the domain.

`fileSystemFlags` without `.userWritable` is only the POSIX bit.
Capabilities “control the list of actions that the UI will allow”
(`NSFileProviderItem.h` 380–387). Leaving `AllowsWriting` set makes the
“write nonetheless” path the common path, not the Terminal edge case the
clause is written for.

The `modifyItem` taxonomy has no “write not allowed” terminal error.
`NSFileWriteNoPermissionError` is retried forever (738–739).
`excludedFromSync` deletes the Doc (already banned). `cannotSynchronize`
marks the item's sync permanently broken until the next disk change.
The documented way to reject content and put the stub back is success
with `shouldFetchContent == YES`
(`NSFileProviderReplicatedExtension.h` 610–615).

**Correction.** Replace clause 12 with:

> 12. Workspace-native items never enter the conflict path (SCR-0017). The
>     prevention is two gates, then a restore, never an auth error:
>     (a) `capabilities` include `AllowsReading`, `AllowsRenaming`,
>     `AllowsReparenting`, `AllowsTrashing`, `AllowsDeleting` and omit
>     `AllowsWriting` (and therefore `AllowsAddingSubItems`);
>     (b) `fileSystemFlags` omit `.userWritable`.
>     If a `.contents` write still reaches the extension (Terminal),
>     `modifyItem` completes **successfully** with the current stub item,
>     `stillPendingFields` empty, `shouldFetchContent == YES`, issues no
>     Drive request, and creates no conflict copy. The subsequent
>     `fetchContents` is clause 9 and restores the stub over the edit.
>     It does not return `notAuthenticated`, `cannotSynchronize`,
>     `excludedFromSync`, or `noSuchItem`. Rename and move of a stub are
>     not content writes and are handled by SCR-0007; trashing a stub
>     trashes the Drive document.

SCR-0007 R24 / AC17 follow this spec: assert success + `shouldFetchContent`
+ zero Drive writes + zero `deleteItem`, and that the returned item omits
`AllowsWriting`. Do not assert `-1000`.

**4. Clause 9's “returns no `Progress` object” cannot be implemented, and
the AC that asserts it cannot pass.**

Clause 9: “calls its completion handler before returning from
`fetchContents` — it returns no `Progress` object, which is what keeps
Finder from drawing a download indicator”

AC: “`fetchContents` on a Workspace-native item records zero outbound HTTP
requests and returns no `Progress` object.”

The method is `- (NSProgress *)fetchContentsForItemWithIdentifier:…`
with no `_Nullable`
(`NSFileProviderReplicatedExtension.h` 412–416). “The returned NSProgress
is used to show progress to the user” (402–403). The pie is a side effect
of the completion handler not yet having been called — that half of
`claude-local.md` §3.1 is right. Returning no object is not. A nil
`Progress` is also what the cancellation contract is attached to (397–400).

The volume sentence repeats the tautology SCR-0006 already corrected: the
header requires a regular file “on the same volume as the **user-visible
URL**”, and `temporaryDirectoryURL()` is a documented-suitable location,
not the normative anchor (345–346).

Clause 9 also never names `WorkspaceContentProviding`. SCR-0006 clause 15
and AC12 require SCR-0011 to supply that seam; as written, nothing in this
spec binds to it.

**Correction.** Replace clause 9 with:

> 9. `fetchContents` for a Workspace-native item is the
>    `WorkspaceContentProviding` implementation SCR-0006 clause 15
>    reserves. It is satisfied from the stored metadata, issues no
>    network request, stages a regular file in the directory returned by
>    `temporaryDirectoryURL()` (the header's suitable location on the
>    user-visible volume), calls the completion handler before the method
>    returns, and returns a **finished** `Progress`
>    (`totalUnitCount == completedUnitCount`, both 0). Returning nil is
>    not permitted by the method signature. The finished `Progress` plus
>    the already-called completion handler is what keeps Finder from
>    drawing a download indicator.

Replace the AC with: zero outbound HTTP requests; completion handler
invoked before `fetchContents` returns; returned `Progress` is non-nil
and already finished.

**5. Clause 23 sets `symlinkTargetPath` without making the item a symlink.**

Clause 23: “Where the resolved target is in-domain, the shortcut is
presented with `symlinkTargetPath` pointing at the target's path in the
domain.”

Header (`NSFileProviderItem.h` 564–568): “If a replicated extension expose
an item with the contentType **public.symlink** (`UTTypeSymbolicLink`),
this field should contain the target of the symlink.” The field is ignored
on any other content type. SCR-0005 clause 7 has the same omission; this
spec owns the representation.

**Correction.**

> 23. Where the resolved target is in-domain, the shortcut is enumerated
>     with `contentType` `UTTypeSymbolicLink` (`public.symlink`) and
>     `symlinkTargetPath` set to the target's path in the domain. Without
>     that content type the field is not a symlink.

**6. The “Drive returns no `size`” assumption mis-cites the corpus and is
false against Google's current `files` resource.**

Assumption: “Drive returns no `size` for Docs Editors files ("only
applicable to files with binary content", `claude-local.md` §2.4)”

Risk: “The sheet promises a number the API cannot supply.”

`claude-local.md` §2.4 applies “only applicable to files with binary
content” to **`md5Checksum`**, not to `size`. Google's `files` resource
(updated 2026-07-14) says, verbatim:

> `size` — Output only. Size in bytes of blobs **and Google Workspace
> editor files**. Won't be populated for files that have no size, like
> shortcuts and folders.

The sheet can show Drive's `size` when the field is present. That number
is still **not** the exported-byte size, so it cannot pre-flight the 10 MB
`files.export` cap. The mock's “This one is 1.4 MB” is truthful only if it
is labelled as Drive's size, not as the export.

**Correction.** Replace the assumption with:

> Drive populates `size` for Google Workspace editor files (Docs, Sheets,
> Slides). That value is not the `files.export` payload size and must not
> be used as a pre-flight for the 10 MB cap. The sheet may show Drive's
> `size` when present, labelled as such; it states the 10 MB export cap
> separately. The mock's unlabelled “This one is 1.4 MB” is redrawn to
> that distinction.

**7. Clauses 18 and 22 omit `resourceKey`, which Google requires on the
export and shortcut-resolution calls.**

Clause 22: “A `vnd.google-apps.shortcut` item is resolved by a `files.get`
on `shortcutDetails.targetId`”

Clause 18: the export “streams `files.export` to disk”

`resource-keys` (updated 2026-07-22): users who only have `type=anyone` /
`type=domain` access “might require a resource key”; the key is sent on
`X-Goog-Drive-Resource-Keys` as `fileId/resourceKey`. `files.list`'s
default field set already includes `resourceKey`. Shortcuts carry
`shortcutDetails.targetResourceKey`. `webViewLink` embeds the key, which
is why the browser open path (clause 6) often works without the header;
`files.get` and `files.export` do not.

Without the header, a link-shared Doc fails export and a link-shared
shortcut target 404s into the `.glink` fallback (clause 24) even though
the user can open it in the browser.

SCR-0001's `items` row does not have a `resourceKey` column. Same class of
gap as SCR-0004's missing `domainIdentifier`.

**Correction.** Persist `resourceKey` on every item row (a SCR-0001 /
SCR-0005 field-set change). Every `files.get` and `files.export` this
feature issues sets `X-Goog-Drive-Resource-Keys` from that column; a
shortcut resolution also sends `targetId/targetResourceKey`. A missing key
is omitted, not synthesised. Add this to clause 18 and clause 22.

**8. This spec writes four kinds of state that SCR-0001 does not have, and
never conforms to the seam SCR-0006 reserved for it.**

Clause 2: classification “recorded in the shared store (SCR-0001)” —
`is_workspace_doc` exists (SCR-0001 R5). Fine.

Clause 16: `about.get` `exportFormats` “stores the resulting MIME-type set
in the shared store”. No table.

Clause 20: “export provenance is persisted so the flag survives a restart
and a re-enumeration”. No column. (Withdrawn if Job 2c lands the copy
outside the domain.)

Clause 22: shortcut resolution “cached in the shared store”. No table.

SCR-0006 clause 15: “SCR-0011 supplies the real [`WorkspaceContentProviding`]
one.” This spec never names the type. AC12 of SCR-0006 has no implementer.

SCR-0005 clause 20 at least said “adding it is SCR-0001's change”. This
spec does not.

**Correction.** Name the SCR-0001 additions in this spec's Out of scope
(schema) / Requirements (what the rows are): an account-scoped
`export_formats` blob; a shortcut-resolution cache keyed
`(domain, shortcutFileId)` holding target id, resolved MIME, resolved
`webViewLink`, `targetResourceKey`, and resolved-at; `resourceKey` and
`webViewLink` on `items` (the latter is also SCR-0010 R9 / Q8). State
that `WorkspaceContentProviding` is this feature's `fetchContents`
implementation (finding 4).

**9. Clause 10 can overflow the 128-byte `contentVersion` cap.**

Clause 10: “`contentVersion` for a Workspace-native item is derived only
from the stub-bearing fields — the exact set of keys clause 3 writes into
the stub”

`NSFileProviderItemVersion` components are “limited to 128 bytes”
(`NSFileProviderItem.h` 85–86). A `webViewLink` with a resource key is
often already past 128 bytes of UTF-8. Concatenating `url` + `doc_id` as
the version data is an oversized version; the header states no recovery
behaviour.

**Correction.**

> 10. `contentVersion` is a fixed-width digest (SHA-256 truncated to 32
>     bytes, or equivalent) of the exact stub bytes clause 3 writes. It
>     changes when and only when those bytes change. It must not
>     incorporate `modifiedTime` or Drive `version`, and it must not be
>     the raw stub or the raw `webViewLink`.

### Requirements with no covering AC (not otherwise above)

- Clause 22's invalidation rules (re-resolve on shortcut delta, on target
  delta, or at 24 h). Risks names this “the load-bearing part”. No AC
  freezes the cache across a restart and then expires it, or asserts a
  `changes.list` hit on the target busts it.
- Clause 5 (imported UTI, no forced LaunchServices front-of-list). Device
  check, not a gate, but nothing even greps `UTImportedTypeDeclarations`
  versus `UTExportedTypeDeclarations`.
- Clause 17's family → extension map and the inline lossy labels. The
  export ACs pick `.docx` and do not walk the family table.
- Clause 1's non-Doc Workspace types (Sheet, Slides, Drawing, `.glink`).
  Every behavioural AC is a `vnd.google-apps.document`.

### Not defects

- Classification (clauses 1–2): Workspace-native is `vnd.google-apps.*`
  minus folder and shortcut. Matches how Google splits the MIME family.
- Stub shape (clause 3) with only `url` + `doc_id`, no interoperability
  claim. Right given Google does not document Drive-for-desktop's schema.
- Extension map (clause 4) as Scrim's own. Correctly humble.
- `pathExtensionHidden` (clause 7) and Kind via imported UTI descriptions.
- Version split (clauses 10–11, after finding 9's digest): stub-only
  `contentVersion`, `version + modifiedTime` `metadataVersion`. SCR-0005
  clause 5 already defers both. The AC that `contentVersion` is stable
  across a `modifiedTime`/`version`-only delta is the right guard.
- Conflict exclusion as intent (SCR-0017 clause 13 agrees). The mechanism
  is finding 3, not the intent.
- Mixed-selection Keep Offline semantics (apply to blobs, name the
  skipped). Right once finding 1 wins.
- Folder-pin skip (clause 15) agrees with SCR-0015 R10.
- Export family map and the curated-mock vs full-`exportFormats` note
  (clause 17). The matrix matches `ref-export-formats`.
- Streaming + delete-partial + specific 10 MB copy (clause 18). The
  “don't assert the gap between 10,000,000 and 10,485,760” AC is the
  right shape.
- Out-of-domain / 404 shortcut as `.glink`, never a broken symlink
  (clause 24). The stale-`targetMimeType` fixture AC is correctly
  constructed: Drive cannot mutate MIME in place.
- Settings pane as static “Links that open in your browser” text, not a
  one-live-option radio (clause 25). Out-of-scope mirrored export is
  the right cut.
- String-catalogue AC: denylist + named file set, not “no string
  anywhere”. Not vacuous.
- Quota honesty: `files.export`'s unit cost is flagged as inference.
- `fetchContents` issuing no network for a Workspace item (the HTTP half
  of that AC).

SCR-0006 Context still says Workspace `contentVersion` is
`version + modifiedTime`. That paragraph is stale against current
SCR-0005 clause 5 and against this spec's clause 10. It is a SCR-0006
edit, not a defect in this file's requirements.

---

## Job 2 — Open questions, decided

None of these wait on a human. Several wait on a measurement we can take
after the first device build; those get a shipping default and a recorded
cost, not a blocker.

### 1. Does `files.export` return a distinguishable error at 10 MB?

**Decision.** Keep the streamed byte guard. Also treat HTTP 403 with
`reason: exportSizeLimitExceeded` (and any 403 whose message names the
export size limit) as the same specific-copy path. Do not wait for a live
capture before writing the mapper.

**Reasoning.** Google's `files.export` page and `manage-downloads` say
only “limited to 10 MB”. Official `handle-errors` (2026-07-22) does not
list the reason. The reason is observed in the field (rclone, Drive API
threads) as 403 `exportSizeLimitExceeded`. A detector that is real but
undocumented cannot be the only detector; the byte guard is the one the
docs force. The mapper is cheap and makes the field error the same user
outcome.

**Cost if wrong.** If Google never sends that reason, the extra branch is
dead. If they send a different reason string, the byte guard still fires
and the generic transfer path is still banned for over-ceiling streams.

**Spec edit.** Add to clause 18, after the Drive-rejection sentence:

> A 403 whose `reason` is `exportSizeLimitExceeded`, or whose message
> names the export size limit, takes this same path. It is not the only
> detector: official `handle-errors` does not document the reason, so the
> streamed byte guard remains required.

### 2. Can a custom action render as disabled?

**Decision.** No. Presence is the only lever. Clause 14 stands. SCR-0010
Q3 is the same question and is answered the same way.

**Reasoning.** `NSExtensionFileProviderActions` documents a predicate that
shows or hides. `NSFileProviderUserInteractions` can alert on
Move/Copy/Trash/Create/Delete/Rename; it is not a disabled state for a
custom action. FileProviderUI presents UI after the item is chosen. Nothing
in the 26.5 headers, the FileProviderUI headers, or Apple's custom-action
comments describes a greyed-out custom item.

**Cost if wrong.** If a later SDK grows a disabled state, we can redraw
the mock and flip the predicate to always-show-plus-disabled. Shipping
omit is the conservative reading of today's headers. Showing Keep Offline
and explaining after the click is the worse product (finding 1).

**Spec edit.** Close the question. Clause 14 already records the
mock-vs-build divergence. Add: “Decided 2026-08-15: no disabled state
exists; omit is the shipped behaviour. SCR-0010 R10/R11 follow clause 13.”

### 3. Where does the export copy land? (blocking clause 19)

**Decision.** Outside the domain. Default: the user's Downloads folder,
via an NSSavePanel whose accessory is the format picker. Saving into the
Scrim domain is allowed and then becomes a normal SCR-0007 `createItem`.
The sheet's default directory is **not** the source document's folder.

**Reasoning.** The brief's Why is the load-bearing constraint: presenting
an export as the authoritative document causes “misleading edit semantics
and silent data loss”. Same-folder placement is that arrangement. It also
pulls in SCR-0007, the 750 GB/day upload cap, and shared-folder write
permission, and it fails after the export has already been paid for (the
spec's own Risk). A replicated domain has no local-only *domain* items;
Downloads is how macOS already spells “this is a snapshot on this Mac”.
The mock's “beside the original” and the brief's acceptance sketch lose to
the Why. Marked read-only is then `NSURLIsUserImmutableKey` on a normal
file, not a File Provider flag that has to survive re-enumeration.

**Cost if wrong.** A user who wanted the snapshot sitting next to the Doc
in Drive has to pick that folder once, or drag the file in. Recoverable.
The other way ships the lie the brief exists to prevent, and a permission
failure at the end of a paid export.

**Spec edit.** Replace clause 19 (and drop “provisional”):

> 19. Export Copy presents an NSSavePanel from the FileProviderUI
>     extension. The default directory is the user's Downloads folder; the
>     default name is `<document name>.<ext>`. A name collision in the
>     chosen directory appends ` 2`, ` 3`. The panel and the sheet state
>     that the copy is on this Mac and is not uploaded unless the user
>     chooses a folder inside a Scrim location. Choosing a folder inside
>     the domain is a SCR-0007 `createItem` of a blob, not a special
>     case of this feature.

Replace clause 20:

> 20. The exported file is created with `NSURLIsUserImmutableKey == true`.
>     That is a local Finder-level lock. It does not change Drive
>     permissions. A user who turns the lock off is not prevented from
>     editing the copy. If the copy was saved inside the domain, the
>     uploaded blob is an ordinary Drive file and is not kept read-only
>     by this feature after `createItem` completes.

Replace the provisional “same folder / `.docx` / omit `.userWritable`” AC
with: a 1.4 MB `.docx` export whose panel is left at the default directory
lands at `~/Downloads/<name>.docx` (or the test's injected Downloads),
has `NSURLIsUserImmutableKey` set, and issues zero `files.create` /
`files.update` calls. A second case that sets the panel directory to the
source item's parent inside the domain issues exactly one SCR-0007
`createItem` of a blob.

Drop the upload dependency on SCR-0007 from this feature's critical path.

### 4. What share of a real Drive is Workspace-native?

**Decision.** Do not block, and do not invent a percentage. Offline's
honest promise is already “files that have bytes; Docs/Sheets/Slides are
links and are reported as a count, never as bytes” (clause 8, clause 15,
SCR-0015 R10).

**Reasoning.** The question is a corpus audit. It changes copy emphasis,
not mechanism. Shipping a number we have not measured would be the
false public claim `docs/MARKETING-FEATURES.md` exists to stop.

**Cost if wrong.** If a typical Drive is 80 % Docs, the offline feature
looks empty and the Settings pane has to work harder. That is a copy
change, not a storage-engine change.

**Spec edit.** Close the question: “Not blocking. Offline copy states the
rule (links are counted, not summed) and never a percentage. Measure on
the first real account and put the figure in telemetry, not in marketing.”

### 5. Does mirrored-export ship, and under which id?

**Decision.** No, not in this feature and not in this release. No
successor id is allocated here.

**Reasoning.** It needs locally-synthesised items with no Drive
counterpart and a refresh loop. That is a different product (the radio
the mock shows and this spec already puts out of scope). Allocating an
id from chat would violate the ledger rule.

**Cost if wrong.** A later brief can reopen it. Shipping it inside 0011
would smuggle a second sync engine into a stub feature.

**Spec edit.** Close: “Does not ship. A later brief allocates the id if
the radio is ever built.”

### 6. Drive-for-desktop `.gdoc` schema and the long-tail extensions.

**Decision.** Do not write `email` or `resource_key` into the stub. Keep
`url` + `doc_id`. Make no interoperability claim. Do not wait on a
Drive-for-desktop install.

**Reasoning.** `email` is an account identifier in a file body that, if
the user ever copies it into Drive, leaves PII on Google's servers for no
product gain. `resource_key` in the stub is not what Google's API wants
— the API wants the HTTP header (finding 7); `webViewLink` already
embeds the key for the browser path. Drive-for-desktop's on-disk schema
is still undocumented. Byte-compatibility without a spec from Google is
how we inherit their bugs and their LaunchServices fights.

**Cost if wrong.** A machine with both clients may not open a Scrim stub
in Drive-for-desktop, or the reverse. Clause 5 already lets the existing
association win, and SCR-0010's “Open in Google Drive” reads `webViewLink`
from the store, so the user is never without a working open. If we later
capture a real `.gdoc` we can add keys without changing `url`.

**Spec edit.** Close. Clause 3 stands. Add: “Decided 2026-08-15: no
`email`, no `resource_key` in the stub body; `resourceKey` lives on the
item row and on the API header, not in the file.”

### 7. Claim the `.gdoc` family in LaunchServices when Drive-for-desktop is
present?

**Decision.** Clause 5 stands: imported types, request association, do
not force the front of the list. Do not defer entirely.

**Reasoning.** Deferring entirely leaves a machine without
Drive-for-desktop with no handler, so double-click does nothing and the
user has to find the menu action. Imported + no-force is the one
configuration in which “the user's existing association wins” is true
when Drive-for-desktop is installed and Scrim still works when it is
not. Forcing the front is how you pick a fight with an already-claimed
extension.

**Cost if wrong.** Drive-for-desktop opens a Scrim stub and chokes on
the schema (question 6). The user still has “Open in Google Drive”.
Forcing Scrim to the front would steal Drive-for-desktop's files the
other way, which is worse.

**Spec edit.** Close. Clause 5 plus a device check on a machine with both
clients, recorded in the plan, not a merge gate.

### 8. Is “10 MB” 10,000,000 or 10,485,760? (blocking the constant)

**Decision.** The local guard is **10,000,000** bytes. Drive's own
rejection (question 1) is authoritative when it fires first. Do not block
the plan on a measurement.

**Reasoning.** Every official page says “10 MB”. In Google's API docs that
phrase is decimal unless they write MiB. 10,000,000 is the conservative
guard: we abort a handful of exports Drive might have served, rather than
start a stream Drive will cut. The AC already forbids depending on the
band between the two values, so the constant can move later without
rewriting tests.

**Cost if wrong.** Exports whose payload is in (10,000,000, 10,485,760]
die locally even if Drive would have returned them. That is a small,
recoverable set, and the browser link still works. The other constant
wastes quota on a stream Drive then rejects.

**Spec edit.** Replace the Open-question-8 paragraph in clause 18 with:

> The ceiling constant is 10,000,000 bytes (decided 2026-08-15). Drive's
> own size-limit rejection remains a second path and wins if it arrives
> first. No acceptance criterion depends on behaviour in
> (10,000,000, 10,485,760].

Unblock the clause-18 AC: it asserts against 10,000,000.

---

## Cross-spec changes this review requires

These land in the specs named, not here:

- **SCR-0010** — R10/R11/AC6 follow finding 1 (Keep Offline omitted on
  Workspace-only). R6 gains `app.scrim.canExport`. R16's predicate
  becomes that key, not `isWorkspaceDoc` alone. Q3 is closed.
- **SCR-0007** — R24/AC17 follow finding 3 (success + `shouldFetchContent`,
  not `notAuthenticated`).
- **SCR-0001 / SCR-0005** — `resourceKey`, `webViewLink`, account-scoped
  `export_formats`, shortcut-resolution cache (findings 7–8). SCR-0010
  Q8 is the same `webViewLink` row.
- **SCR-0006** — Context's Workspace `contentVersion` sentence is stale;
  clause 15's seam is this spec's clause 9.
- **SCR-0009** — eighth `userInfo` key, with SCR-0010 R6.
