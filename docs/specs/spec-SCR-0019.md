# spec-SCR-0019 — Keep Offline, for real: the shipping pin set

**ID:** SCR-0019 · **Surface:** macos · **Pipeline:** native / device-gated · **Priority:** P0
**Status:** In Review — built 2026-08-15 (see Progress)
**Brief:** `docs/features-to-triage/consumed/SCR-0019-shipping-pin-set.md`
**Mocks:** `design/mocks/html/menubar-pinned-roots.html`, `finder-preflight-alert.html`,
`settings-offline.html` (kept-offline list only — see "Where the mock cannot be built as drawn")
**Depends on:** SCR-0001 (the `pins` / `pin_membership` tables, plus one schema change this spec
names), SCR-0004 (domain), SCR-0005 (enumeration and working-set membership reasons), SCR-0006
(`fetchContents`), SCR-0008 (menu-bar surfaces and the host→extension control plane), SCR-0010
(the Keep Offline action and its pre-flight gate), SCR-0015 (the spike whose measurement refines
the defaults in A4/A5)

> **SDK verification, 2026-08-15.** Every File Provider claim below was read from the shipping
> headers under `$(xcrun --show-sdk-path)/System/Library/Frameworks/FileProvider.framework/Headers/`
> (`MacOSX.sdk`), not from `docs/deep-research/`. Where the corpus and the header disagree the header
> wins and the disagreement is recorded — the corpus has been wrong about this framework repeatedly
> (SCR-0008 on `globalProgress` idling at 0, SCR-0009 on decoration semantics, SCR-0015 on
> `NSFileProviderNamespacePolicy`), and in at least one case a spec followed it.

## Summary

The feature `docs/MARKETING-FEATURES.md` row 3 sells — a folder you chose is still there on a plane,
and after a reboot. Seven specs read or render the pin set; none writes it. This one does.

It owns three things the framework keeps strictly apart. **Retention** is declarative: a pin root's
item returns `NSFileProviderContentPolicy.downloadEagerlyAndKeepDownloaded`, descendants stay
`.inherited`, and that policy — not any call — is what makes the subtree non-evictable. **Fill** is
ours: the header states outright that no call downloads a directory recursively, so a pin is a
durable, resumable, cancellable commitment held in SCR-0001's store, driven item by item, with
progress counted from what the system reports materialized. **The pin set** is the queryable record
every other surface reads: membership with a reason, per-root counters, and the pinnable-size figure
SCR-0010's pre-flight renders — a different quantity from SCR-0001 R17's pinned *occupancy*.

Keep Offline is never the mirror image of Free Up Space, and no requirement here is written as
though it were.

## Context & evidence

**The retention half is declarative, and it is the only mechanism for it.**
`NSFileProviderItem.h` on `NSFileProviderContentPolicyDownloadEagerlyAndKeepDownloaded`: *"Download
this item eagerly (i.e before it is read.) Keep downloading remote updates eagerly. **Prevent
eviction on low disk pressure and other triggers.**"* The same header deprecates the old route —
`NSFileProviderItemCapabilitiesAllowsEvicting API_DEPRECATED("use NSFileProviderContentPolicy
instead", macos(11.0, 13.0))` — so the content policy is the only supported way to make an item
non-evictable. SCR-0016 clause 12 and its A2 both rest on that, and this spec is what makes them
true.

**The fill half has no primitive, stated first-party.** `NSFileProviderManager.h` on
`requestDownloadForItemWithIdentifier:requestedRange:completionHandler:`: *"This method cannot be
used to download directories recursively. When invoked on a dataless directory, it will trigger an
enumeration of the directory, causing a materialization of the directory one level down only. All
the children of the directory will remain dataless after the enumeration."* Against `evictItem`,
which *"recursively evicts the directory's content"*, that is `DESIGN.md`'s asymmetry in Apple's own
words rather than `SYNTHESIS.md`'s paraphrase of it. Both routes are sanctioned together —
`NSFileProviderReplicatedExtension.h`: *"If the provider wishes to force materialization of a given
item, the provider should use `-[NSFileProviderManager requestDownloadForItemWithIdentifier:
requestedRange:completionHandler:]`, or configure the `-[NSFileProviderItem contentPolicy]`."*

**The eager policy's only documented automatic trigger is a move-in, not a policy change.** The
header sentence is *"When an item with the inherited policy is **moved into** a folder with this
policy, the system will automatically schedule a download."* Nothing in the header says the system
materializes an **already-enumerated** subtree when its root's policy changes. `claude-local.md`
§2.2 argues it does — *"mark the folder `.downloadEagerlyAndKeepDownloaded`, mark descendants
`.inherited`, persist the pin in your own database, and let the system drive materialization at its
own pace"* — but that report labels the load-bearing sentence `<INFERENCE>` in its own markup, and
the header does not carry it. This is SCR-0015's gate zero, unanswered. D1 decides what to build
while it stays unanswered.

**`contentPolicy` is a read-only, optional property on the item — there is no setter.**
`NSFileProviderItem.h`: `@property (nonatomic, readonly) NSFileProviderContentPolicy contentPolicy`,
declared after the protocol's `@optional` marker. A pin is expressed by what our item objects
*answer*, so pinning is a store write plus a republication, never an API call against the system.
`.inherited` is *"the default policy on every item other than the root"*, so descendants need no
write at all.

**A replicated extension publishes a changed item by signalling the working set, and only the
working set.** `NSFileProviderManager.h`: *"When using NSFileProviderReplicatedExtension, only call
this method with NSFileProviderWorkingSetContainerItemIdentifier. Other container identifiers are
ignored."* Two consequences. First, the working-set membership reason `pinned` (SCR-0005 clause 20)
is not bookkeeping — it is the mechanism, because an item outside the working set has no channel
through which a policy change reaches the system, and a dataless pin root need not be in the working
set for any other reason. Membership is written *before* the signal. Second, this **contradicted
SCR-0005 clause 19 and its acceptance criterion**, which signalled once per affected parent container
and then the working set; Scrim's extension is an `NSFileProviderReplicatedExtension` (SCR-0006
clause 1), so those per-parent signals are ignored. Escalated in R6.

**Progress cannot come from the system.** `globalProgress(for:)` is domain-wide and additive —
*"If new operations of the matching kind arrive while the global progress is already ongoing, they
will just be summed to the existing global progress"* — with no per-container scope, and SCR-0008
already records from the same header that it idles at `1` and `finished` rather than zero. There is
no system-supplied per-root completion, which is why SCR-0008 clause 17 counts items done over items
known and renders `—` for a root whose subtree is not yet enumerated. This spec produces those
counters.

**Pinned occupancy is not pinnable size.** SCR-0001 R17 answers "what is pinned and what does it
occupy" with resident local bytes. `finder-preflight-alert.html` asks the opposite question —
*"This downloads 2,410 files — 41.8 GB"* — about bytes that are not resident yet. For a freshly
pinned root R17 returns 0 while the pre-flight must return 41.8 GB. Conflating them is what made
SCR-0010's AC9 unfalsifiable; R23–R26 own the second quantity.

**Why four acceptance criteria moved here.** `docs/reviews/review-SCR-0010.md` finding 8: AC10's
"leaves the pin set unchanged", AC11's "leaves the pin set and the download queue unchanged", AC15
and AC9's "same byte and item counts the pin set computes" all compared an empty pin set with itself
and would have gone green the day the fixture was written. The rule that follows binds every
criterion in this spec: **an assertion that something is unchanged ships only alongside a positive
control in the same test that must have changed.** A criterion that cannot fail while the feature is
missing is not a criterion.

**Design.** `DESIGN.md`: eviction recurses and download does not, so *"Keep Offline is a tracked
commitment: a pre-flight size warning, progress, durable resume across a restart"*, and the two
*"are not siblings and must never be styled as a pair"*. Copy is about the user's Drive and this Mac,
never our sync engine; rate limiting is normal operation and not an error; buttons name the outcome.
`menubar-pinned-roots.html` states the product promise this spec has to make true: *"Pinning is
recorded before anything downloads, so an interrupted folder resumes where it stopped rather than
starting again."*

### Where the mock cannot be built as drawn

`settings-offline.html` carries a control reading **"When a pinned file changes in Drive — Download
the new version straight away / Wait until I open it"**. The second option is not expressible. The
eager policy is a single behaviour: it prevents eviction *and* keeps downloading remote updates
eagerly, in one sentence of the header. `.downloadLazily` allows eviction and still *"Download[s]
remote content updates eagerly if this file is not dataless"*.
`.downloadLazilyAndEvictOnRemoteUpdate` does defer the download — by evicting the local copy on
remote update, which is precisely the offline guarantee the feature sells. No policy keeps a file
both non-evictable and stale until opened. D6 ships the eager behaviour unconditionally and asks
that the mock row be redrawn; the Settings surface's own spec owns the redraw, as SCR-0016 Q1
already establishes for the cache-limit hint on the same screen.

## Requirements

**Ownership and process boundaries**

1. The pin engine shall live in the File Provider extension, over the UI-free `AppCore` SPM target,
   and shall be the single writer of the `pins` and `pin_membership` tables for a domain. No other
   process writes them (SCR-0001 R4).
2. Pin and unpin requests shall reach the engine as durable `pinRoot` / `unpinRoot` rows in
   SCR-0001's `commands` table, from every entry point without exception: the Finder action's
   FileProviderUI controller (SCR-0010), the menu-bar pinned-roots section (SCR-0008 clause 5a) and
   the Settings kept-offline list. A command enqueued while the extension is not running executes
   when it next runs (SCR-0001 R13), which is the cheapest available half of the durability claim.
3. The FileProviderUI extension is a third process and holds a **host-role** store handle: it may
   write the command table and read everything else, and it may not write the pin set. SCR-0001 R4
   names the split as host-role versus extension-role but was written when the host app was the only
   host-role process; that the FPUI extension joins that role is a clarification this spec needs and
   SCR-0001 owns.
4. No surface may treat a pin as applied because a command was enqueued. Applied state is read back
   from the `pins` row the engine wrote, so a queued-but-unexecuted pin renders as queued.

**Applying and clearing the policy**

5. On every item it returns, the extension shall answer `contentPolicy` as: the domain root →
   `.downloadLazily`; an item that is a pin root → `.downloadEagerlyAndKeepDownloaded`; every other
   item → `.inherited`. Descendants of a pin root are never written individually, because
   `.inherited` is the framework default for them.
6. Executing a `pinRoot` command shall, in one store transaction, insert the `pins` row, insert the
   pin root's `pin_membership` row, and write the item's `pinned` working-set membership reason
   (SCR-0005 clause 20); it shall then call
   `signalEnumerator(for: .workingSetContainerItemIdentifier)`. Signalling any other container
   identifier is prohibited: the header states a replicated extension's other identifiers are
   ignored, and a spec that signals them looks correct while doing nothing. **This is a correction
   to SCR-0005 clause 19 and to its acceptance criterion, escalated to that spec and **fixed there on 2026-08-15** — clause 19 and AC7 now signal the working set only; this feature does
   not silently diverge from a spec it depends on.**
7. The membership write shall precede the signal in that transaction order, because an item that is
   not in the working set has no channel by which the changed policy reaches the system.
8. An item leaves the working set only when no membership reason remains (SCR-0005 clause 20). This
   feature writes and clears `pinned` and no other reason, and may not remove a membership row that
   another reason still holds.
9. Pins may overlap. Membership is keyed `(pin_root_id, file_id)`, so an item covered by two roots
   holds two rows and leaves the pin set only when both are cleared. Pinning a folder already
   covered by an existing pin records a second, independent root rather than being folded into the
   first — SCR-0009 AC8 requires exactly this shape, and unpinning an ancestor must not silently
   discard a descendant the user chose separately.

**The commitment and its durable state**

10. A pin shall be recorded before any byte is requested. The `pins` row is the commitment; the fill
    is its execution. An interrupted fill resumes from the store and never restarts
    (`menubar-pinned-roots.html`).
11. Each `pin_membership` row shall carry a per-item state drawn from a closed set —
    `pendingEnumeration` (a folder whose children are not yet known), `pendingDownload`, `requested`,
    `materialized`, `skippedWorkspaceDoc`, `failed` — plus the item's known byte size where one is
    known, and a last-transition timestamp. **This is a schema change to SCR-0001's
    `pin_membership`, which today carries membership only.** It is a forward-only migration under
    SCR-0001 R14, owned by SCR-0001; this spec names the columns and does not add them by side
    effect. It is deliberately not a new queue table: resume is then "read the non-terminal
    membership rows", one representation rather than two that can disagree.
12. Every state transition shall be committed in the same transaction as the work that caused it, so
    a kill between enqueueing an item and recording it can neither lose nor duplicate it
    (SCR-0015 R9's discipline, promoted).
13. A membership row shall reach `materialized` only through reconciliation against the system's own
    materialized set — `materializedItemsDidChange` plus `enumeratorForMaterializedItems`, the loop
    SCR-0005 clause 21 owns — never from a transfer's own reported success. What the system holds is
    the authority for what is kept offline; a transfer we believe succeeded is a belief.
14. Reconciliation is bidirectional: an item the system reports evicted while its pin is still in
    force returns to `pendingDownload` and is requested again. This is the path that survives macOS
    evicting under urgent disk need, and it shall emit no error record and no user-facing alarm
    (`DESIGN.md`: automatic eviction is normal operation).
15. Items entering a pinned subtree after the pin — a Drive-side create or move landing under a pin
    root, seen by SCR-0005's delta loop — shall join that root's membership and be filled. A pinned
    folder that silently stops covering its new contents is not the feature the row sells.

**Fill**

16. The fill shall drive discovery through the system, not around it: for a folder in
    `pendingEnumeration` the engine calls
    `requestDownloadForItem(withIdentifier:requestedRange:)` on the **folder**, whose documented
    effect is to *"trigger an enumeration of the directory, causing a materialization of the
    directory one level down only"*. Children become known to the system and to us through our own
    enumerator serving that container, at which point their membership rows are written. The
    completion handler of that call reports only that the request was acknowledged, and shall never
    be read as enumeration having finished.
17. For a blob in `pendingDownload` the engine calls the same method with the full-file range
    (`NSMakeRange(NSNotFound, 0)`) and moves the row to `requested`. The system then calls
    `fetchContents` (SCR-0006); this feature adds no second download path and no second Drive client.
18. The engine shall never issue a download request for an identifier the system does not yet know.
    Discovery through clause 16 is what establishes that it does — *"The system learns of items
    through enumerations"* (`NSFileProviderReplicatedExtension.h`).
19. Outstanding non-terminal requests per domain shall be bounded (A4) and refilled as rows reach a
    terminal state, and folder discovery shall run at a bounded concurrency (A4). The system's own
    `NSExtensionFileProviderDownloadPipelineDepth` (SCR-0006 clause 13) is left untouched; this bound
    sits above it and exists to keep our store and the system's queue bounded at 100,000 items.
20. Workspace-native items (`application/vnd.google-apps.*`) shall be recorded `skippedWorkspaceDoc`
    and excluded from both the numerator and the denominator of a root's completion, and reported as
    a separate count. Counting them in the denominator would make any folder containing one Google
    Doc permanently incomplete — a folder that never reads "Complete" is a bug the user reads as a
    broken pin. They are never failures (SCR-0011 owns their representation).
21. A fill run shall pause itself rather than fill the volume: when the next request would take free
    space below the reserve (A5), the run enters `pausedInsufficientSpace`, issues nothing further,
    surfaces that state, and resumes automatically when space returns. The pin is not cleared by
    this.
22. Drive rate limiting during a fill is normal operation: `403 userRateLimitExceeded` and `429` are
    handled by the backoff SCR-0005 clause 23 already owns, are represented as a non-fault class
    (SCR-0001 R12), and are surfaced as waiting rather than as failure (`DESIGN.md`). A run does not
    terminate on them.

**Pre-flight numbers**

23. This feature owns `pinnableSize(root)` returning the byte total, item count and Workspace-doc
    count that *would* be downloaded, together with an `isExact` flag. It is a different query from
    SCR-0001 R17's pinned occupancy and neither may be substituted for the other.
24. The query answers from the store where the subtree's enumeration coverage is complete, and
    otherwise runs a bounded listing pass — bounded by both wall clock and page count (A6) — before
    answering. Exceeding either bound returns the figures gathered so far with `isExact == false`,
    and they are then a **floor**, presented as at-least rather than as a total. No figure is ever
    predicted, extrapolated or averaged from a sample (`DESIGN.md`; SCR-0008 clause 17).
25. The warn and block thresholds are SCR-0010 A3's and are evaluated against the floor when
    `isExact` is false. A floor already over the block threshold blocks. A floor under it warns, and
    clause 21 is what catches the case where the true total turns out to be larger.
26. The pre-flight runs in the FileProviderUI extension and obtains any listing it needs through the
    File Provider extension's vended service
    (`NSFileProviderManager.getService(named:for:)` / `NSFileProviderServicing`, the caller→extension
    mechanism SCR-0008 already defines and which runs in the direction this needs). Where the service
    is unreachable, the store-only figure is returned with `isExact == false` rather than a network
    call from a second process. This deliberately avoids SCR-0010 Q7's extension→host gap, which
    points the other way.

**Progress**

27. Per-root progress shall be counted from the store as items materialized over items known, with
    the denominator allowed to grow as discovery proceeds. No progress figure is derived from
    `globalProgress(for:)`, which is domain-wide and additive and cannot be scoped to a root.
28. A root whose subtree has not begun enumeration exposes a state and no total; SCR-0008 clause 17
    renders it `Queued` and `—`. The engine shall never emit a placeholder byte total to make a bar
    move.

**Unpin**

29. Executing `unpinRoot` shall, in one transaction, delete the `pins` row, delete that root's
    `pin_membership` rows, and clear the `pinned` working-set reason on items no other pin root
    covers; then signal the working set so the system re-reads items whose effective policy has
    changed back to `.inherited`. Local bytes are **not** deleted — unpinning ends a commitment, it
    does not reclaim disk (that is SCR-0016, invoked separately).
30. `clearPin(root:)` shall be exposed to SCR-0016 clause 11 and shall call its completion only after
    the working-set signal and a `waitForStabilization` have returned, so the system has caught up
    with the provider's change before `evictItem` runs. Without that ordering every descendant is a
    `nonEvictable` blocker and SCR-0016's report is meaningless. If a `nonEvictable` blocker appears
    anyway, SCR-0016's re-drive loop degrades the run; nothing here may assume stabilization is a
    guarantee.
31. Cancelling a fill is not unpinning. Cancel stops requesting and leaves the pin, its membership
    and every already-materialized item in place; the root reports as paused. Only `unpinRoot`
    removes the commitment.

**Surfaces, copy and docs**

32. This feature renders nothing. It supplies the pin set, per-root counters, `pinnableSize` and run
    state to SCR-0008 (menu bar), SCR-0009 (decoration), SCR-0010 (action and pre-flight) and the
    Settings surface.
33. The states it supplies follow `DESIGN.md`: a paused, rate-limited or reserve-blocked run is a
    state and not a fault, and no state name it hands a surface may imply that Keep Offline and Free
    Up Space are opposites.
34. Nothing in this feature enforces a per-account limit on how many roots may be pinned.
    `MARKETING-FEATURES.md` states plainly that its tier column is "a working hypothesis for internal
    planning" with no evidence behind it; a licence gate built to an unevidenced hypothesis is
    harder to remove than to add (D7).
35. When this feature merges, `docs/MARKETING-FEATURES.md` row 3 shall be corrected in the same
    change: its status names SCR-0019, and its proof column names the durable fill queue alongside
    the content policy, because the policy alone does not fill a subtree and the row is read as
    public copy.

## Acceptance criteria

Every criterion asserting that something is *unchanged* carries a positive control in the same test
that must have changed. A criterion that would pass against an empty pin set is not shipped.

- **AC1** — [SPM] Item construction, table-driven: the domain root's item answers `.downloadLazily`;
  a pin root's answers `.downloadEagerlyAndKeepDownloaded`; a descendant of a pin root and an
  unrelated item both answer `.inherited`. The same table asserts that after `unpinRoot` the former
  pin root answers `.inherited`, so the eager value cannot be a constant.
- **AC2** — [SPM] Executing `pinRoot` against a signalling spy: exactly one
  `signalEnumerator(for:)` call is made, its argument is the working-set container identifier, and
  the `pinned` membership row was committed before the call. A test asserting only "a signal
  happened" is insufficient — the argument is the whole finding (R6).
- **AC3** — [SPM] Over a fixture subtree whose true totals come from a committed manifest (A2):
  `pinnableSize(root)` returns the manifest's byte total and item count with `isExact == true`, both
  non-zero, and the same assertion compares it against SCR-0001 R17's pinned-occupancy figure for the
  same root and requires them to **differ** — occupancy is 0 before any fill. This is the moved half
  of SCR-0010 AC9 and it now fails against an empty pin set.
- **AC4** — [SPM] Paired block-threshold test (moved SCR-0010 AC10). Same fixture, one test, two
  branches: under the warn threshold, `pinRoot` writes one `pins` row and N > 0 membership rows and
  issues download requests; over the block threshold, it writes zero rows and issues zero requests.
  The negative branch is asserted only against the positive branch's non-zero counts, so an engine
  that writes nothing fails.
- **AC5** — [SPM] Paired cancel test (moved SCR-0010 AC11). The confirmed path writes the pin set and
  enqueues work; the cancelled path leaves both byte-identical to their pre-invocation state, with
  the confirmed path's non-zero counts asserted in the same test.
- **AC6** — [SPM] Paired multi-item aggregate test (moved SCR-0010 AC15). A synthetic 3,000-item
  selection where no single item crosses the warn threshold: the aggregate crosses it and the warn
  branch is taken; the same selection scaled past the block threshold schedules nothing. Both
  branches assert against the aggregate the pin set computed, not against a literal.
- **AC7** — [SPM] Discovery drives through the system: given a two-level fixture, the engine issues a
  `requestDownloadForItem` for the folder before any request for a child, and issues no request for
  any identifier the fake manager has not yet enumerated (R18). The fake fails the test on a request
  for an unknown identifier rather than returning an error the engine could swallow.
- **AC8** — [SPM] A membership row reaches `materialized` only through the materialized-set
  reconciliation. Driving a transfer to reported success without a corresponding materialized-set
  entry leaves the row at `requested`; feeding the reconciliation the entry moves it. The reverse
  direction is asserted in the same test: an entry disappearing from the materialized set while the
  pin holds returns the row to `pendingDownload` and re-requests it, with no error record written
  (R13, R14).
- **AC9** — [SPM] Durable resume. A fill is driven to ~50% against a fake manager, the engine is torn
  down without a graceful shutdown, and a fresh engine is constructed over the same store file: it
  resumes from the non-terminal rows, no row regresses from a terminal state, no already-terminal
  item is requested a second time, and the pin set is non-empty at both ends. The no-duplicate
  assertion counts requests per `fileId` across both engine lifetimes.
- **AC10** — Device-gated, recorded once (the marketed half of AC9). Pin a folder on a live domain,
  reboot the Mac, and assert the root's pin, its membership counts and its completion figure are
  unchanged after login and that the fill continues. Recorded as a measured result with a written
  outcome, following SCR-0016 AC12(b)'s precedent — a reboot is not an automatable gate.
- **AC11** — [SPM] Reserve floor: with free space reported one byte above the reserve, the run issues
  requests; with it below, the run issues none, reports `pausedInsufficientSpace`, keeps the pin, and
  resumes issuing when the injected free-space figure recovers (R21).
- **AC12** — [SPM] Workspace docs: a fixture whose subtree is one blob and one
  `application/vnd.google-apps.document` reaches **Complete** with a skipped count of 1, no failure
  row, and zero download requests for the doc (R20). A denominator that includes the doc fails this.
- **AC13** — [SPM] Overlapping pins: pin A, then pin its descendant B, then unpin A. B's `pins` row,
  its membership and its `pinned` working-set reason survive; every item covered only by A loses the
  reason and leaves the working set. The fixture must contain at least one item in each category and
  the test asserts both counts are non-zero (R9, R29).
- **AC14** — [SPM] `clearPin(root:)` calls its completion only after both the working-set signal and
  `waitForStabilization` have returned, asserted by ordering spies; and the pin set is empty for that
  root at completion while the local bytes fixture is untouched (R29, R30).
- **AC15** — [SPM] Growth after the pin: feeding the delta loop a create landing under a pinned root
  adds a membership row for it and issues a request; feeding it a create outside every pin root adds
  none. Both halves in one test (R15).
- **AC16** — [SPM] Progress is counted: with 412 of 980 known items materialized the root reports
  412/980; with discovery incomplete the denominator grows across two reconciliation passes and never
  shrinks below the materialized count; a root with no enumeration reports its state and a nil byte
  total. No assertion in this test reads `globalProgress` (R27, R28).
- **AC17** — [SPM] Command-driven entry: `pinRoot` and `unpinRoot` written to the command table by a
  **host-role** handle are executed by the engine and acknowledged, and a host-role handle attempting
  a direct `pins` write fails to compile — asserted through the existing
  `scripts/check-host-role-negative-compile.sh` fixture rather than at runtime (R1, R3).
- **AC18** — Device-gated, one session: pin a folder in Finder, confirm the pre-flight, and assert
  the kept-offline decoration appears (SCR-0009 AC7), the subtree materializes, and a subsequent
  `evictItem` on the root without unpinning fails `nonEvictableChildren` — which is the observable
  proof that the eager policy reached the system.

## Out of scope

- The Keep Offline menu item, its activation predicate, the FPUI controller and the plist pre-flight
  declaration (SCR-0010). This spec supplies the numbers that controller renders and the commands it
  enqueues.
- Rendering the pinned-roots section, its completion figures or the storage panel (SCR-0008);
  the kept-offline decoration (SCR-0009).
- Eviction of any kind, including the cache ceiling and the automatic-eviction explanation
  (SCR-0016). Unpinning frees nothing.
- `fetchContents` itself, its staging, progress, integrity gate and error classification (SCR-0006).
- Enumeration, the delta loop, backoff, and the working-set membership table's schema (SCR-0005);
  this spec writes one reason into it.
- The `pin_membership` state columns as a migration (SCR-0001 owns schema and migrations; R11 names
  the columns).
- The Settings → Offline screen as UI, including the redraw D6 asks for.
- Error classification and the attention list (SCR-0018); this feature supplies states, not classes.
- Any licence or tier gate on the number of pinned roots (R34, D7).
- Deciding between SCR-0015's arms on measured evidence. D1 decides what ships now; the spike's
  numbers refine A4/A5 and can reverse D3, not D2.

## Assumptions

- **A1** — The extension is an `NSFileProviderReplicatedExtension` (SCR-0006 clause 1). Every
  signalling claim here depends on it; a non-replicated extension would restore per-container
  signalling and change R6.
- **A2** — Fixture subtrees for AC3–AC6 come from a committed manifest whose byte and item totals are
  recorded independently of the code under test, following SCR-0015 R3. A test that computes the
  expected total with the same code that produces it asserts nothing.
- **A3** — SCR-0005 will add `webViewLink` and the enumeration coverage state this feature reads
  (per review-SCR-0010's Q8 disposition); coverage completeness for R24 is derived from SCR-0005's
  per-container enumeration records, not re-derived here.
- **A4** — Initial bounds: 2 concurrent folder discoveries and 64 outstanding non-terminal download
  requests per domain. The first is SCR-0015 A4's stated starting point; the second is ours. Both are
  constants in one place and are run parameters, not product promises — SCR-0015's measurement is
  what turns them into evidenced numbers.
- **A5** — The reserve floor is 10 GB free, reusing SCR-0010 A3's block threshold so a pre-flight that
  said it would fit and a run that stops for space cannot disagree about the same number.
- **A6** — The pre-flight listing bound is 5 seconds of wall clock or 25 `files.list` pages,
  whichever comes first. 25 pages is ~2,500 quota units against a 325,000/min per-user ceiling
  (`SYNTHESIS.md`), so the bound is about the user waiting in front of a modal, not about quota.
- **A7** — `waitForStabilization` needs no `com.apple.developer.fileprovider.testing-mode`
  entitlement: it is declared in `NSFileProviderManager.h` with no entitlement note, while the
  entitlement requirement is stated in `NSFileProviderTesting.h` for the APIs declared there. If a
  device test shows otherwise, R30 falls back to signalling plus SCR-0016's re-drive loop absorbing
  the blocker.
- **A8** — `.downloadEagerlyAndKeepDownloaded` and `requestDownloadForItem` are both macOS 13.0+
  (`FILEPROVIDER_API_AVAILABILITY_V5_0`) against a macOS 14.0 deployment target, so no availability
  guard is required and none is written.

## Decisions

- **D1 — Ship the policy for retention *and* our own durable fill, rather than either alone.**
  *Reasoning:* only the content policy prevents eviction, so it ships whatever the spike concludes;
  and the header documents automatic scheduling only for items *moved into* an eager folder, never
  for an already-enumerated subtree whose root's policy changed. *Cost if wrong:* if gate zero comes
  back positive and the system fills aggressively, the fill queue is redundant work — but it is
  idempotent, since clause 13 takes materialization from the system's own set and an item already
  materialized is never requested. Betting the other way and being wrong ships the marketed row
  doing nothing. The costs are not symmetric, so the bet is not either.
- **D2 — The pin set is authoritative and lives in SQLite, never in an xattr.** *Reasoning:* Apple's
  own pinning keeps state in `com.apple.fileprovider.pinned` and, per Oakley via `claude-local.md`
  §2.2, cannot be totalled without an exhaustive scan; `menubar-pinned-roots.html` promises real
  numbers. *Cost if wrong:* none identified — SCR-0001's tables already exist for it.
- **D3 — Discovery goes through `requestDownloadForItem` on folders, not a parallel Drive walk.**
  *Reasoning:* it is the header's documented way to make the system enumerate a directory one level
  down, and the system must know an identifier before it can be asked to download it. A second walk
  would also duplicate the quota accounting and backoff SCR-0005 owns. *Cost if wrong:* if the call
  proves unreliable as a trigger, discovery falls back to SCR-0005's enumeration directly and only
  the trigger changes; queue, states and resume are unaffected.
- **D4 — Membership rows carry fill state; no separate queue table.** *Reasoning:* one
  representation cannot disagree with itself, and resume becomes a single query over non-terminal
  rows. *Cost if wrong:* a very wide `pin_membership` row at 100,000 items; if that measures badly
  the state columns split into a sidecar keyed identically, with no change to the engine's contract.
- **D5 — The pre-flight may return a floor, and says so.** *Reasoning:* an exact total requires
  enumerating the subtree, the one thing that cannot happen inside a modal; `DESIGN.md` forbids a
  guessed figure and permits an honest partial one. *Cost if wrong:* a user pins something larger
  than the alert implied. Clause 21's reserve floor stops that becoming a full disk, and the root's
  own progress corrects the figure as discovery proceeds.
- **D6 — "Wait until I open it" for a pinned file is not shipped, and the mock row is wrong.**
  *Reasoning:* no content policy keeps an item non-evictable while deferring its updates; the
  closest, `.downloadLazilyAndEvictOnRemoteUpdate`, evicts the local copy and destroys the offline
  guarantee. *Cost if wrong:* a user who wants stale-but-present pinned files can only have them by
  dropping the eager policy and accepting that macOS may evict them — which is no longer Keep
  Offline. Better to remove the control than ship one that cannot mean what it says.
- **D7 — No limit on pinned roots.** *Reasoning:* `MARKETING-FEATURES.md` states its own tier column
  is an unevidenced working hypothesis, and pricing is explicitly undecided there. *Cost if wrong:*
  if the free tier does ship at one folder, a gate is added later against a pin set that has been
  unlimited — smaller and more reversible than shipping a limit users have organised around.
- **D8 — Unpin never deletes local bytes.** *Reasoning:* the two actions are not opposites
  (`DESIGN.md`), and a menu action that silently freed disk would make them one. *Cost if wrong:*
  a user who unpins and expects space back has to run Free Up Space; the copy names that.

## Risks

- **R-a — Gate zero is likely negative and D1 is built for it, but the reverse also has a cost.** If
  the system does fill eagerly, our requests and the system's scheduling interleave against Drive's
  per-user ceiling and could produce more 403/429 than either alone. Clause 22 keeps that as normal
  operation rather than failure, and A4's bounds are the throttle; SCR-0015's measurement is what
  sets them honestly.
- **R-b — SCR-0005 clause 19's per-parent signalling was ignored by the system. RESOLVED 2026-08-15:** clause 19 and AC7 now signal `NSFileProviderWorkingSetContainerItemIdentifier` only, and SCR-0009 clause 13 was corrected the same way. Kept here as the record of where the finding came from. Until that
  correction lands, a pin's policy change may not reach the system at all on a domain where the
  working-set signal was never the one being relied on. R6 is written to be right regardless, but
  this feature cannot make SCR-0005 right on its own, and a reviewer should check that escalation
  landed before accepting AC2 as sufficient.
- **R-c — `pin_membership`'s state columns are a migration against a merged spec.** SCR-0001 is
  merged; adding columns is a forward-only migration that must run from every released version. If
  that change stalls, this feature has no durable representation and the marketed claim cannot be
  built. It is the single hardest dependency here.
- **R-d — Reconciliation against the materialized set is a polling relationship.** SCR-0001 R18 warns
  that notifications may be missed and that consumers must be correct under a polling fallback. A
  root can therefore sit at 979/980 for a poll interval after it is actually complete. Rendering that
  as anything other than the counted truth (SCR-0008 clause 17) would be a lie in the other
  direction.
- **R-e — Scale.** A 100,000-item pin root is 100,000 membership rows and 100,000 request round
  trips. SCR-0001 R19 requires paginated bounded reads and A4 bounds the in-flight set, but
  enumeration throughput at that size is a known corpus gap (`SYNTHESIS.md`, "What nobody knows") and
  nothing here has been measured.
- **R-f — Most of the proof is off-device.** AC1–AC9 and AC11–AC17 run under `swift test` against
  fakes; that the eager policy actually reaches the system and actually prevents eviction is AC18,
  and that the commitment survives a reboot is AC10. Both are device-gated, and a green SPM suite is
  not evidence the marketed sentence is true.
- **R-g — The engine is a new writer on the busiest table set in the app.** Fill state transitions,
  reconciliation and the delta loop all write while SCR-0006's fetches run. SCR-0001's WAL
  discipline and short-transaction rule are what keep that safe, and clause 12's
  transition-with-work transaction must not be read as licence to hold a transaction open across a
  File Provider callback (SCR-0001 R15).

## Progress — built 2026-08-15

**Status:** In Review · branch `scr-0019-keep-offline` · gate green.
`pnpm install --frozen-lockfile` + `turbo run typecheck build --force` → 5/5 tasks, **0 cached**
(the cache is defeated deliberately; a replayed `typecheck` proves nothing about this diff).
`swift build` + `swift test` → **Executed 1030 tests, with 57 tests skipped and 0 failures**,
against a baseline measured in this worktree before any code was written (`d994a6e`) of
**992 / 54 / 0**. The 38 new tests are this feature's; the 3 new skips are `PinDeviceLaneTests`.
No test present at the baseline is absent here.

### Before this merges: the migration number is taken

This branch is cut from `d994a6e`, where the head schema was **v5**, so its migration is
`registerV6`. Main has since moved and **already has a `registerV6`** (SCR-0017's). Two migrations
sharing an identifier is not a merge nuisance — it is a corrupt sequence: two databases both
recording `user_version = 6` would carry different schemas depending on which build created them,
which is the exact failure `Migrations.swift` documents against `registerV1`. The number is decided
by landing order, so **renumber this one at merge**. Five sites, all greppable:

1. `SchemaVersion.head`
2. the `registerV6(&migrator)` call in `migrator()`
3. `registerV6`'s declaration and its `setSchemaVersion(db, 6)`
4. `Migrations.v6PinMembershipStates` — the frozen literal's name
5. `PinMembershipStateTests` — the `XCTAssertEqual(version, 6, ...)` assertion and the two
   references to `v6PinMembershipStates`

Nothing else in the feature reads the number.

### Where it lives

| Layer | Files |
| --- | --- |
| Schema (SCR-0001's rules) | `Migrations.registerV6` — `pin_membership.state` / `byte_size` / `state_changed_at`, the CHECK frozen as `v6PinMembershipStates`, plus `pin_membership_on_domain_state` |
| Store surface | `Sources/SyncStore/PinModels.swift` (`PinMembershipState`, `PinTransitionOrigin`, `PinMembershipTransition`, `PinRootProgress`) and `PinStore.swift` (`applyPinRoot`, `clearPinRoot`, `addPinMembers`, `advancePinMembership`, the reads) |
| Pin engine | `Sources/AppCore/Pins/` — `PinEngine`, `FillRun`, `MaterializationReconciler`, `PinAdoption`, `FillClassifier`, `ContentPolicyResolver`, `PinnableSize`, `PinFillBounds`, `PinSeams`, `FileProviderPinSeams`, `PinPreflightService` |
| Emit path | `EnumeratedItem.contentPolicy` + the `isPinRoot` input; `DriveEnumerator.decorated` reads `pins` once per page |
| Growth | `DeltaLoop` adopts each applied batch into the roots covering its parents (R15) |
| FPUI | `ActionViewController` — the selection's `isPinned` now reads `pin_membership`, the pre-flight's figures are recursive, and `refinePreflight` replaces the floor with the vended service's exact figure |

### Acceptance criteria

| AC | State | Where |
| --- | --- | --- |
| AC1 the three content-policy cases | met | `ContentPolicyTests` — three *distinct* values, asserted through `DriveEnumerator.decorated`, and the former pin root answers `.inherited` after an unpin so the eager value cannot be a constant |
| AC2 one signal, working set, after the membership write | met | `PinEngineTests` — the store is read *inside* the signal call, because reading it afterwards passes against an implementation that signalled first |
| AC3 `pinnableSize` vs pinned occupancy | met | `PinnableSizeTests` — manifest totals written by hand (A2), and the two figures required to differ |
| AC4 paired block threshold | met | `PinEngineTests` — the blocked branch's zeros asserted against the confirmed branch's counts |
| AC5 paired cancel | met | `PinEngineTests` — unconfirmed warn writes nothing; confirming the same selection writes, in the same test |
| AC6 3,000-item aggregate | met | `PinEngineTests` — no single item near the threshold, the aggregate over it, both branches against the computed figure |
| AC7 discovery through the system | met | `FillRunTests` — the fake fails the test on an unrequestable identifier rather than returning an error the engine could swallow |
| AC8 `materialized` only from the system | met | `MaterializationReconcilerTests` — written as the negative; the store *refuses* a `.fill` transition into `materialized`, so the rule survives a rearrangement of the engine |
| AC9 durable resume | met | `FillRunTests` — a fresh handle over the same store file, no regression from a terminal state, and per-identifier request counts across both lifetimes |
| AC10 survives a reboot | **[device] unrun** | `PinDeviceLaneTests` — skipped with what it needs; the durable half is AC9 |
| AC11 reserve floor | met | `FillRunTests` — the pause is a state and writes no error row; a second test proves the item's own size is counted against the floor |
| AC12 Workspace docs leave both sides | met | `FillRunTests` — Complete with a skip count of 1, plus the control whose denominator is one larger |
| AC13 overlapping pins | met | `PinEngineTests` and `PinMembershipStateTests` — both categories non-zero, asserted separately |
| AC14 `clearPin` ordering | met | `PinEngineTests` — one ordering log; the local bytes fixture is untouched |
| AC15 growth after the pin | met | `FillRunTests` — both halves in one test |
| AC16 progress is counted | met | `PinProgressTests` — 412/980, a growing denominator, and nil rather than 0 for a root with no enumeration. No assertion reads `globalProgress` |
| AC17 host-role command path | met | `PinEngineTests` (runtime) and `scripts/check-host-role-negative-compile.sh` (compile) — the fixture now also names the four pin-set writers |
| AC18 non-evictable on device | **[device] unrun** | `PinDeviceLaneTests` — and the skip records that `nonEvictableChildren` names offenders by URL and is capped, so the assertion must be about refusal rather than about a complete list |

### Where the build diverges from the plan, and why

- **The transition table lives in `SyncStore`, not `AppCore/Pins`.** The plan put
  `PinMembershipState` in the engine; it is enforced at the single write point instead, which is
  what makes "a fill cannot write `materialized`" a property of the store rather than a rule call
  sites are asked to remember. `AppCore/Pins/FillClassifier.swift` holds the part that is genuinely
  the fill's: which state a newly discovered member starts in.
- **Exactness is earned by the walk, not read from a coverage record.** A3 assumed SCR-0005 would
  record per-container enumeration coverage. It does not — `sync_status` counts containers for the
  whole domain — and a folder with no child rows is indistinguishable from one nobody listed. So
  `PinnableSize` marks a figure exact only when its bounded walk completed, and `StorePinnableSize`
  is *always* a floor. This is the stricter of the two readings.
- **Discovery adopts children of folders in `requested` or `materialized`.** Only `requested` is a
  race with reconciliation: the system reports a folder materialized once its contents are listed,
  so a reconciliation landing between two fill passes would move the folder out of `requested` and
  its children would never be adopted — a pinned folder that quietly covers nothing.
- **`prepare(forAction:)` shows the floor first and refines it.** R26's exact figure comes over XPC
  and the framework entry point is synchronous, so the sheet goes up with the store's recursive
  floor and is replaced when the service answers. An unreachable service leaves the floor, which is
  the fallback R26 already names.

### What a reviewer should not read as covered

A green suite here is not evidence that the marketed row is true (R-f). Everything above runs
against fakes: that `contentPolicy` is read by the system at all, that it prevents eviction, and
that the commitment survives a reboot are AC18 and AC10, and both are unrun. The XPC service's
reply-block shape (four scalars) also compiles but has never carried a message.
