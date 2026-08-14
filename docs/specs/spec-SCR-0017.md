# spec-SCR-0017 — Never overwrite

- **Status:** Triaged — **needs input** (B1 and B2 below must be settled before planning)
- **Review lane:** adversarial review 2026-08-15 ran **in-family** (Claude reviewing a Claude-authored
  spec) because the out-of-family codex `gpt-5.6-sol` lane is rate-limited until 2026-08-20. Logged
  downgrade: the family that wrote this spec checked it. Re-run out-of-family before the plan is trusted.
- **Surface:** macos (File Provider extension write path + menu bar conflict list)
- **Priority:** P1
- **Brief:** `docs/features-to-triage/consumed/SCR-conflict-handling.md`
- **Mocks:** `design/mocks/html/finder-conflict-copy.html`, `design/mocks/html/menubar-conflicts.html`
- **Depends on:** SCR-0007 (`modifyItem`/`createItem` and the resumable upload path), SCR-0001 (durable
  store for conflict records), SCR-0005 (enumeration + field mask), SCR-0008 (menu bar shell),
  SCR-0009 (needs-attention badge)

## Summary

Server-wins-with-preservation. When `modifyItem` arrives with a base version that no longer matches
Drive, the local bytes are uploaded as a **new** Drive file in the same parent carrying a conflict name,
the server's item is returned as the final state for the original identifier, and a durable conflict
record is opened. Nothing is overwritten and nothing is deleted — ever, including at resolution.

Two supporting mechanisms sit under it: `md5Checksum` equality suppresses the false conflicts atomic
saves generate, and a deterministic local rename disambiguates Drive siblings that differ only by case,
which File Provider cannot represent.

The single load-bearing ordering rule: the conflict copy must be **committed to Drive before** the
completion handler returns the server item, because returning the server item is what lets the system
discard the local copy.

## Context & evidence

- `docs/deep-research/claude-local.md` §5.5 is the primary authority. Strategy verbatim: "On `modifyItem`
  where the base version no longer matches Drive's `headRevisionId`, upload the local content as a **new**
  Drive file named `<name> (conflicted copy <date>).ext`, return the server's item as the final state for
  the original identifier, and surface the conflict in the menu bar. Never silently overwrite."
  Same section: "`md5Checksum` comparison lets you suppress the false conflicts that atomic saves generate
  — where content is byte-identical and only mtime moved."
- Same section, on why `modifyItem` can carry a resolution at all (quoting WWDC21 10182): "Since you pass
  the final state back, the system is able to update the local state of the item to match the truth in
  the cloud."
- Same section, the framework trap: "collision checks are case-insensitive even on case-sensitive APFS
  volumes … Drive is case-*sensitive* and permits two files named `Report.pdf` and `report.pdf` in one
  folder. You must detect and disambiguate these yourself or the system will report `filenameCollision`."
- Signalling vocabulary, same section: `NSFileProviderError.localVersionConflictingWithServer`,
  `versionNoLongerAvailable`, `filenameCollision`, cleared with `signalErrorResolved(_:)`.
- `docs/deep-research/openai-gpt56.md` §1.12 supplies the condition table this spec's clauses 1–4 follow
  (name collision before remote creation → `filenameCollision`; local content changed while remote differs
  from base → surface `localVersionConflictingWithServer` and **retain local data**; remote change while a
  local upload is pending → create conflict record, do not silently overwrite; case rename collision →
  compare case-insensitively; Google Docs export mismatch → do not treat the exported representation as an
  original-content conflict).
- Same section, the constraint that forbids calling this atomic: "Google Drive exposes a monotonically
  increasing file `version`, but the public `files.update` reference does not document a request parameter
  for 'update only if current version equals X.' Do not represent read-then-write version comparison as a
  fully atomic remote compare-and-swap." It records `INSUFFICIENT_EVIDENCE` for `If-Match`/ETag conditional
  writes on `files.update`.
- Same section on recovery limits: Drive revisions "can omit older revisions for large or frequently
  edited Workspace documents" (Drive "Manage file revisions", last updated 2026-05-07).
- `docs/deep-research/SYNTHESIS.md`: Workspace-native files carry no `md5Checksum`, no `sha256Checksum`
  and no `headRevisionId`, and `files.export` is hard-capped at 10 MB — so no content-hash conflict
  machinery exists for them. Same file for quota costs: `files.list` 100 units, download 200,
  `files.get` 5, `files.update` 50 against 325,000 units/min/user; 750 GB/day upload; resumable above
  5 MB in 256 KB multiples, and any 4xx mid-session restarts the whole upload.
- `docs/deep-research/claude-local.md` §5.4 for version identity: `headRevisionId` (or `md5Checksum`) →
  `contentVersion`, Drive's monotonic `version` → `metadataVersion`. This spec compares the same fields
  SCR-0007 already stores.
- `DESIGN.md`, "What the interface must never imply": "That a conflict was resolved by choosing. Both
  versions survive; the user deletes one." Plus: never blame the user, name the fix, buttons say the
  outcome; copy is about Drive and this Mac, never our sync engine; `--lamp` is reserved for
  materialization and pinned state.
- `design/mocks/html/finder-conflict-copy.html` fixes the user-visible name shape:
  `Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf`, sitting beside the untouched original.
- `design/mocks/html/menubar-conflicts.html` fixes the list: header "N conflicts / Nothing was
  overwritten", a `both kept` pill per row, the conflict name in mono, and Compare / Keep mine /
  Keep theirs per row.

## Requirements

### Detection

1. On `modifyItem` carrying `.contents`, the extension shall read the item's current Drive
   `headRevisionId` and `version` immediately before commit and compare them to the `baseVersion` the
   system supplied. A match means no conflict and the normal SCR-0007 upload proceeds.
2. Where the remote content identity has moved but the local clone's `md5Checksum` equals the remote
   `md5Checksum`, no conflict shall be opened. The operation completes as a metadata-only reconciliation.
   This is the atomic-save suppression path and shall be exercised by clause 2's test regardless of how
   the change reached us.
3. Where the remote content identity has moved and the checksums differ, the conflict path (clauses 5–9)
   shall run.
4. Where a remote change is observed for an item with a local upload already in flight, a conflict record
   shall be opened and the in-flight upload shall not overwrite the remote file; the local bytes take the
   conflict path instead.

### The conflict copy

5. The local clone shall be uploaded as a **new** Drive file in the same parent as the original, using the
   SCR-0007 resumable upload path unchanged (>5 MB resumable, 256 KB chunk multiples, any 4xx mid-session
   restarts the session).
6. The conflict copy's name shall be `<base> (conflicted copy — <machine> — <d MMM>)<ext>`, where
   `<machine>` is the host's local machine name and `<d MMM>` is the local date, matching
   `finder-conflict-copy.html`. Any extension is preserved at the end; a name with no extension takes the
   suffix directly. Naming shall be a pure function of (original name, machine name, date, disambiguator).
7. Before upload, the candidate name shall be checked **case-insensitively** against the parent's existing
   children; on collision a numeric disambiguator shall be appended inside the parenthetical
   (`… — 14 Aug 2)`), incrementing until unique. A second conflict on the same file on the same day
   therefore produces a second distinct file, never a replacement.
8. The conflict copy shall be uploaded and confirmed by Drive **before** the `modifyItem` completion
   handler is called. If the upload fails for any reason, the handler shall complete with
   `NSFileProviderError.localVersionConflictingWithServer` and shall not return the server item, so the
   system retains the local copy and retries.
9. On successful upload, the completion handler shall return the **server's** item as the final state for
   the original identifier, with `contentVersion` derived from the server's `headRevisionId` and
   `metadataVersion` from the server's `version`. The original Drive file shall not be written to.

### Case disambiguation

10. During enumeration, siblings within one parent whose filenames are equal under case-insensitive
    comparison shall be detected and all but one shall be presented under a locally disambiguated
    filename. Item identity remains the Drive `fileId` throughout; the disambiguation is presentational.
11. The canonical sibling (the one that keeps its Drive name) shall be selected deterministically from
    immutable Drive fields — ascending `createdTime`, ties broken by ascending `fileId` — so repeated
    enumerations of an unchanged folder produce byte-identical names and the local tree does not
    oscillate.
12. Disambiguation shall never rename the file in Drive. No `files.update` is issued to resolve a
    case-only collision.

### Workspace-native items

13. Items with a `application/vnd.google-apps.*` MIME type shall be excluded from content-conflict
    detection: no checksum comparison, no conflict copy, no export-versus-original comparison. Their
    local representation is the web-shortcut stub owned by SCR-0011, and a divergence in the stub is
    resolved by rewriting the stub from the server record.

### The record and its resolution

14. Every conflict shall write a durable record to the SCR-0001 store carrying: original `fileId`,
    conflict-copy `fileId`, parent `fileId`, both display names, the machine name, the detection
    timestamp, the local and remote modification times, and the cause (content divergence or
    upload-race). Records survive extension and host restarts.
15. An open conflict record shall set durable needs-attention state on the **original** item, which
    SCR-0009 renders; clearing the record shall clear it, via `signalErrorResolved(_:)` where a File
    Provider error was raised.
16. The menu bar shall list open conflicts per `menubar-conflicts.html`: a count header with the
    subheading that nothing was overwritten, one row per conflict showing the original name, a `both
    kept` pill, and the conflict copy's name in the mono face.
17. `Keep mine` shall swap the two Drive names — the conflict copy takes the original name and the
    server's file takes the conflict name — and close the record. `Keep theirs` shall close the record
    and change no names. `Compare` shall reveal both files in Finder.
18. No resolution action shall delete, trash or overwrite either file. Closing a record removes only the
    record and the needs-attention state.
19. Copy across every conflict surface shall follow `DESIGN.md`: about the user's Drive and this Mac
    rather than our sync engine, no blame, buttons naming their outcome. Nothing in the UI may state or
    imply that choosing resolved the conflict by discarding a version. `--lamp` is used only for the
    `both kept` pill, per the mock.
20. A conflict record shall auto-close if either referenced file no longer exists in Drive (the user
    deleted one), without user action and without an error.

### Honesty about the mechanism

21. Nothing in code comments, log lines, UI copy or marketing shall describe the clause 1 comparison as a
    conditional write, compare-and-swap or atomic update. It is read-then-write detection with a residual
    race window (R1).
22. No conditional-request header (`If-Match`, `If-Unmodified-Since`, or equivalent) shall be relied on
    for `files.update` correctness. Any experiment with one is a spike whose result is recorded, not a
    dependency.

## Acceptance criteria

- **AC1** — Concurrent edit: modify a file locally while a different edit lands in Drive; after settle,
  the parent contains two files, the original under its original name holding the remote bytes, and a
  conflict-named file holding the local bytes byte-for-byte. Neither file's content is a mix.
- **AC2** — Byte-identical re-save produces no conflict record and no new Drive file. Table-driven over
  (same bytes, later mtime) and (same bytes, remote `version` advanced by a metadata-only change).
- **AC3** — Naming is a pure function: unit test asserts
  `("Quarterly plan.pdf", "MacBook", 2026-08-14, nil)` → `Quarterly plan (conflicted copy — MacBook —
  14 Aug).pdf`; extensionless and multi-dot inputs preserve the correct suffix boundary; disambiguator
  `2` renders inside the parenthetical.
- **AC4** — Case-insensitive uniqueness: given a parent already containing the exact conflict name in
  different case, the generated name differs and does not compare equal case-insensitively to any sibling.
- **AC5** — Ordering: with the conflict-copy upload stubbed to fail, `modifyItem` completes with
  `localVersionConflictingWithServer`, the local file still exists on disk with the local bytes, and no
  Drive write occurred. This is the data-loss guard.
- **AC6** — Two Drive files named `Report.pdf` and `report.pdf` in one folder both appear in Finder under
  distinct names, both open to their own content, and no `filenameCollision` is raised. Enumerating the
  same folder ten times yields identical names each time.
- **AC7** — Disambiguation issues zero `files.update` calls (assert on the request log).
- **AC8** — A Workspace-native item edited locally and remotely opens no conflict record and creates no
  conflict copy.
- **AC9** — Record lifecycle: conflict opens → original item reports needs-attention; `Keep theirs`
  closes it → needs-attention clears, both files still exist with unchanged names; `Keep mine` closes it
  → the two Drive names have swapped and both files still exist.
- **AC10** — Deleting either file in Drive closes the record within one change-poll cycle with no error
  surfaced.
- **AC11** — Records survive: open a conflict, kill the extension and the host app, relaunch; the menu
  bar lists the same conflict with the same fields.
- **AC12** — Copy lint over the conflict surfaces: no string asserts that a conflict was resolved,
  discarded or overwritten; no button labelled "OK".

## Out of scope

- The `modifyItem` / `createItem` / `deleteItem` plumbing and the resumable upload engine — **SCR-0007**.
  This spec adds one branch inside a path SCR-0007 owns.
- Badge artwork and the decoration resolver — **SCR-0009**; this spec only sets the state it reads.
- Menu bar shell, popover chrome and transfer queue — **SCR-0008**.
- Error classification for the four failure classes and their surfaces — **SCR-0018**.
- Workspace-doc stubs, export and the 10 MB cap — **SCR-0011**.
- A real content diff, three-way merge, or any automatic merge.
- Browsing or restoring Drive revision history.
- Conflict handling for directories (Drive has no directory content to diverge) and for shortcuts.

## Assumptions

- **A1** — `Compare` in the mock means "reveal both files in Finder", not a diff viewer. The brief's open
  question about a real diff is answered as: not in this release (Q1 keeps it live for a later one).
- **A2** — `Keep mine` / `Keep theirs` are naming outcomes, not deletions. This is the only reading that
  satisfies both the mock's buttons and `DESIGN.md`'s "both versions survive; the user deletes one".
- **A3** — The host machine name comes from the host app (not the extension) and is persisted in the
  shared store at first run, so the extension can name a conflict copy without a host round-trip.
- **A4** — Drive permits two files with the same name in one parent, so clause 17's name swap needs no
  intermediate temporary name. If it does not, the swap runs through a temporary name and is still
  non-destructive.
- **A5** — Drive filename length limits are not documented in the corpus; a conflict suffix is assumed to
  fit. If a name is rejected, the base is truncated from the middle and the suffix is preserved intact.
- **A6** — Conflict copies are rare enough that their duplicate upload cost is immaterial against the
  750 GB/day cap. If a pathological loop appears, clause 7's disambiguator makes it visible as a run of
  numbered copies rather than silent churn.
- **A7** — The clause 1 pre-commit read is a `files.get` (5 units) on a field-restricted mask, not a
  `files.list`.

## Open questions

- **Q1** — Do we ever offer a real diff? Deferred out of this release (A1); revisit once we know how often
  conflicts actually fire in the field.
- **Q2** — Does `modifyItem` completing successfully with the server item cause the system to discard the
  local copy immediately, or does it keep it until the next fetch? Clause 8's ordering is correct either
  way, but the answer determines whether AC5 needs a settle window. Measure on a live domain.
- **Q3** — Does the framework's case-insensitive collision check compare with Unicode normalisation
  (NFC/NFD) as well as case? If it does, clause 10's equality predicate must normalise too, or a folder
  containing precomposed and decomposed forms of one name hits the same trap. Measure.
- **Q4** — What does the system do with `filenameCollision` returned from `createItem` — does it retry
  with a system-chosen name, or surface to the user? Determines whether clause 7's disambiguation is
  needed on the create path as well as the conflict-copy path.
- **Q5** — Is the sibling list needed for clause 7's case-insensitive check already resident from the
  SCR-0005 enumeration cache, or does it cost a `files.list` (100 units) per conflict?

## Risks

- **R1** — **The residual race is real and unfixable at this layer.** Drive documents no conditional write
  (`openai-gpt56.md` §1.12), so a remote change landing between our pre-commit read and our upload is
  overwritten with no conflict opened. Narrowing the window is the only mitigation; Drive's own revision
  history is the recovery path for binary files, and per the same section it is *not* a reliable one for
  large or frequently edited Workspace documents. Clause 21 exists so we never claim otherwise.
- **R2** — Ordering inversion is the data-loss bug in this feature. Returning the server item before the
  conflict copy is durable destroys the local bytes. AC5 is the guard and must not be weakened into a
  mock-only test.
- **R3** — Over-detection. If the checksum suppression in clause 2 is wrong — a field missing from the
  SCR-0005 mask, a checksum unavailable for a class of files — every atomic save from TextEdit or Office
  spawns a conflict copy, which reads as the app duplicating the user's files. AC2 is the guard, and it
  should run against real app saves, not synthesised writes.
- **R4** — Case disambiguation instability. A non-deterministic canonical choice renames files under the
  user on every enumeration. Clause 11 pins it to immutable fields; AC6's ten-enumeration assertion is
  the guard.
- **R5** — `Keep mine` writes two Drive renames and is the only destructive-looking action here. A partial
  failure between them leaves both files under conflict names or both under the original name. It must be
  ordered so that no intermediate state loses a name, and a failure must reopen the record rather than
  close it.
- **R6** — Copy drift. A later UI pass that adds "resolved" or "discarded" to this surface contradicts
  `DESIGN.md` and turns a preservation guarantee into a false claim. AC12 is a lint, not a review note.
