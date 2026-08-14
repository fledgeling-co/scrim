# spec-SCR-0017 — Never overwrite

- **Status:** Triaged — **needs input** (B1 and B2 below must be settled before planning)
- **Review lane:** an in-family adversarial review ran 2026-08-15 (Claude reviewing a Claude-authored
  spec) because the designated out-of-family codex `gpt-5.6-sol` lane is rate-limited until 2026-08-20.
  An **out-of-family** pass then ran 2026-08-15 via grok-4.6 (`docs/reviews/review-SCR-0017.md`) as a
  logged substitution for the codex lane — not the original gate, but a different model family, which is
  the property the gate was buying. Its findings are applied above; each one is marked in the change as
  fixed or rejected. The codex lane is still owed.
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
  **Provenance grade:** `claude-local.md` sources the case-insensitive-on-case-sensitive-volumes behaviour
  to an Apple **Developer Forums thread** (713615), not to reference documentation. `openai-gpt56.md` §1.12
  cites an Apple doc ("Handling Errors with User-Driven Actions") only for the weaker guidance that name
  comparisons *should* be case-insensitive. Clauses 10–12, AC6 and AC7 therefore rest on a forum post;
  Q3 is widened to verify the base behaviour, not only its Unicode-normalisation edge.
- Signalling vocabulary, same section: `NSFileProviderError.localVersionConflictingWithServer`,
  `versionNoLongerAvailable`, `filenameCollision`, cleared with `signalErrorResolved(_:)`.
- `docs/deep-research/openai-gpt56.md` §1.12 supplies a five-row condition table. Its rows map to this
  spec as: name collision before remote creation → `filenameCollision` → **no clause; deferred to Q4**;
  local content changed while remote differs from base → clauses 3 and 8; remote change while a local
  upload is pending → clause 4; case rename collision → clauses 7 and 10; Google Docs export mismatch →
  clause 13. (An earlier draft claimed the table drove "clauses 1–4"; it does not — clause 1 is a version
  read the table does not describe.)
- **Declared divergence from that table (D1).** Its second row requires that the base-version-mismatch
  condition "return or surface `localVersionConflictingWithServer`; retain local data". Clause 9 does not:
  on the success path this spec completes `modifyItem` *without* an error, having preserved the local bytes
  as a committed Drive file instead of retaining them locally. This follows `claude-local.md` §5.5's
  server-wins-with-preservation strategy, which is the primary authority here and is explicit that the
  server item is returned as the final state. The divergence is deliberate: the row's "retain local data"
  intent is satisfied by durable remote preservation rather than by holding the local copy. Clause 8 is
  the only path that raises the error. Clause 15's "where a File Provider error was raised" hedge exists
  because of this divergence — it is not accidental.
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
  `contentVersion`, Drive's monotonic `version` → `metadataVersion`.
- **B1 — BLOCKER: two specs order the same two fields differently, and clause 1 cannot be implemented
  until one order wins.** An earlier draft asserted here that "this spec compares the same fields
  SCR-0007 already stores"; that is false. A second draft then misquoted the sibling: it claimed
  `spec-SCR-0005.md` clause 5 derives `contentVersion` from `fileId + version` plus `md5Checksum`.
  It does not. Verbatim, SCR-0005 clause 5: "`contentVersion` derives from `md5Checksum` where Drive
  supplies one, else `headRevisionId`; for Workspace-native files, which have neither, from
  `version + modifiedTime`", and it is explicit that "Drive's `version` does not appear in
  `contentVersion`". The real divergence is narrower and still live: **SCR-0005 puts `md5Checksum`
  first and `headRevisionId` second; `spec-SCR-0007.md` clause 16 inverts that — "`contentVersion`
  derived from Drive `headRevisionId` (falling back to `md5Checksum`)".** For any binary file that
  carries both fields those two rules emit different bytes for the same file, so a `baseVersion`
  minted by the enumerator and a `contentVersion` minted by the upload path are not comparable.
  Clause 1 compares a value we previously returned against one we compute now; that comparison is
  only meaningful once one precedence order is canonical. It is not a category error — both formulas
  do contain `headRevisionId` — but it is an ordering mismatch that would make clause 1 report a
  conflict on files that have not diverged. One canonical `contentVersion` derivation must be fixed
  across SCR-0005 / SCR-0007 / SCR-0017 before this spec is planned; **the fix belongs in SCR-0005
  and SCR-0007, not here**, and this spec adopts whichever order they settle on. Clause 1 and
  clause 9 are written against that placeholder until then.
- `DESIGN.md`, "What the interface must never imply": "That a conflict was resolved by choosing. Both
  versions survive; the user deletes one." Plus: never blame the user, name the fix, buttons say the
  outcome; copy is about Drive and this Mac, never our sync engine; `--lamp` is reserved for
  materialization and pinned state.
- **B2 — BLOCKER: the `both kept` pill's colour contradicts `DESIGN.md` and SCR-0009.** `DESIGN.md`
  reserves `--lamp` for "materialization — progress, the fill boundary, pinned state, the primary action.
  Spending it on decoration spends the one thing that means something." A conflict pill is none of those.
  `spec-SCR-0009.md` clause 4 already pins needs-attention to `--bad` and restates the lamp reservation
  verbatim, so as drawn the *same* condition would badge `--bad` in Finder and pill `--lamp` in the menu
  bar. `finder-conflict-copy.html` agrees with SCR-0009: it draws the conflict-copy row with `--bad`.
  `menubar-conflicts.html` uses `pill-lamp`. The mock and the design system disagree; the mock is not
  authority over `DESIGN.md`. Resolve before planning — either the mock's pill moves off `--lamp`, or
  `DESIGN.md`'s reservation is amended in the same change. Clause 19 no longer ratifies the mock.
- `design/mocks/html/finder-conflict-copy.html` fixes the user-visible name shape:
  `Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf`, sitting beside the untouched original.
- `design/mocks/html/menubar-conflicts.html` fixes the list: header "N conflicts / Nothing was
  overwritten", a `both kept` pill per row, the conflict name in mono, and Compare / Keep mine /
  Keep theirs per row.

## Requirements

### Detection

1. On `modifyItem` carrying `.contents`, the extension shall read the item's current Drive content-identity
   fields immediately before commit and compare them to the `baseVersion` the system supplied. A match
   means no conflict and the normal SCR-0007 upload proceeds. **The comparison shall use the single
   canonical `contentVersion` derivation settled under B1 — the same bytes SCR-0005 emits and SCR-0007
   stores — not a field read this spec picks independently.** Until B1 is settled this clause is
   unimplementable as stated.
2. Where the remote content identity has moved but the local clone's `md5Checksum` equals the remote
   `md5Checksum`, no conflict shall be opened. The operation completes as a metadata-only reconciliation.
   This is the atomic-save suppression path, and **AC2** exercises it regardless of how the change reached
   us.
2a. The local clone's `md5Checksum` shall be computed by streaming the local file, never by buffering it
   (`SYNTHESIS.md`: "stream to disk, never buffer file bodies"), and the result shall be cached against
   the local file's `(size, mtime, inode)` so a repeated conflict check on an unchanged clone does not
   re-hash it. Clause 2 is on the hot path of every save of an item whose remote identity moved, so an
   un-cached full read of a multi-gigabyte file is a foreseeable stall rather than an edge case.
3. Where the remote content identity has moved and the checksums differ, the conflict path (clauses 5–9)
   shall run.
4. Where a remote change is observed for an item with a local upload already in flight, a conflict record
   shall be opened and the in-flight upload shall not overwrite the remote file; the local bytes take the
   conflict path instead. **The mechanism is SCR-0007 clause 22** — cancelling the `Progress` returned by
   the callback cancels the underlying `URLSessionTask`, marks the queue row terminal and "leaves no
   partially-created Drive file beyond an abandoned resumable session, which expires on its own". The
   cancel is issued before the conflict copy is uploaded. Where the upload has *already* been confirmed by
   Drive it is by definition no longer in flight, this clause does not apply, and the remote divergence it
   created is detected on the next save by clauses 1–3. **AC13** is the guard.

### The conflict copy

5. The local clone shall be uploaded as a **new** Drive file in the same parent as the original, using the
   SCR-0007 resumable upload path unchanged (>5 MB resumable, 256 KB chunk multiples, any 4xx mid-session
   restarts the session).
6. The conflict copy's name shall be `<base> (conflicted copy — <machine> — <d MMM>)<ext>`, where
   `<machine>` is the host's local machine name and `<d MMM>` is the local date, matching
   `finder-conflict-copy.html`. Any extension is preserved at the end; a name with no extension takes the
   suffix directly. Naming shall be a pure function of (original name, machine name, date, disambiguator)
   **under a fixed formatter locale**: `<d MMM>` shall be rendered with `en_US_POSIX` and the host's
   current time zone, never the user's display locale. Without the locale pin the function is not pure —
   locale is a hidden fifth input — and AC3's literal expectation fails on any non-English test machine.
6a. The machine name shall be sanitised before it enters a filename: path separators, control characters
   and leading/trailing whitespace removed, and the segment truncated to 64 UTF-8 characters. A machine
   name is user-settable free text and reaches this function unvalidated; a "pure function" that can emit
   `Luke/work.pdf` is a correctness bug, not a naming preference. Sanitisation is part of the pure
   function and is asserted by AC3.
7. Before upload, the candidate name shall be checked **case-insensitively** against the parent's existing
   children; on collision a numeric disambiguator shall be appended inside the parenthetical
   (`… — 14 Aug 2)`), incrementing until unique. A second conflict on the same file on the same day
   therefore produces a second distinct file, never a replacement. The date carries no year, so two
   conflicts on the same file on the same calendar day of different years also collide and are separated
   by the same disambiguator; this is accepted, and the record (clause 14) carries the full timestamp.
8. The conflict copy shall be uploaded and confirmed by Drive **before** the `modifyItem` completion
   handler is called. If the upload fails for any reason, the handler shall complete with
   `NSFileProviderError.localVersionConflictingWithServer` and shall not return the server item, so the
   system retains the local copy and retries. **R7 (this spec) governs how long this handler may block**;
   the ordering is not negotiable, the blocking duration is the open risk. (An earlier draft pinned this
   to "R7" without SCR-0017 having an R7 — SCR-0007's R7 is the 256 KB resumable chunk size and has
   nothing to do with a handler deadline. R7 is now a risk of this spec.)
9. On successful upload, the completion handler shall return the **server's** item as the final state for
   the original identifier, with `contentVersion` and `metadataVersion` computed from the server record by
   the canonical derivation settled under B1. The original Drive file shall not be written to.

### Case disambiguation

> **Ownership note.** `spec-SCR-0005.md` clause 6 *already* requires that "siblings differing only by case
> are emitted with deterministically disambiguated filenames", citing the same `claude-local.md` §5.5, and
> it already fixes the whole scheme: "within a parent, order the colliding siblings by ascending Drive
> `fileId` (byte-wise); the first keeps its name unchanged and each subsequent one becomes `<stem> (2)<ext>`,
> `<stem> (3)<ext>`, … The ordering key is the `fileId`, never `createdTime` or enumeration order." It pins
> that there deliberately, "because it is user-visible and cannot be changed later without renaming files
> under people". **SCR-0005 therefore owns both the emission and the rule; SCR-0017 does not supply a
> competing one.** An earlier draft of this spec claimed the reverse — that clause 11 supplied the canonical
> rule and SCR-0005 clause 6 "must be edited to point here" — while stating a `createdTime`-first rule that
> contradicts SCR-0005's explicit exclusion of `createdTime`. Two specs requiring the same behaviour with
> two different determinism rules is how the local tree ends up oscillating (R4), so clauses 10–12 below
> restate SCR-0005's rule and add only the constraint that belongs to this feature: no Drive write.

10. During enumeration, siblings within one parent whose filenames are equal under case-insensitive
    comparison shall be detected and all but one shall be presented under a locally disambiguated
    filename. Item identity remains the Drive `fileId` throughout; the disambiguation is presentational.
11. The canonical sibling (the one that keeps its Drive name) is the one with the lowest Drive `fileId`
    under byte-wise ascending comparison, per SCR-0005 clause 6, so repeated enumerations of an unchanged
    folder produce byte-identical names and the local tree does not oscillate. `fileId` stability is
    established by the corpus (`openai-gpt56.md` §1.5, SCR-0005 clause 3), which is what makes the rule
    deterministic without further evidence. **`createdTime` is deliberately not an input**: no reviewed
    source states whether `files.update` may write `createdTime`, so a rule keyed on it could let a remote
    metadata edit flip the canonical sibling and rename files under the user, which is exactly R4.
    SCR-0005 clause 6 excludes it for the same reason.
12. Disambiguation shall never rename the file in Drive. No `files.update` is issued to resolve a
    case-only collision.

### Workspace-native items

13. Items with a `application/vnd.google-apps.*` MIME type shall be excluded from content-conflict
    detection: no checksum comparison, no conflict copy, no export-versus-original comparison. Their
    local representation is the web-shortcut stub owned by SCR-0011, and this spec asserts nothing about
    how that stub is versioned or repaired — `spec-SCR-0011.md` clauses 10–12 own it. Note what SCR-0011
    clause 12 actually specifies, because an earlier draft of this spec described it backwards: it is
    **two** layers, and the second one *is* a `modifyItem` with `.contents`. Verbatim: "the stub reports
    `fileSystemFlags` without `.userWritable`, and **if a write nonetheless reaches the extension,
    `modifyItem` with `.contents` in the changed fields returns `NSFileProviderError.notAuthenticated`-class
    rejection**, issues no Drive request, and creates no conflict copy." So such a call is expected to be
    reachable, not impossible, and this clause is the guarantee for what this spec's code does when one
    arrives: classify by `mimeType` and return without entering clauses 1–9. (An earlier draft also
    required "rewriting the stub from the server record" here; that is SCR-0011's requirement to make, and
    this spec lists SCR-0011 as out of scope.)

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
    and change no names. `Compare` shall reveal both files in Finder. **Scope note:** the brief asks only
    that "resolving from the menu bar removes the record without deleting user data". The name swap is an
    addition this spec makes, derived from A2 and the mock's button labels, and it is the only mutating
    Drive operation in the feature. Clause 17a routes it through a temporary name unconditionally, so it
    costs **3 × `files.update`, 50 units each = 150 units**, not the two a direct swap would take — an
    earlier draft costed two while also mandating the three-step route, which are not the same operation.
    It carries a genuine partial-failure
    hazard (R5). It is retained because `Keep theirs` and `Keep mine` are otherwise indistinguishable —
    both would be pure record-closes — which would make the mock's two buttons a lie. Flagged so the plan
    can cost it and so it is a deliberate widening rather than a silent one.
17a. The `Keep mine` swap shall be ordered rename-conflict-copy-to-a-temporary-name → rename-server-file-
    to-the-conflict-name → rename-temporary-to-the-original-name, so that at every boundary the two files
    carry two distinct, non-empty names and neither is lost. **The original name is vacant between the
    second and third rename, by design** — that window is what the temporary name buys, and it is why the
    invariant is distinctness rather than continuous occupancy of the original name. The sequence shall be
    journalled in the SCR-0001 store before the first
    rename so a crash mid-swap is recoverable. Any failure shall reopen the record and leave the swap
    partially applied but describable, never close it. The temporary-name route is used unconditionally
    rather than relying on A4's assumption that Drive permits duplicate names in one parent. **AC14** is
    the guard.
18. No resolution action shall delete, trash or overwrite either file. Closing a record removes only the
    record and the needs-attention state.
19. Copy across every conflict surface shall follow `DESIGN.md`: about the user's Drive and this Mac
    rather than our sync engine, no blame, buttons naming their outcome. Nothing in the UI may state or
    imply that choosing resolved the conflict by discarding a version. **The `both kept` pill's colour is
    blocked on B2** — it is `--lamp` in `menubar-conflicts.html` and `DESIGN.md` reserves `--lamp` for
    materialization, while SCR-0009 clause 4 and `finder-conflict-copy.html` both use `--bad` for this
    condition. This spec does not ratify the mock; whichever way B2 lands, the conflict condition shall
    carry **one** colour across Finder and the menu bar.
20. A conflict record shall auto-close if either referenced file is **permanently deleted** from Drive,
    without user action and without an error. **Trashing is not deletion for this purpose.** SCR-0005
    clause 16 draws exactly this line and the earlier draft of this clause inverted it: verbatim,
    "Permanent removals report through `didDeleteItems(withIdentifiers:)`. A **trash** is not a delete:
    the SDK defines it as the item's `parentItemIdentifier` becoming `.trashContainer`, so it reports
    through `didUpdate(_:)` with the new parent, and untrash likewise." Permanent deletion is therefore
    cleanly detectable and is the auto-close trigger. The hazard is on the other side: a trashed file
    still leaves its former parent's enumeration (SCR-0005 AC12), so a naive "no longer enumerable in
    this parent" test would close a record for a file the user can still restore, and silently clear the
    needs-attention state on the surviving side. The test shall be the `didDeleteItems` signal, never
    disappearance from a parent. Trashing either file shall leave the record open and mark it so in the
    menu bar. **AC10** asserts both halves.
20a. When a record auto-closes because one side was permanently deleted, the closure shall be observable
    in the menu bar's history for at least one session rather than vanishing, so a user who deletes the
    wrong file is not left with no trace that a conflict existed. Silent disappearance of a
    needs-attention state the user did not act on is indistinguishable from a bug.

### Honesty about the mechanism

21. Nothing in code comments, log lines, UI copy or marketing shall describe the clause 1 comparison as a
    conditional write, compare-and-swap or atomic update. It is read-then-write detection with a residual
    race window (R1). **AC15** is the gate — a repo-wide lint, not a review note; AC12 covers UI strings
    only and cannot see a comment or a marketing page.
22. No conditional-request header (`If-Match`, `If-Unmodified-Since`, or equivalent) shall be relied on
    for `files.update` correctness. Any experiment with one is a spike whose result is recorded, not a
    dependency.

## Acceptance criteria

- **AC1** — Concurrent edit: modify a file locally while a different edit lands in Drive; after the
  settle window fixed by Q2, the parent contains two files, the original under its original name holding
  the remote bytes, and a conflict-named file holding the local bytes byte-for-byte. Neither file's
  content is a mix (asserted by hashing both against the two known inputs, not by inspection).
- **AC2** — Byte-identical re-save produces no conflict record and no new Drive file. Two layers, both
  required: (a) table-driven unit coverage over (same bytes, later mtime) and (same bytes, remote
  `version` advanced by a metadata-only change); and (b) **an integration pass driven by real application
  saves — TextEdit, Preview and one Office app — against a live domain**, because R3's failure mode is a
  checksum that is absent or stale for a class of files, which synthesised writes cannot reproduce.
  Layer (b) is what R3 names as the guard; without it AC2 asserts only that our own test fixture agrees
  with itself.
- **AC3** — Naming is a pure function: unit test asserts
  `("Quarterly plan.pdf", "MacBook", 2026-08-14, nil)` → `Quarterly plan (conflicted copy — MacBook —
  14 Aug).pdf`; extensionless and multi-dot inputs preserve the correct suffix boundary; disambiguator
  `2` renders inside the parenthetical. The suite shall run under at least one non-English locale
  (`fr_FR`) and produce the identical English month abbreviation, proving the clause 6 locale pin; and
  shall assert clause 6a's sanitisation over a machine name containing `/`, a control character, leading
  whitespace and 200 characters.
- **AC4** — Case-insensitive uniqueness: given a parent already containing the exact conflict name in
  different case, the generated name differs and does not compare equal case-insensitively to any sibling.
- **AC5** — Ordering: with the conflict-copy upload stubbed to fail, `modifyItem` completes with
  `localVersionConflictingWithServer`, the local file still exists on disk with the local bytes after the
  Q2 settle window, **no conflict copy is committed to Drive, and the original file's content-identity
  fields are unchanged from before the attempt**. (The earlier wording "no Drive write occurred" was
  unassertable: the conflict-copy upload *is* a Drive write and is the very thing being stubbed — a
  resumable session that opens and then fails has issued requests. The assertion is about what survives,
  not about traffic.) This is the data-loss guard.
- **AC6** — Two Drive files named `Report.pdf` and `report.pdf` in one folder both appear in Finder under
  distinct names, both open to their own content, and no `filenameCollision` is raised. Enumerating the
  same folder ten times yields identical names each time. Runs against a live domain, since the behaviour
  under test is the forum-sourced framework claim graded in Context & evidence.
- **AC7** — Disambiguation issues zero `files.update` calls (assert on the request log).
- **AC8** — Driving this spec's conflict-detection entry point directly with a `modifyItem` carrying
  `.contents` for an item whose `mimeType` is `application/vnd.google-apps.document` opens no conflict
  record, creates no conflict copy, issues zero Drive requests from this spec's code path, and returns
  without reading a checksum — asserted on the request log and the record store. **The call is made
  deliberately by the test**, because SCR-0011 clause 12's own defensive path *is* a `modifyItem` with
  `.contents` and so this input is reachable in the shipped system. (Two earlier wordings were both
  unassertable: "a Workspace-native item edited locally and remotely" described a state the
  non-`.userWritable` stub makes hard to set up, and its replacement — asserting the *absence* of any
  `modifyItem` with `.contents` — asserted a thing SCR-0011 explicitly provides for, and would pass by
  silence on any build where SCR-0011 is not yet present.)
- **AC9** — Record lifecycle: conflict opens → original item reports needs-attention; `Keep theirs`
  closes it → needs-attention clears, both files still exist with unchanged names; `Keep mine` closes it
  → the two Drive names have swapped and both files still exist.
- **AC10** — Deletion semantics, both halves: permanently deleting either file in Drive closes the record
  within one SCR-0005 poll interval (15s–10min, default 30s — the test pins the interval) with no error
  surfaced; **trashing** either file leaves the record open and marked, and untrashing restores the plain
  state.
- **AC11** — Records survive: open a conflict, kill the extension and the host app, relaunch; the menu
  bar lists the same conflict with every clause 14 field byte-identical to before the kill (asserted
  field-by-field against the store, not by eyeballing the row).
- **AC12** — Copy lint over the conflict surfaces — **scope: the SwiftUI views and localisable strings
  backing `menubar-conflicts.html` and `finder-conflict-copy.html`, enumerated by file path in the plan**
  — no string asserts that a conflict was resolved, discarded or overwritten; no button labelled "OK".
  The lint matches on user-facing string literals only; API symbols such as `signalErrorResolved(_:)` are
  excluded by construction, or the lint fails on clause 15's own required call.
- **AC13** — Upload race (clause 4): with a resumable upload in flight and its session paused at a known
  chunk boundary by the test harness, inject a remote change to the same file. A conflict record opens
  with cause `upload-race`; the transfer's `Progress` is observed cancelled and its SCR-0007 queue row
  observed terminal **before** the conflict-copy upload begins; no further chunk and no finalising request
  is sent on that session (asserted on the request log); the remote file's content-identity fields equal
  the injected remote change, not the local bytes; and the local bytes appear as a conflict copy. Pausing
  the session at a known boundary is what makes this a deterministic assertion rather than a race —
  "the upload does not land" is not otherwise observable, since an unpaused in-flight upload may legitimately
  have already been confirmed, in which case clause 4 does not apply and clauses 1–3 handle it on the next save.
- **AC14** — `Keep mine` partial failure (R5): with the second rename stubbed to fail, the record is
  **reopened, not closed**, and both files still exist. The state invariant is asserted after each of the
  three renames in clause 17a and after the injected failure: the two files carry **two distinct,
  non-empty names**, and every name in play is one of {original, conflict, temporary} — never the same
  name on both. The earlier wording also demanded that no state exist "in which neither carries the
  original name"; that guard was unsatisfiable, since clause 17a's second rename vacates the original
  name deliberately and the third restores it, so a conforming implementation could never pass it. What
  is lost by dropping it is nothing the protocol ever offered: continuous occupancy of the original name
  is not achievable without duplicate names in one parent, which is exactly what A4 no longer assumes.
  The journal assertion carries the recovery half — after the injected failure the SCR-0001 journal row
  names the step reached, so the partially-applied swap is describable.
- **AC15** — Honesty lint (clause 21): a repo-wide grep gate over source, comments, log format strings,
  `docs/MARKETING-FEATURES.md` and `apps/web` copy fails on "compare-and-swap", "atomic update",
  "conditional write" or "CAS" appearing within the conflict-detection modules or in any public claim
  about this feature.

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
- **A4** — *Not load-bearing.* Whether Drive permits two files with the same name in one parent is
  unsettled in the corpus, so clause 17a routes the `Keep mine` swap through a temporary name
  **unconditionally** and no clause depends on the answer either way. An earlier draft stated the
  opposite — that A4 meant the swap "needs no intermediate temporary name" — which contradicted 17a and
  left the only mutating Drive path disagreeing with itself on step count. Recorded here only so a later
  reader does not "optimise" the swap back to two renames on the strength of an assumption nothing
  verifies.
- **A5** — Drive filename length limits are not documented in the corpus; a conflict suffix is assumed to
  fit. If a name is rejected, the base is truncated from the middle and the suffix is preserved intact.
- **A6** — Conflict copies are rare enough that their duplicate upload cost is immaterial against the
  750 GB/day cap. If a pathological loop appears, clause 7's disambiguator makes it visible as a run of
  numbered copies rather than silent churn.
- **A7** — The clause 1 pre-commit read is a `files.get` (5 units) on a field-restricted mask, not a
  `files.list`.

## Decisions (formerly open questions)

Settled 2026-08-15 (`docs/reviews/decisions-SCR-0017.md`).

- **Which colour carries a conflict? `--bad`**, one colour across the Finder needs-attention badge and
  the menu-bar pill. `menubar-conflicts.html` uses `pill-lamp` and needs the edit; `DESIGN.md` does
  not change — the lamp is reserved for materialization, and spending it on a conflict spends the one
  thing that means something.
- **Does the product need a real diff? No**, not as specified. Compare reveals both files in Finder
  and stops there. This is not held open pending field frequency: a diff is a different product
  surface, and `DESIGN.md`'s rule is already that a conflict is not resolved by choosing — both
  versions survive and the user deletes one.
- **Does the system re-fetch after a conflict write? Yes.** It unlinks the *clone URL* when the
  completion handler returns and then calls `fetchContents` to pull the returned `contentVersion` and
  replace the on-disk bytes. AC1 and AC5 keep an assertion on that sequence rather than assuming it.
- **Case folding in the collision check.** The question was the wrong one. **The framework's
  collision check is case-insensitive — that is in the shipping header, not a forum post** — and
  whether Apple additionally folds NFC/NFD does not change what this spec must do, because our own
  disambiguation (SCR-0005 clause 6) runs first and is deterministic by `fileId`.
- **What happens on a name collision at create?** On a replicated extension the system **bounces**
  one item to a system-chosen name (`a.txt` → `a 2.txt`) and calls `createItemBasedOnTemplate`
  **again**. It does not present a replace sheet. Anything built expecting a sheet would wait for an
  event that never arrives.
- **Where does the sibling-name lookup read from?** SCR-0001's `items` table, keyed
  `(domain_id, parent_id)`. **No `files.list` on the conflict path** — a network call there would put
  a Drive round trip inside a rename.
- **Is there a deadline for the conflict upload?** **There is no numeric deadline in the SDK and this
  spec does not invent one.** The system grants time while content is passed and interrupts if
  progress stops. Writing a timeout we made up would produce a failure mode the framework does not
  have.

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
- **R7** — **The clause 8 ordering has no time bound.** Clause 8 holds the `modifyItem` completion handler
  open across a full Drive upload of the local clone, which for a large file is minutes. No documented
  deadline for a File Provider completion handler appears anywhere in the corpus, and none of the SDK
  headers cited by SCR-0005 supply one, so this spec cannot state a number without inventing it. The
  ordering itself is not negotiable — inverting it is R2, the data-loss bug — so the mitigation is not to
  return earlier but to bound the exposure: measure the handler's wall-clock hold against clone size on a
  live domain, and if the system times the handler out, the timeout surfaces as the clause 8 failure path
  (`localVersionConflictingWithServer`, local copy retained) rather than as a lost conflict copy. Until
  that measurement exists, the largest file this feature can conflict on is unbounded and untested.
  **Q6** is the measurement.
