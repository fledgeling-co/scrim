# plan-SCR-0017 — Never overwrite

**Spec:** `docs/specs/spec-SCR-0017.md` (B1, B2 and Q1–Q6 settled 2026-08-15 in
`docs/reviews/decisions-SCR-0017.md`) · **Surface:** macos · **Mocks:** `finder-conflict-copy.html`,
`menubar-conflicts.html`
**Depends on:** SCR-0001 (`Conflict`, the `conflicts` table, `Command` — merged), SCR-0005
(`ItemMapping`, `NameDisambiguator`, `ChangeApplication` — in flight), SCR-0007 (`DriveWriting`,
`CloneStore`, `TransferJournal`, `LocalChangeCoordinator` — in flight), SCR-0008 (menu bar,
`CopyLint`), SCR-0009 (`AttentionCause.openConflictOnOriginal`, already declared as a seam)

Framework claims below were read on 2026-08-15 from
`$(xcrun --show-sdk-path)/System/Library/Frameworks/FileProvider.framework/Headers/`, not from
`docs/deep-research/`.

## Shape

**The whole guarantee is an ordering inside a callback whose length the system controls, and the
only copy of the local bytes is a file the system unlinks the moment that callback returns.**
`NSFileProviderReplicatedExtension.h`, File ownership on `modifyItem`: the file at `url` "is owned by
the system and is unlinked after the completion handler is called." Conflict resolution, same method:
returning the server's `contentVersion` is what makes the system "subsequently call fetchContents to
retrieve the new contents and replace them on disk." So returning the server item *is* the act that
discards the user's bytes, and every millisecond before that return is the only window in which those
bytes can be made durable.

That pulls against everything else in this repo. The house keeps logic pure and outside the
extension; this feature's one irreversible outcome is a sequencing decision made inside it, under a
cancel the system can fire at any moment (Execution time: "The system will interrupt the call if it
stops making progress or if upload takes an unexpectedly long time. In that case, the system will
call `cancel` on the progress.").

**It resolves by making the data-loss state unconstructable rather than avoided.** The success arm of
the completion handler takes a `ConflictCopyReceipt` — a type only a Drive-confirmed `files.create`
can mint. There is no code path that returns the server item without one in hand, so R2 is a property
of the type system rather than of code review, the same move SCR-0004 made with a two-case
`DomainRemovalMode`. Every other exit — our upload failing, the system cancelling, the decision
table refusing — funnels into one failure arm that returns no item at all.

Around that, three things are pure and live in `swift test`: the verdict (clauses 1–3, 13), the name
(clauses 6, 6a, 7) and the swap plan (17a). The sequencer is the only assembly, and the only thing
that needs a device.

**Two header facts the spec does not carry, and both change the build.**

1. `NSFileProviderErrorLocalVersionConflictingWithServer` is documented as what a provider returns
   "when a modifyItem with the **failUploadOnConflict** policy fails" — and that option
   (`NSFileProviderModifyItemFailOnConflict`, macOS 26.0) is only ever passed if the extension
   declares `NSExtensionFileProviderSupportsFailingUploadOnConflict` in its Info.plist. So the plist
   key ships (below) to make our error the one the framework expects. But the retention clause 8
   depends on does **not** come from that code: it comes from the Error-cases rule that "Any other
   error … will be considered to be transient and will cause the modification to be retried." The
   consequence is a hard constraint on the failure arm — it must never return `excludedFromSync`,
   `notAuthenticated` or `cannotSynchronize`, all of which make the system back off instead, and
   `excludedFromSync` specifically has the system download the item and then call `deleteItem`.
2. `baseVersion` may carry `beforeFirstSyncComponent` in one or both components — the system's marker
   for "no version the extension ever assigned." Compared byte-wise against a computed
   `contentVersion` it always mismatches, so a naive clause 1 opens a conflict on a file that never
   diverged. It is a row in the decision table, not a branch at a call site.

## Files

**Add — `apps/macos/Sources/AppCore/Conflict/`** (pure except the last two; no FileProvider import
above `ConflictSequencer`)

| File | Holds |
|---|---|
| `ConflictCopyReceipt.swift` | the confirmed conflict copy: its Drive `fileId`, its committed name, the byte count Drive acknowledged. No public initialiser outside the confirmed-create path, so "return the server item" cannot be spelled without one |
| `ConflictDecision.swift` | the pure verdict. `(baseVersion components, remote contentVersion, local md5, remote md5, mimeType) → .proceedNormally / .metadataOnlyReconciliation / .conflict(ConflictCause)`. Clauses 1, 2, 3 and 13 are one table; `beforeFirstSyncComponent` and `application/vnd.google-apps.*` are rows in it. `contentVersion` is **read** from SCR-0005's `ItemMapping`, never re-derived here |
| `ConflictCopyName.swift` | clauses 6/6a/7. `(originalName, machineName, date, disambiguator) → String`, `en_US_POSIX` + host time zone pinned inside the function, sanitisation inside it too, extension boundary at the last dot. The case-insensitive canonical-equivalence predicate comes from SCR-0005's `NameDisambiguator`; this file states no second rule |
| `LocalChecksum.swift` | clause 2a. Streaming MD5 over the clone, cached by `(size, mtime, inode)`. No `Data(contentsOf:)` and no whole-file `Data` anywhere in the type — the same structural rule as SCR-0007's R14, checked by the same kind of source scan |
| `KeepMineSwap.swift` | clause 17a as a pure three-step plan plus an executor over SCR-0007's `DriveWriting`. The plan is a value, so AC14's invariant is asserted over steps rather than over a live Drive |
| `ConflictRecordWriting.swift` | the store seam: open a record, set and clear needs-attention, close on `didDeleteItems`, mark on trash, journal the swap step. Protocol + fixture double, so every record test runs without a domain |
| `ConflictSequencer.swift` | the ordering, and the only assembly: cancel any in-flight upload (clause 4) → decide → hash → name → upload the copy → receipt → record → complete. One failure arm for every exit, including the system's `Progress.cancel()` |
| `ConflictRowModel.swift` | `Conflict` → menu-bar row: original name, `both kept` pill (`--bad`), the conflict name in mono, the three actions. Pure; the closed-by-deletion row (clause 20a) is a variant of the same model |

**Add — `apps/macos/Sources/AppUI/MenuBar/ConflictsSection.swift`** — the list from
`menubar-conflicts.html`. Layout plus copy **keys**; every string lives in `Localizable.xcstrings`
so AC12's lint has an artefact, per SCR-0008's rule.

**Extends (owned elsewhere — do not redeclare)**

- **`Conflict` / the `conflicts` table / `ConflictResolution` (SCR-0001, merged).** Clause 14 needs
  seven columns the shipped table does not have: `parent_file_id`, `machine_name`,
  `local_modified_at`, `remote_modified_at`, `cause`, `closed_at`, `swap_step`; plus
  `closure_acknowledged_at` for clause 20a. `ConflictResolution` gains `closedByDeletion` — this is
  not the discard-a-side case SCR-0001's comment forbids, and the comment stays. **The column names
  are a trap worth pinning: `local*` is the side holding this Mac's bytes (the conflict copy) and
  `remote*` is the original identifier holding Drive's bytes.** Both files are visible locally, so
  the natural reading of `local_display_name` is the wrong one.
- **`CommandName` (SCR-0001, merged)** gains `keepMine` and `keepTheirs`. This is not a convenience:
  `HostStore` vends `enqueue(_:)` and no sync-state write at all, and `ExtensionStore` is the sole
  writer of conflict rows, so the menu bar cannot resolve a conflict itself. It records intent; the
  extension performs the renames. That is also what makes AC9 and AC14 assertable at store level.
- **`StoreReading` (SCR-0001)** gains a conflict lookup by `(domain_id, file_id)` matching either
  side — clause 15 and clause 20 both need it and `conflictPage` cannot answer it.
- **`LocalChangeCoordinator` (SCR-0007)** — its `.contents` branch calls `ConflictSequencer` before
  any `files.update`. Clause 4's cancel is SCR-0007 clause 22's mechanism, called, not reimplemented.
- **`ChangeApplication` (SCR-0005)** — its `StoreDelta` gains the conflict-close. Clause 20's trigger
  is the `didDeleteItems` signal, and the reparent-to-`.trashContainer` arm marks rather than closes.
- **`DecorationSource` (SCR-0009)** — the conflict leg it left as a seam is filled here;
  `AttentionCause.openConflictOnOriginal` already exists and is not renamed.
- **`CopyLint` / `MenuBarCopy` / `Localizable.xcstrings` (SCR-0008)** — AC12 widens the existing lint
  vocabulary. A second lint is how one surface ends up unchecked.
- **`Signing/Info-Extension.plist` (SCR-0004)** — `NSExtensionFileProviderSupportsFailingUploadOnConflict`.
- **`design/mocks/html/menubar-conflicts.html`** — `pill-lamp` → the `--bad` pill (B2). `DESIGN.md`
  is not amended.
- **`docs/TESTING.md`** — the conflict rows and the device lane.

## Order

1. **`ConflictCopyReceipt` and the completion signature, first — before any call site exists.** The
   only irreversible outcome in this feature is returning the server item early, and the cheapest
   moment to make that unspellable is while there is nothing to spell it with. Written after the
   sequencer, it is a refactor nobody does.
2. `ConflictDecision` and its table — the two ways to lose are a missed conflict (overwrite, R1/R2)
   and a false one (every atomic save duplicates the user's file, R3), and both are wrong rows.
3. `ConflictCopyName` (AC3, AC4).
4. `LocalChecksum` (AC2 layer a).
5. The SCR-0001 schema and `CommandName` delta. Before any row exists: a column set cannot be
   retrofitted once a shipped App Group database holds conflicts.
6. `ConflictSequencer` — clause 4's cancel, clause 8's ordering, clause 9's return (AC5, AC13).
7. `ConflictRecordWriting` plus the `ChangeApplication` close (AC10, AC11).
8. `KeepMineSwap` (AC9, AC14).
9. `ConflictRowModel`, `ConflictsSection`, the two lints, the mock edit.

## Tests (`Tests/AppCoreTests/Conflict/`, `Tests/AppUITests/MenuBar/`)

- **AC5 / R2 — write it first and never weaken it.** Stub the conflict-copy upload to fail at three
  points (session open, mid-chunk, finalise). Each time: the handler completes with no item and the
  local-version error, and the stored original's content-identity fields are byte-identical to their
  pre-attempt values. *Passes while broken:* the spec's own earlier wording, "no Drive write
  occurred" — the conflict-copy upload **is** a Drive write and is the thing being stubbed, so an
  implementation that opened a session, failed, and then PATCHed the original anyway satisfies it.
  Assert what survives, not what was sent.
- **The cancel path is the failure path.** Cancel the returned `Progress` mid-copy: exactly one
  completion, no item returned, the record left open, and no subsequent request on that session.
  *Passes while broken:* asserting only the record state — the header treats a missing completion as
  a crash and retries, so an implementation that never completes leaves a correct-looking row and
  uploads the file again.
- **AC2(a) — suppression.** Table over (same bytes, later mtime) and (same bytes, remote `version`
  advanced by a metadata-only change). *Passes while broken:* a fixture supplying no `md5Checksum`
  on either side — two nils compare equal, every row goes green, and the suppression never runs.
  The positive control is a differing-checksum row that **must** produce a conflict.
- **The `beforeFirstSyncComponent` row.** A base carrying it in either component takes the checksum
  test, and where the checksum cannot decide, the conservative arm (open a conflict, preserve). Cost
  of the conservative arm is one extra file; the other arm's cost is an overwrite.
- **AC3 — naming purity.** The literal expectation, extensionless and multi-dot inputs, disambiguator
  `2` inside the parenthetical, and clause 6a over a machine name with `/`, a control character,
  leading whitespace and 200 characters. Run the suite under `fr_FR` and assert the identical English
  month. *Passes while broken:* the English-only case on an English machine — locale is the hidden
  fifth input the pin exists to remove.
- **AC4 / AC6 — the collision predicate.** NFC and NFD forms of one name collide; `cafe` and `café`
  do not. Ten enumerations of an unchanged folder yield byte-identical names. *Passes while broken:*
  asserting distinctness alone, which any non-deterministic scheme satisfies.
- **AC13 — the upload race, as an ordering assertion.** With a session paused at a known chunk
  boundary, inject a remote change. Assert on the **ordered** request log that the `Progress` cancel
  and the terminal queue row both precede the first conflict-copy request. *Passes while broken:*
  asserting the two facts independently, which is true of an implementation that cancels afterwards.
- **AC10 — deletion semantics, driven through `StoreDelta`.** `didDeleteItems` on either side closes
  the record with no error; a `didUpdate` reparent to `.trashContainer` leaves it open and marked;
  the reverse reparent restores it. *Passes while broken:* closing on "the fileId no longer appears
  in this parent's page" — a trashed file still leaves its former parent's enumeration (SCR-0005
  AC12), so that implementation passes the delete half and silently clears needs-attention on a file
  the user can still restore.
- **AC14 — the swap invariant, over the plan.** After each of the three steps and after an injected
  failure at the second: two distinct non-empty names, every name drawn from
  {original, conflict, temporary}, the journal row naming the step reached, and the record
  **reopened**. *Passes while broken:* the spec's withdrawn guard that the original name is always
  occupied — step two vacates it by design, so no conforming implementation could pass.
- **AC8 — Workspace-native.** Call the entry point directly with
  `application/vnd.google-apps.document`: no record, no copy, zero Drive requests from this path, no
  checksum read. *Passes while broken:* asserting the absence of any `modifyItem` with `.contents`,
  which SCR-0011 clause 12 explicitly provides for and which passes by silence wherever SCR-0011 is
  not yet built.
- **AC7 — zero `files.update` from disambiguation**, asserted on the request log; and zero
  `files.list` on the whole conflict path (Q5), which is the same log.
- **AC11 — durability.** Every clause 14 field byte-identical across a store reopen, field by field,
  with a positive control that a mutated field is detected.
- **AC12 / AC15 — the two lints.** AC12 extends `CopyLint` over `Localizable.xcstrings` values only,
  so `signalErrorResolved(_:)` is excluded by construction rather than by an allowlist. AC15 is a
  repo-wide scan for "compare-and-swap", "atomic update", "conditional write" and "CAS" over this
  feature's sources, comments, log format strings, `docs/MARKETING-FEATURES.md` and `apps/web`, with
  the positive control the house scans carry — a scan that reads nothing reports a clean tree.

## Boundaries stubbed, and why

| Boundary | Protocol | What stays unverified until a device |
|---|---|---|
| Drive `files.create` / `files.update` | `DriveWriting` (SCR-0007) | that a conflict copy lands in the same parent, and that three sequential renames are observable in that order |
| The system's clone URL and its unlink timing | `CloneStore` (SCR-0007) + injected directory | that the clone survives long enough to hash **and** upload — the premise the whole ordering rests on |
| `Progress` cancellation from the Execution-time interrupt | our own recorder | nothing under `swift test` can make the system decide an upload is taking unexpectedly long |
| `NSFileProviderModifyItemFailOnConflict` and its plist key | — | whether the system passes the option at all on macOS 26, and how it treats the error when it did not |
| The subsequent `fetchContents` replacement (Q2) | — | the settle window AC1 and AC5 wait on; the header describes it, no test here observes it |
| Real application atomic saves | — | AC2 layer (b): TextEdit, Preview and one Office app against a live domain. This is R3's only real guard; synthesised writes cannot reproduce a checksum that is absent or stale for a class of files |
| Case-variant siblings in Finder | — | AC6's live half, and that no `filenameCollision` is raised |

## Carried decisions

B1's order (`md5Checksum` where Drive supplies one, else `headRevisionId`) and B2's `--bad` are
settled in SCR-0005 clause 5, SCR-0007 clause 16 and `decisions-SCR-0017.md`; neither is reopened,
and this plan derives no third formula.

**SCR-0005 clause 16 is read as it is written**, not as the out-of-family review summarised it:
permanent removal reports through `didDeleteItems(withIdentifiers:)` and a trash is a reparent
reported through `didUpdate(_:)`. The review inverted this; building to its summary would auto-close
records on trash, which clause 20 forbids. The delta-driven close is built to the spec text.

**There is no numeric upload deadline and none is invented.** The returned `Progress` includes the
conflict-copy upload, per the header's own requirement; a stalled upload is what the system cancels,
and that cancel is the failure arm. A size ceiling would be a failure mode the framework does not
have.

**The cancel arm returns SCR-0007's documented tuple**, `(nil, [], NO, NSUserCancelledError)`, rather
than the conflict error the decisions doc reaches for. The header specifies that tuple for a
cancelled `Progress`, SCR-0007 R22 already implements it, and the outcome clause 8 needs — no item
returned, local bytes retained, the modification retried — is identical either way, because both
land in the transient bucket. The conflict error stays on our own upload failures, which is where the
Info.plist opt-in makes it the code the framework expects.

`isDownloaded` and `isDownloading` are ignored on a replicated extension and appear nowhere in this
feature — not as evidence, not as mechanism. Clause 20a's "observable for one session" is a
`closed_at` plus a `closure_acknowledged_at` the host stamps when it first renders the closed row;
the row drops on the next host launch after that, so a closure that happens while the host is not
running is still seen once.

Case disambiguation stays SCR-0005's in full — emission, the `fileId` ordering key, and the
`createdTime` exclusion. This plan adds one thing to it and it is a test, not a rule: zero
`files.update`.
