# ORCHESTRATOR — Scrim remaining-work plan & ledger

**Status:** **Fleet complete — 20 of 20 merged.** Ledger and orchestrator drained; one clean
worktree; 1,312 XCTest tests, 68 skipped, 0 failures on `main`; web gate exit 0 with the turbo
cache defeated; visual gate exit 0 over 40 mocks.
**Updated:** 2026-08-15 09:45 — SCR-0020 merged, which is the one that made the other nineteen
reachable: before it, every long-lived coordinator was constructed at zero sites in `Sources/`,
nothing called `FileProviderDomainManager.add`, and the only `AccountRecordStore` conformance was
an in-memory dictionary the extension process could never see. There is now a composition root in
each process, an `accounts` table at schema v9, and a reachability test that fails when a
coordinator has no call site.

**Drained is not the same as finished, and the distinction is the point of the table below.**
Every merged row is *unit-level* evidence. The device lane is entirely unrun: SCR-0020's own AC7
and AC8, plus roughly 60 skips across the fleet, all wait on one signed, entitled,
domain-registered build, and no row here should be read as "works on a Mac" until they do. Nine
deferred children remain open and three more are parked with reasons; the sharpest open one is a
`forcingRefresh` flag that is accepted and silently ignored, so a thumbnail 401 retries into the
same 401 until the token expires on its own.

## How to resume
You are the fleet orchestrator (ship-fleet skill). Read this file top to bottom, reconcile
the ledger below against reality (`docs/features-to-triage/LEDGER.md`, `docs/specs/*`,
`git worktree list`, merged branches), correct drifted rows, then continue filling slots.

- **≤5 concurrent IMPLEMENTATION runners**, not ship-fleet's 8. A second fleet is armed in
  `~/Dev/hopper` in another session; it has been quiet for ~12h but would contend if it wakes.
  The cap exists for runners that hold a worktree, mutate shared files and queue a merge.
  **It does not bind read-mostly stages with disjoint writes**, and the pre-triage fleet in
  fact ran at 14 concurrent — `pipeline()` uses the Workflow tool's own cap
  (`min(16, CPUs-2)`), not this one. That was a discrepancy between what this file claimed
  and what ran, corrected here rather than after the fact: triage agents read shared context
  and each write exactly one `spec-<ID>.md`, so they cannot collide. Implementation runners
  can, and stay capped at 5.
- An item starts only when every "Depends on" ID has **merged**, not merely finished.
- Runners are Opus agents that invoke `ship-feature` and **stop before merge**. The
  orchestrator serializes finalization one branch at a time: rebase → gate → merge →
  worktree cleanup. This repo keeps `main` local — **do not push**.
- Serial-only shared writes: `LEDGER.md` (id allocation), this file (orchestrator is sole
  writer), `packages/design-tokens`, `DESIGN.md`.
- Context contract per agent: the brief + `docs/specs/spec-<ID>.md` + `docs/plans/plan-<ID>.md`
  + `DESIGN.md` + `docs/CODING_PRACTICES.md` + `docs/NEW_PROJECT_BEST_PRACTICES.md` + the
  item's deep-research docs **read in full**. Re-read all of them after any compaction.
- **codex lane availability at fleet start: UNAVAILABLE.** Probed at 2026-08-14 23:59 —
  `You've hit your usage limit … try again at Aug 20th, 2026`. The three out-of-family
  review gates (triage spec review, plan review gate, work Phase D completeness critic)
  therefore run **in-family, logged as a downgrade** in each artifact and in the Notes
  column here. That is a correct run, not an escalation. Usage limits are transient — a
  runner may re-probe and use the lane if it returns before the fleet ends.
- **EXTERNAL-CLI EGRESS + OPT-OUT:** every codex call ships the artifact and every file it
  opens to OpenAI (`-s read-only` restricts writes, not egress). This repo's setting: **ON
  (default)** — no opt-out marker present. Runners re-grep `CLAUDE.md` / `AGENTS.md` /
  `ORCHESTRATOR.md` for the marker **before every codex call**; it is the only kill-switch
  that reaches an in-flight runner. To disable mid-fleet, add the marker to this file.
- This fleet is driven by an armed better-goal run (`drive-finder-launch`). Its gates read
  the Status column below: terminal values are **Merged / Done / Parked / Dropped** only.
  A row left `Blocked` holds the whole run open — convert it to `Parked` with a reason.

### Expect conflicts on two files when wave 4 merges

Measured 2026-08-15 against each branch's own merge-base (not against `main`, which shows main's
later merges and reads as if every branch touched everything):

- **`apps/macos/Signing/Info-Extension.plist`** — SCR-0006, SCR-0007, SCR-0009 and SCR-0010 all edit
  it. SCR-0009 adds three decoration entries plus two exported UTIs; SCR-0010 adds the action
  declarations and `NSExtensionFileProviderAllowsContextualMenuDownloadEntry = 0`.
- **`docs/specs/spec-SCR-0001.md`** — SCR-0007, SCR-0009, SCR-0010 and SCR-0013 each add a row to
  the consolidated schema table.

Both are append-shaped: resolve by keeping every side, never by taking one. `docs/TESTING.md` will
join them — SCR-0018's merge already conflicted there and none of these five has written its entry
yet.

**The plist is the one that could fail silently, and it is already covered.** A resolution that
drops a decoration or an action leaves a well-formed plist and a green build; what catches it is
that SCR-0009's AC5 parses the committed plist and asserts the exact entry set, and SCR-0010's
`ActionDeclarationTests` checks its catalogue against both plists in both directions. So the merge
order does not need engineering — but **run the full suite after each merge, not only at the end**,
because those two tests are the only thing standing between a careless resolution and a feature that
is simply absent from Finder.

## Wave plan
**Wave 1** (no unmerged internal deps): SCR-0001 The durable store both processes share, SCR-0002 Google sign-in and shared token storage, SCR-0003 Port the marketing page into apps/web
**Wave 2** (after wave 1): SCR-0004 Finder location per Google account, SCR-0008 The menu bar control plane
**Wave 3** (after wave 2): SCR-0005 Listing Drive and tracking changes, SCR-0014 When Finder looks wrong, SCR-0018 The four things that actually go wrong
**Wave 4** (dispatched 2026-08-15, five items): SCR-0006 Opening a cloud-only file, SCR-0007 Saving, creating, moving and deleting, SCR-0009 The states macOS does not draw, SCR-0010 The right-click menu, SCR-0013 Finding cloud-only files
**Wave 5**: SCR-0015 Settle how recursive offline actually works — **dispatchable now**, its four
dependencies (SCR-0001, SCR-0002, SCR-0004, SCR-0005) have all merged — plus, once wave 4 lands,
SCR-0011 Google Docs, Sheets and Slides and SCR-0012 Previews without downloading (both need
SCR-0006's `ContentFetcher` / `StagingLocation` / `WorkspaceContentProviding`), and SCR-0017 Never
overwrite (needs SCR-0007)
**Wave 6**: **SCR-0019 Keep Offline, for real** — needs SCR-0015's arm decision plus SCR-0006 and
SCR-0010
**Wave 7**: SCR-0016 Reclaiming disk, honestly

**The tail is a chain, not a wave: `SCR-0015 → SCR-0019 → SCR-0016`.** This file previously had
SCR-0016 in wave 5 and SCR-0019 in wave 6, which is backwards — SCR-0016 consumes SCR-0019's
`clearPin(root:)` and its ordered `clearPin → waitForStabilization → evictItem`, because unpinning
ends a commitment and does not free disk while this feature does, and conflating them is how a
repair button deletes a user's offline files. Corrected 2026-08-15 by reading both plans' dependency
lines against each other rather than the wave numbering.

A happy consequence: the `CommandName` constraint now falls out of the dependency order for free.
SCR-0016 (`freeUpSpace`), SCR-0017 (`keepMine`/`keepTheirs`) and SCR-0019 (`pinRoot`/`unpinRoot`)
each widen one closed enum in one merged file, and no two of them share a wave under this ordering.
It no longer needs to be enforced separately — but it still needs to be checked if the order is ever
re-cut.

Slots refill as they free — do not barrier on a whole wave when the DAG allows overlap.

**The critical path is `SCR-0002 → SCR-0004 → SCR-0005 → SCR-0006 → SCR-0015/0016`** — five
sequential builds, and no amount of concurrency shortens it. **SCR-0005 (enumeration) blocked
eleven items, not the seven this file first claimed**, and merged 2026-08-15; SCR-0001 blocks three.
Verified by recomputing longest-path depth over the Depends-on column: no cycles.

Practical consequence for scheduling: when a slot frees, prefer the critical-path item over a
cheaper one off it. Finishing SCR-0003 (marketing, blocks nothing) early buys no schedule at
all, whereas a day lost on SCR-0005 is a day lost on ten items.

Holding pen (external deps / needs input): none at fleet start. `SCR-0002` will reach a
Google OAuth client-id decision that only the owner can make; park it there rather than
stalling the fleet.

### Seam ownership across the remaining plans

Run `scripts/plan-collision-check.sh` on a wave's plans before dispatching it — that is what
catches the failure SCR-0004 and SCR-0008 shipped, where both declared `DomainManaging` and
`DomainSnapshot`, each compiled alone, and only the union failed. Over all eleven unbuilt plans it
flags fourteen names; every one resolved to a stated owner on 2026-08-15, recorded here so a later
wave does not re-derive it:

| Seam | Declared by | Consumed by |
|---|---|---|
| `ContentFetcher` | SCR-0006 | SCR-0012 (extends it for the interactive-fetch count) |
| `StagingLocation`, `WorkspaceContentProviding` | SCR-0006 | SCR-0011 (clause 9 is the real implementation of the protocol 0006 reserves) |
| `CloneStore`, `DriveWriting`, `LocalChangeCoordinator`, `TransferJournal` | SCR-0007 | SCR-0017 |
| `DecorationSource` | SCR-0009 | SCR-0017 (fills the conflict leg 0009 left as a seam) |
| `CopyLint` | SCR-0008 (merged) | SCR-0016, SCR-0017 |
| `CommandName` | **SCR-0001** (merged, closed enum) | SCR-0016 adds `freeUpSpace`; SCR-0017 adds `keepMine`/`keepTheirs`; SCR-0019 adds `pinRoot`/`unpinRoot` |

`CommandName` is the one to watch: three separate items widen one closed enum in one merged file.
That is a textual conflict the serialized rebase resolves, not a compile ambiguity — but putting two
of them in the same wave buys a guaranteed conflict for no schedule, so **do not schedule SCR-0016
and SCR-0017 together**. All four cases are listed in `spec-SCR-0001.md`'s consolidated table, which
is where a new one goes.

The remaining flags are SDK constants and the extension's target name, and are noise.

## Ledger
| ID | Title | Category | Depends on | Deep research | Mock | Lane | Worktree/branch | Status | Notes / outcome |
|---|---|---|---|---|---|---|---|---|---|
| SCR-0001 | The durable store both processes share | ready-for-work | — | openai-gpt56.md, claude-local.md | — | opus | wf_907b51c1-a4f (worktree) | Merged | spec: `docs/features-to-triage/SCR-sync-state-store.md` |
| SCR-0002 | Google sign-in and shared token storage | ready-for-work | — | claude-local.md, openai-gpt56.md | design/mocks/html/onboarding-connect.html | opus | wf_907b51c1-a4f (worktree) | Merged | spec: `docs/features-to-triage/SCR-drive-oauth-keychain.md` |
| SCR-0003 | Port the marketing page into apps/web | ready-for-work | — | — | design/mocks/html/marketing-hero.html | opus | wf_907b51c1-a4f (worktree) | Merged | spec: `docs/features-to-triage/SCR-marketing-site.md` |
| SCR-0004 | Finder location per Google account | ready-for-work | SCR-0002 | claude-local.md, openai-gpt56.md | design/mocks/html/finder-sidebar-location.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-fileprovider-domain-lifecycle.md` |
| SCR-0005 | Listing Drive and tracking changes | ready-for-work | SCR-0004, SCR-0001 | claude-local.md, openai-gpt56.md | — | opus | — | Merged | spec: `docs/features-to-triage/SCR-enumeration-and-sync-anchor.md` |
| SCR-0006 | Opening a cloud-only file | ready-for-work | SCR-0005 | claude-local.md | design/mocks/html/finder-item-states.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-fetch-contents-materialization.md` |
| SCR-0007 | Saving, creating, moving and deleting | ready-for-work | SCR-0005, SCR-0001 | claude-local.md, openai-gpt56.md | — | opus | — | Merged | spec: `docs/features-to-triage/SCR-local-change-upload.md` |
| SCR-0008 | The menu bar control plane | ready-for-work | SCR-0001 | claude-local.md | design/mocks/html/menubar-popover-syncing.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-menubar-status-app.md` |
| SCR-0009 | The states macOS does not draw | ready-for-work | SCR-0005 | claude-local.md | design/mocks/html/finder-item-states.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-finder-badges-decorations.md` |
| SCR-0010 | The right-click menu | ready-for-work | SCR-0005 | claude-local.md | design/mocks/html/finder-context-menu.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-finder-custom-actions.md` |
| SCR-0011 | Google Docs, Sheets and Slides | ready-for-work | SCR-0005 | claude-local.md, openai-gpt56.md | design/mocks/html/finder-workspace-doc.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-workspace-docs.md` |
| SCR-0012 | Previews without downloading | ready-for-work | SCR-0005 | claude-local.md | — | opus | — | Merged | spec: `docs/features-to-triage/SCR-thumbnails.md` |
| SCR-0013 | Finding cloud-only files | ready-for-work | SCR-0005 | gemini.md | — | opus | — | Merged | spec: `docs/features-to-triage/SCR-spotlight-search.md` |
| SCR-0014 | When Finder looks wrong | ready-for-work | SCR-0004 | claude-local.md | design/mocks/html/settings-advanced.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-diagnostics-and-rebuild.md` |
| SCR-0015 | Settle how recursive offline actually works | ready-for-work | SCR-0006 | claude-local.md, openai-gpt56.md | design/mocks/html/menubar-pinned-roots.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-pin-offline-spike.md` |
| SCR-0016 | Reclaiming disk, honestly | ready-for-work | SCR-0006 | claude-local.md | design/mocks/html/state-partial-eviction.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-eviction-free-up-space.md` |
| SCR-0017 | Never overwrite | ready-for-work | SCR-0007 | claude-local.md, openai-gpt56.md | design/mocks/html/finder-conflict-copy.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-conflict-handling.md` |
| SCR-0018 | The four things that actually go wrong | ready-for-work | SCR-0008 | claude-local.md | design/mocks/html/menubar-errors.html | opus | — | Merged | spec: `docs/features-to-triage/SCR-error-surfaces.md` |
| SCR-0019 | Keep Offline, for real: the shipping pin set | ready-for-work | SCR-0005, SCR-0006, SCR-0001 | claude-local.md, openai-gpt56.md | design/mocks/html/menubar-pinned-roots.html | opus | — | Merged | **Discovered mid-fleet** by SCR-0010's review: seven specs read the pin set and none fills it. Brief: `docs/features-to-triage/SCR-0019-shipping-pin-set.md` |
| SCR-0020 | The app that actually mounts: the composition root | ready-for-work | SCR-0016, SCR-0019 | — | — | opus | — | Merged | brief: `docs/features-to-triage/consumed/SCR-composition-root.md` · spec: `docs/specs/spec-SCR-0020.md` — root cause is that `InMemoryAccountRecordStore` is the only conformance in `Sources/`, so no account survives a relaunch and the extension process can never resolve one |

## Deferred children discovered mid-fleet
| Child | Parent | Where it runs | Status |
|---|---|---|---|
| `domainIdentifier` field on `AccountRecordStore` (SCR-0002 R16) | SCR-0004 review | SCR-0004's build | **DONE** |
| Sign-out must stop clearing the account record (SCR-0002 R25) | SCR-0004 review | SCR-0004's build | **DONE** — the live divergence is closed; `signOut` marks the record `signedOut` and its tests assert the survivor |
| Host-role `purgeDomain(_:)` on the store (SCR-0001 R4 exception) | SCR-0004 review | SCR-0001's build if it lands in time, else SCR-0004's | **DONE**, verified 2026-08-15 — `HostStore.purgeDomain(_ domainId:)` ships (`Sources/SyncStore/HostStore.swift:88`), which is the R4 host-role exception the review asked for, on the host-role type. The row had said "SCR-0001 is mid-build" since before it merged |
| `signalErrorResolved` / `signalEnumerator` ownership → SCR-0018 / SCR-0006 | SCR-0004 review | SCR-0018 and SCR-0006 | **DONE**, verified 2026-08-15 — `RecoverySignaller` implements `signalErrorResolved(_:domainID:)` and documents the framework's supported set at the call site (`Sources/AppCore/Failure/RecoverySignaller.swift`). The row had said "no code affected yet" since before SCR-0018 and SCR-0006 merged |
| **Domain-scoped primary keys** on `items`, `pins`, `pin_membership` | SCR-0001 review | main | **DONE 2026-08-15** (`d17ac44`) — before SCR-0005. `transfers`/`errors`/`commands` indexes still to follow with SCR-0007/0018 |
| `purgeDomain` tombstone + batched deletes (SCR-0001 4a) | SCR-0001 review | SCR-0004's build | **DONE** — tombstone enforced by a BEFORE INSERT/UPDATE trigger rather than a Swift check, because several `ExtensionStoring` members carry no domain id |
| Drop `CommandName.pauseDomain` / `.resumeDomain` | SCR-0008 review | SCR-0008's build | **DONE 2026-08-15** (commit `b610c2a`). Both cases are gone from the enum. Removing a case from a persisted vocabulary is normally unsafe and it is worth recording why it was safe here rather than treating it as routine: `CommandName` is a plain `String` enum decoded straight out of a table both processes share, so a row carrying a name the running build does not know throws for the whole page — which is exactly why SCR-0020's drain filters by name. What made it safe was not the mechanism but the facts: no feature ever enqueued one, a dispatcher test asserted as much, and the product has no installed base, so no database anywhere holds such a row. The dispatcher test was deleted rather than rewritten, because with the cases gone there is no name to map an intent onto and code attempting it would not compile, which is a stronger guarantee than a test; a comment in its place records that so the deletion does not read as lost coverage. `RoleDiscipline` dropped it from R13's required set, `seedV1` uses `pinRoot`, and `CommandDrain`'s worked example moved to `retryTransfer`/`cancelTransfer`. Both spec bodies corrected; plans and reviews left as the historical record they are |
| Record `sqlite_version()` in the WAL spike; pin >= 3.51.3 if unpatched | SCR-0001 review | SCR-0001 follow-up | **Parked 2026-08-15 — measurement done, decision is the owner's.** `otool -L` on the built test bundle shows `/usr/lib/libsqlite3.dylib` and the system CLI reports **3.51.0**, so the product is inside the WAL-reset window; recorded in `docs/spikes/SCR-0001-wal-spike.md` with the trap that Python's bundled `sqlite3` reports 3.53.3 and would have suggested the opposite. What is left is not a measurement: a system library cannot be pinned, so ">= 3.51.3" means vendoring SQLite into the build, and that is a real cost against a bug not yet observed to bite here. Parked rather than decided, because it trades binary size and a maintenance burden against a risk only the entitled run can size, and that is an owner's call rather than a fleet's |
| Cross-domain store writes: `deleteItems`, `setLocalState` | SCR-0005's build | main | **DONE 2026-08-15** (`6548ba3`) — both took a bare `fileId` against a composite key. No production caller, so 373 tests were green over it; fixed before wave 4 dispatched because SCR-0006/0007 are the first callers. `CrossDomainIsolationTests` gates it |
| **SCR-0005 AC6 — the bound is unmeetable by the instrument, and the criterion needs replacing** | SCR-0005's build | a follow-up on main | **DONE 2026-08-15** — AC6 rewritten in `spec-SCR-0005.md` into two bounds the instrument can resolve: the 100k footprint is ≤ 2% of an accumulating control (measured 0.85%), and exceeds the 10k footprint by ≤ 32 VM pages (measured 17, about 3 bytes per item). The original is kept inline with why it could not pass. Diagnosis, for the record: Measured: 278 KB held at 10k items, 557 KB at 100k, against a control that keeps every page and holds 6.9 MB then 65.7 MB — 0.85% of an accumulating enumeration, about 3 bytes marginal per item. **An out-of-family review (grok-4.6, 2026-08-15) overturned the first two explanations, including mine.** The residual is *not* identified as SQLite's page cache: 278,528 and 557,056 are 17 and 34 **16 KB VM pages**, which is how `phys_footprint` quantizes on Apple silicon, and every 16 KB multiple is also a 4 KB multiple — so the page arithmetic identifies nothing. Nor can the pager be it: this machine's libsqlite3 defaults to a 2,000-**page** cache (8 MiB, not the 2 MB I asserted), and 10k rows plus three indexes touch megabytes. The real obstacle is resolution — **15% of 278,528 B is ~42 KB, under three 16 KB VM pages** — so `phys_footprint` cannot hold that bound however flat the enumerator is. Replace AC6 with the two things that are falsifiable and already pass: memory grows **sub-linearly** in item count, and stays a small fraction of the accumulating control. Do not simply widen 15% to 200%. Opt in with `SCRIM_MEMORY_CURVE=1` |
| **SCR-0005 AC4 — the live-Drive soak is owed** | SCR-0005's build | release check | **Parked 2026-08-15** — not open, because nothing this run can do closes it: it needs a live Drive account and a person at the machine. The repeatable half already runs 20x and asserts a change present at tick time is stored and signalled within that tick. The wall-clock half ("T+45s over 20 runs") is not merely unrun but **unassertable here** — the loop's sleep is injected, so no elapsed time exists to exceed, and a test that measured it would be measuring the fake clock. Owed at the release check: edit a file in the Drive web UI and observe it in Finder within 60s. Parked rather than left open so the run's outstanding list means "someone must act", not "someone forgot" |
| `RootEnumerator` spends 100 quota units per root browse, and `DeltaLoop` the same per tick | SCR-0005's build | profiling follow-up | **DONE 2026-08-15** — profiled. (arithmetic, not a soak). At 100 units per list call the default 30s tick is 200 units/min per domain: 1,625 domains against the 325,000/min *user* ceiling — irrelevant, nobody has 1,625 accounts — and **5,000 domains against the 1,000,000/min project ceiling**, which is the one that binds. The fastest offered interval, 15s, halves that to 2,500; the slowest, 600s, raises it to 100,000. `claude-local.md` §292 estimated ~10,000 concurrent pollers, and that assumed 60s — **the shipped default is twice as expensive as the research's figure**, and the fastest option four times. Notes: assumes `changes.list` costs the same 100 units as `files.list`, which the research states but which is worth confirming against Drive's current table before anyone plans capacity on it. Also: `settings-sync` frames the interval trade as *your account's* API budget, which is true and not the binding limit — the project ceiling is shared across the installed base and invisible to the user. Tier 3, not a defect |
| **The app icon passes its check and fails its brief** | icon review 2026-08-15 | re-authored the same day | **DONE** — every blocking finding is closed and the evidence is in `design/icon/REVIEW-2026-08-15.md`. The "featureless orange square" was my own overstatement and is corrected there (measured 37% top-to-bottom contrast); the real failure was distinctiveness. `A-mono-32`'s blob is fixed (fog 20.5% → 6.1% → 10.0%, the last rise being the honest cost of a second shape). The device is re-authored as one panel drawn twice and staggered 2.62 device px, carrying three separated luma bands at 32px where there was one gradient. The shipped pair now shares one silhouette exactly — all four corner deltas zero at 256px. The fidelity loop has been run and its reference has expired, which is a different disposition from "not run". Notes: still open is candidate B carrying no device, which is a sheet-hygiene point about a rejected take rather than a shipped defect |
| SCR-0005's spec asks for the out-of-family review to be re-run before merge | SCR-0005's build | when the codex lane returns | **Parked 2026-08-15** — the lane cannot return inside this run. Re-tested 08:50 and still limited, with the exact reset now known: "try again at **Aug 20th, 2026 1:29 PM**", which is four days after this run's deadline of Aug 17 09:00 AEST. So it is parked rather than open: waiting is not a plan when the wait outlasts the run. The `-o` file came back empty, which is the lane-failure signal rather than a pass. One thing learned worth repeating: running `codex exec` from `/tmp` fails first with "Not inside a trusted directory", which looks like a different problem — run it from the repo to see the real error. The grok-4.6 substitution in `docs/reviews/review-SCR-0005.md` is what the spec was corrected against, and SCR-0005 merged on that basis, so this is a second opinion owed rather than a gap in the review |
| `apps/web`'s `test` script is an `echo`, so `pnpm -r --if-present test` exits 0 with no test run | found 2026-08-15 while verifying G-008's gates | main, 2026-08-15 | **DONE** — the gate cannot fail today. `lib/site.ts` carries the invariants worth covering: artifact mode requires **both** the mode flag and a non-null URL, and `compatibility` must stay null in holding mode regardless of what is configured (R20). vitest added, 10 tests over both rules, and the gate is mutation-checked: dropping the `url !== null` half of the artifact condition takes `pnpm -r --if-present test` to exit 1. Notes: the earlier deferral reasoning was wrong — SCR-0019 touches no JS and no lockfile, so there was never a `--frozen-lockfile` conflict to wait on |
| The status-item glyph family still draws the retired weave device | the icon re-authoring, 2026-08-15 | AppUI + the mock | **DONE 2026-08-15, on the second attempt.** The first was reverted for measured reasons and those findings were what made this one work: idle, syncing, complete and signed-out were already right (signed-out as **hollow** panels rather than dashed, because a dash pattern disintegrates at 16px while filled-versus-hollow survives), and paused and error were the failures — knocking the bar and the cross through the panels made a hamburger stack and four triangles. **Fixed by badging rather than cutting**: the mark shrinks to 0.72 and moves up-left, a badge sits bottom-right, and a clear ring is knocked out so the two never touch. The badges differ in **outline** — a circle for paused, a triangle for error — not merely in what is knocked out of them, because at 16px an interior detail is gone and only the silhouette is left to tell them apart; that is the same trap as the rejected fill-differentiated set. **The fifteen-pairs test caught a real defect mid-build**: a still `syncing` rendered pixel-identical to `idle`, so reduced motion or a screenshot would have shown "up to date" during a transfer. `syncing` now rests at mid-convergence. The animation direction inverted with the device (panels converge, the weave rose) and the test asserts the new direction rather than the old. Judged from the **shipping SwiftUI renders** at 1x/2x/8x, not from an SVG that resembles them — `GlyphContactSheet` writes them on demand and is skipped otherwise, because no test can say whether a mark is any good and the first attempt passed every assertion it had |
| The hero's immediacy claim is live and the product contradicts it | mock copy scan, 2026-08-15 | `apps/web` + `docs/MARKETING-FEATURES.md` | **DONE 2026-08-15** — corrected in all six places, which was the whole risk: a partial fix would have left the claim alive in search results. The replacement is the claim the product can keep, *listed rather than downloaded*, not a softer speed claim; "instantly listed" would have been the same defect reworded. Sites: `app/page.tsx` (hero lede and the "Everything shows up" panel, which now states the rough edge in place — "on a big Drive that listing takes a few minutes"), `app/layout.tsx`'s `description`, `MARKETING-FEATURES.md` row 1, and the mocks `marketing-hero.html`, `marketing-how-it-works.html`, `onboarding-welcome.html`. Two stale references fixed in the same change rather than left to rot: `spec-SCR-0003.md` R15 quoted the old benefit cell as its worked example of the present-tense rule, and `e2e/marketing.spec.ts` AC15's comment justified its interactive-element scope by citing that sentence — no prose on the page says "sign in" any more, so the justification needed rewriting even though the assertion itself was untouched. Routed through `create-luke-content` (marketing persona), lint clean. The row was parked as "a voice decision"; that is what the voice skill settles, and nothing is deployed yet (no `.vercel` directory), so this was a repo edit rather than a change to live public copy |
| Cancelling an upload can silently fail to mark the row `cancelled` | SCR-0016's report called it a flake; diagnosed 2026-08-15 | SCR-0007's `LocalChangeCallbacks` | **DONE 2026-08-15 — and the residual turned out to be the test, not the product, which is the opposite of what I concluded first.** The product defect was real and is fixed (`markCancelled` before `task.cancel()`; `cancelled` absorbing in `finishTransfer`; removing the guard still fails 3 of `TransferCancellationTests`' 5). What remained was the *original* test asserting a cancelled row unconditionally. Its subject is a **metadata-only** modify, which is fast, so under load `work()` sometimes finished before the cancel arrived — and in that ordering there is legitimately no live row to cancel and nothing to record, because the bytes reached Drive. Asserting a cancelled row there asks the product to claim someone stopped an upload that had already completed. Same shape as the thumbnail flake: a test sampling whichever interleaving the machine produced. Fixed by placing the cancel **inside** the work via a new `beforeUpdateMetadata` hook on the writer double, so the ordering the assertions describe is the ordering that runs. Two new tests in `UploadCancellationOrderingTests` pin both directions — work terminalising *after* a cancel (the absorbing guard's case, 15/15 green) and a cancel arriving *after* completion (no cancelled row, no second completion). The second exists because the honest behaviour and the bug look identical from a distance: both end with no `cancelled` row. **Root cause, finally exact:** my first pin was still insufficient and the full suite caught it — `Progress` invokes its cancellation handler **asynchronously**, so pinning when `cancel()` is *called* does not pin when the handler *runs*, and `work()` can still win the `OnceCompletion` race. The completion then carries the work's successful item instead of the header's `(nil, [], NO, NSUserCancelledError)` tuple, which is exactly what the 1-in-8 failure looked like. Both tests now block inside the work until the cancellation has been *recorded*, so the ordering the assertions describe is the one that runs. Three consecutive full-suite runs green |
| `ThumbnailAdmissionTests.testAUserDownloadFreezesNewRequestsButNotCacheHits` — the second reported flake | SCR-0016's report, 2026-08-15 | SCR-0012's suite | **DONE 2026-08-15 — caught, diagnosed and fixed, and it is a test defect rather than a product one.** My earlier note said "not reproduced, 0 failures in 18 attempts" and concluded it likely needed the full suite's concurrent load. That was right about the method and wrong to stop there: `--filter` cannot reproduce it. Under the full suite it appeared on the **first** of ten runs, with a self-describing message — `XCTAssertGreaterThan failed: ("0") is not greater than ("0") - nothing was ever deferred, so the freeze was never exercised`. The mechanism: `admissionsDeferredForDownloads` only moves when the scheduler *attempts* an admission, and nothing forces an attempt while the freeze is up. On a slow enough machine the order became serve the cache hit, lift the freeze, then evaluate the uncached item — which is admitted immediately, never deferred, so the counter reads 0 at the end. The two earlier assertions still passed, because the item genuinely was not requested during the freeze; it was simply never counted. **No product defect**: the scheduler behaved correctly in every observed run. Fixed by waiting for the deferral before lifting the freeze, which turns a race into a synchronisation point. That is not the move rejected on the upload item — there, polling would have hidden a real defect because the row never became cancelled at all; here the thing waited on is the test's own precondition, and a deferral that never happens still fails the test, now at the point the fact becomes knowable |
| SCR-0016 clause 11: the Finder root injects no `PinClearing` | SCR-0016's report, 2026-08-15 | AppCore | **DONE 2026-08-15 — SCR-0020 removed the blocker and the wiring is now compile-enforced.** The spec's reason for leaving it was real: assembling SCR-0019's `PinEngine` needs the Drive client and the pre-flight sizing, which the Finder action path did not have. It has them now — SCR-0020's `ExtensionAssembly` builds a `PinEngine` for the command drain, so the engine was already there and simply not passed along. Wired at **both** eviction engines, which are different objects and were easy to conflate: the drain's (in `ExtensionAssembly`) and the Finder action's (in `FileProviderExtension.handlers`), and clause 11 is about the second. `AssembledExtension` now carries the engine so the action path uses the same one rather than assembling a second — two would be two things holding one commitment, and the clause turns on the clear having *completed* before the first evict. **The `pins:` parameter has no default value**, deliberately: a defaulted nil is exactly how this stayed unwired without anyone noticing, since the production call site would compile unchanged after someone dropped the argument. Every caller now states its answer, and the two test paths say `pins: nil` on purpose. No new engine test — the ordering is already covered by `testAPinnedTargetIsClearedBeforeAnythingIsEvicted`; what was missing was only the composition. AC11 remains the device criterion and is still unrun |
| `TokenProvider.latchNeedsReauthorization` cannot write from the extension | SCR-0020's report, 2026-08-15 | SCR-0002's credential layer | **DONE 2026-08-15.** My recorded preference was a host-drained command, and **that option does not exist**: the queue is host→extension. The `CommandDrain` is constructed only in the extension's assembly, `acknowledgeCommand` is extension-only, and the host has no drain at all, so a command the extension enqueued would be drained by the extension, which still cannot write account records. Checked rather than assumed, which is the only reason it was not built backwards. Nor an in-process latch: `TokenProvider` is a struct documented as deliberately stateless. **Built instead:** `ExtensionStoring.latchAccountNeedsReauthorization` — one three-column UPDATE that can only move an account *into* the latched state, permitted through the role gate by **operation name** rather than by widening the extension's role, so the exemption is one greppable string and clearing stays host-only. **The part a second opinion (grok-4.6) caught and I had missed:** a narrow UPDATE is not sufficient on its own. WAL serialises writers, it does not merge columns, so the host re-stating its whole row from a pre-latch "connected" snapshot erases the latch — a logical lost update on exactly the three columns `validAccessToken` reads to stop retrying a dead token. So `upsertAccountRecord` now **cannot** clear the latch; only an explicitly-named `clearNeedsReauthorization` can, called from the one path where new credentials have actually been stored. The in-memory double mirrors the rule, so the bug stays testable through the double most tests use. Four tests; the lost-update one is shown able to fail by removing the merge rule |
| `accessToken(forcingRefresh:)` accepts a flag it cannot honour | SCR-0020's report, 2026-08-15 | SCR-0002 + SCR-0012 | **DONE 2026-08-15** — the flag is now honoured end to end. `TokenProvider.validAccessToken(for:forcingRefresh:)` takes it, and the adapter in `ExtensionAssembly` passes it through instead of dropping it, so SCR-0012 R6's post-401 retry gets a *different* token rather than re-presenting the rejected one until it expired naturally. **The non-obvious half is what `forcingRefresh` must not do:** implemented as "skip the cache" it would break R18's single flight, because two processes each told their token is dead would both refresh. It skips only the *pre-lock* fast path; after taking the refresh lock it re-reads and compares against the token the caller was holding, so another process's newer token is accepted and only a genuinely unchanged one triggers a refresh. Two forced callers therefore cost one network call between them. Why a flag rather than the provider noticing: the provider judges validity from time plus a skew, and a token Google revoked early still looks valid by that measure — only the caller that got the 401 knows. Two tests, both shown able to fail, and in the two ways that matter: with the flag ignored (the original defect) 2 fail; with it implemented naively as skip-the-cache the single-flight one fails |
| AC1's reachability gate only sees types carrying a `- Composition:` marker | SCR-0020's report, 2026-08-15 | AppCore | **DONE 2026-08-15, and the fix turned up something worse than the row described.** The hole is structural, not a labelling backlog: both existing assertions compare *marked* types against what the roots build, so an unmarked type appears in neither set and is invisible to a comparison of the two. Widened so every `public actor` in the roots must carry a classification — `host`/`extension` (a root builds it), `none - built by X` (something else does, named), or `unreachable` (nothing does). **Applying it found five more coordinators that nothing constructs**, which is the SCR-0020 defect one layer down: `LocationRebuild` (SCR-0014), `DomainObserver` (SCR-0004), `CeilingEnforcer` (SCR-0012), `RecoveryCoordinator` (SCR-0018) and `ExportFormatRefresh` (SCR-0011). Every one is built and tested and wired to nothing, so it is reachable only from its own test — and each has a runtime consequence: the thumbnail cache ceiling is not enforced, the app does not react to a domain disappearing underneath it, and Drive's export-format table is only ever the one compiled in. They are recorded in an explicit `knownUnreachable` list rather than marked `host`, because marking them `host` fails the build for work that is a feature each, not a label. The list can only shrink by deleting a line; a sixth fails the gate. Three new tests, shown able to fail: strip one classification and both the classification test and the exactness test go red. **Follow-on recorded below as five separate children** |
| `ExtensionAssembly.assemble(domain:)`'s production entry is ungated | SCR-0020's report, 2026-08-15 | FileProviderExtension | **Parked 2026-08-15 — device-gated, not fixable in-lane.** The injectable form it delegates to is tested; the real entry opens the App Group container and reads the client id from `Bundle.main`, neither of which exists in an SPM test process. The shape is the SCR-0020 defect at one remove — the two things that can actually be wrong on a device (a missing container, a missing Info.plist key) are the two the gate cannot see — but no amount of in-lane work reaches them, so this belongs with AC7/AC8 and the ~60 other device-gated skips rather than in the open list. Parked rather than left open so the outstanding list means "someone must act" rather than "someone forgot" |
| `seedV1` still inserts a current `Command` struct into a v1 database | noticed 2026-08-15 while removing `pauseDomain` | SCR-0001's test support | **DONE 2026-08-15** — the `commands` and `errors` fixtures are now raw SQL naming only v1's columns, like the three converted before them. Unlike `transfers` (v3), `conflicts` (v6) and `pin_membership` (v7) these were latent rather than already broken, since neither table has gained a column since v1 — which is the right moment to fix them, because the failure only ever arrives as a confusing "no such column" in a migration test belonging to a feature that has nothing to do with it. `items` was checked and is safe: the v8 columns `last_access_at` / `last_materialized_at` are deliberately not on the `Item` model, so an ordinary model insert cannot carry them |
| `CeilingEnforcer` is constructed by nothing — the cache ceiling is not enforced | the reachability widening, 2026-08-15 | SCR-0012 | **Parked 2026-08-15, and my first wording of this row was wrong.** I wrote that "the cache is currently unbounded at runtime whatever the spec says", implying a wiring oversight. It is not: clause 15's default **is** `systemManaged`, i.e. no proactive eviction at all, so an unenforced ceiling is the specified behaviour rather than a regression. And the enforcer cannot be wired yet even in principle — SCR-0016's v8 migration explicitly declined to add a ceiling column, because "the control is a Settings surface this spec does not own; a column here would be schema for a preference nothing writes". So the consumer does not exist by decision, and starting a loop that reads `.systemManaged` forever would be building scaffolding the migration deliberately refused. Unparks when a Settings control and a persisted preference exist |
| `DomainObserver` is constructed by nothing — a domain vanishing goes unnoticed | the reachability widening, 2026-08-15 | SCR-0004 | **DONE 2026-08-15.** Built and **started** in `HostComposition`; host role because `getDomains()` is a host call and the account records it reconciles against are host-owned, which settles the "which process" question the row raised. `FileProviderDomainChangeCentre` already existed as the production notification source, so unlike `LocationRebuild` this needed no new device-behaviour code. The reaction is `DomainCoordinator.reconcileOnLaunch()`, whose name is narrower than what it does: it re-reads the domain list and the account list, computes the difference and applies it, so it is convergent and safe to call on every change — the change it may itself cause cannot loop, because once the two agree it produces no actions. Started **after** reconciliation, since its own first `getDomains` would otherwise race the reconcile about to change the list it reads. Asserted as started rather than constructed, and shown to fail with the `start()` call removed |
| SCR-0018: `RecoveryCoordinator` was constructed by nothing | the reachability widening, 2026-08-15 | SCR-0018 | **DONE 2026-08-15, and the row's original claim was wrong.** I wrote that "no surface renders them". Errors *do* reach the menu bar: `MenuBarModel` reads them through `StoreMenuBarDataSource`, which `MenuBarEnvironment` selects whenever the shared store opens, and groups them with `AttentionGrouping`. `MARKETING-FEATURES.md` carried that wrong correction for part of the day and is fixed. **The real gap was narrower and is now closed:** `RecoveryCoordinator` — which tells the *system* a cause has cleared — was constructed nowhere, so a resolved condition dropped out of the menu bar without the working set being signalled, and `notAuthenticated` stops the system retrying until it is re-triggered. Built in `HostComposition` (host role, because the signal is host→system) and **driven** from `runLaunchTasks`. Two things worth keeping: constructing is not driving — a graph that builds a coordinator and never calls it satisfies the reachability gate completely — and my first test called `observeRecoveries()` directly, so it passed with the call deleted from the launch path; it now goes through `runLaunchTasks()` and fails without it. The fixture uses `authenticationFailed`, not `rateLimited`: only signedOut, driveFull and offline carry a `resolvableProviderErrorCode`, so a rate-limit fixture would have asserted nothing while looking right |
| **SCR-0011's Export Copy is unreachable end to end** | the reachability widening, 2026-08-15 | SCR-0011 | **DONE 2026-08-15** — both missing links built. The enumerator now reads the export catalogue once per page (beside the decoration and pin reads already there) and publishes `canExport` onto each item, which is the boolean the action's static `NSPredicate` tests; and `ExtensionLoops` starts `ExportFormatRefresh`, retrying on failure because that method deliberately does not latch one, so the catalogue is populated at all. **The test is deliberately driven through the real enumerator, not through `EnumeratedItem`.** My first version constructed the item directly with `canExport:` supplied by hand — it asserted that the type can carry the flag, which was never in doubt, and would have passed throughout the entire period the feature was dead. It also returned `false` for an item it never found, so three cases expecting `false` would have passed over an enumerator emitting nothing. Both faults fixed: absence now fails at an unwrap, and deleting the `canExport:` argument from `decorated` fails the positive case. Device check remains: nobody has seen Export Copy in a Finder menu, and `MARKETING-FEATURES.md` says so |
| `LocationRebuild` is constructed by nothing — and so is the view that would invoke it | the reachability widening, 2026-08-15 | SCR-0014 | **Parked 2026-08-15 — blocked on device behaviour, not on wiring.** Both layers are unreachable: the coordinator has no construction site, and `AdvancedSettingsView`, which draws the Rebuild button and takes an `onRebuild` closure, is never constructed and nothing supplies that closure. But the blocker is narrower and harder than either: **there is no production `RebuildConditionProbing`**, only the protocol. Its one method asks whether a domain's inconsistency persists, which the spec itself says cannot be manufactured under `swift test` — it needs a device and a registered domain. Wiring the view without a probe would ship a Rebuild button whose escalation decision is a guess, which is worse than no button. Unparks with the device lane. Note for the gate: the reachability test covers `public actor` declarations, so an unreachable **view** is invisible to it; this was found by hand and a second gate over surfaces would be the generalisation |
| **Fifteen of thirty-nine public views are constructed by nothing** | the surface gate, 2026-08-15 | AppUI | Open — the reachability work generalised, and the largest instance of this defect found so far. The actor gate cannot see a `View`, because a view is a struct; `AdvancedSettingsView` was found by hand, and scanning properly found **15 of 39**. The `Settings` scene contains only `AuthSurface`, so three whole panes (`AccountsSettingsView`, `WorkspaceDocsSettingsView`, `AdvancedSettingsView`) are unreachable; so are all four of SCR-0018's cause surfaces plus `SyncChecklistView`, SCR-0016's `EvictionResultView` and `PinnedExceedsCeilingView`, SCR-0011's `ExportCopyAccessoryView`, and the whole `RemoveAccountDialog` flow. Each compiles, has tests and has linted copy, and a person can never see it. **`SurfaceReachabilityTests` now holds the line**: every public view must be constructed somewhere or listed, the list can only shrink, and a view wrongly left on it after being wired fails too — both directions shown able to fail. Closing the fifteen is a feature per surface: each needs data, a preference or a coordinator that does not exist, which is why they are recorded rather than wired in passing |

The first four came out of one out-of-family review of SCR-0004. The second is the one to watch:
SCR-0002 has already merged with the old behaviour, so this is a live divergence between shipped
code and amended spec rather than an unwritten feature, and it is recorded here so it is found
deliberately rather than as a bug report.

The last five came out of SCR-0005's build, and four of them are **open partials on a merged item**
— which is the shape most likely to be lost, because the item reads as done. Two of those partials
are honest limits of what can be asserted off a device, and one, AC6, is a criterion the build
measured and did not meet: the assertion was left failing-as-written rather than relaxed to pass,
which is why it needs to be here rather than in a commit message.

## Needs input (consolidated for the user)

**All three answered 2026-08-15.** Kept here with what each decided rather than deleted, because a
question that vanishes reads as one that was never asked.

- **SCR-0002, OAuth scopes — keep the restricted `auth/drive`, run unverified for now.** The scope
  is not really a choice: `drive.file` grants only files the app created or the user picked, which
  cannot back a Finder mount of a whole Drive. Researched against Google's own documentation rather
  than a summary, and two things came out of it. **No verification and no security assessment
  applies today**, because personal and testing use are explicit exceptions. And the annual CASA
  assessment this file previously called settled fact may not attach to Scrim *at all*, since it is
  required for apps reaching restricted data "from or through a third-party server" and Scrim has
  none. The real cost is different and was not on anyone's list: a Testing-status project gets a
  **7-day refresh token**, so sign-in lasts about a week and then the account latches
  `needsReauthorization` by design. `docs/OAUTH-VERIFICATION.md` records all of it;
  `VerificationState` carries the flag so a surface can tell the truth about the weekly expiry
  instead of presenting it as a fault.
- **SCR-0003, pricing — $9.99 with a working "Skip payment".** No trial, no account, no locked
  features; paying gets nothing extra and the copy says so. Skipping reveals one short ask with
  links. Built in `apps/web`, copy through `create-luke-content`, lint clean.
  **Two links are missing and were not invented:** a Patreon and a sponsorship page were asked for
  and neither exists on `fledgeling.app/about`, so the component renders a list and each is one
  entry whenever the URLs exist. **And there is no checkout** — the buy control is absent rather
  than dead until `NEXT_PUBLIC_CHECKOUT_URL` is set, on the same rule that keeps a download button
  off the page without a working URL.
- **Distribution — Developer ID.** No store commission in the price floor and no review gate on
  updates; notarisation applies, which the existing fastlane and DMG scripts already assume.

## Event log (append-only, newest first)
- 2026-08-15 04:00 **The open-question count was overstated and is now measured properly.** I claimed
  the project had "no open questions left for a human". It did not: fourteen specs still listed them.
  What was actually true was narrower — no spec was *blocked* on one.

  Correct position now: **7 specs, 36 items.** SCR-0001, 0002, 0004, 0005, 0007, 0008, 0009, 0010,
  0011, 0012 and 0013 are settled, with the decisions and their cost-if-wrong written into each spec.
  Decision passes are running on 0003, 0006, 0015, 0016 and 0017. **SCR-0014 and SCR-0018 are held
  deliberately** — both are being built right now, and editing a spec under its own running agent is
  the stale-spec risk this run already created once; their questions get decided at merge.

  The most valuable answer so far came from re-asking a question that had been parked as
  unanswerable. SCR-0002 recorded "does an unverified client shorten refresh-token lifetime enough to
  make repair routine? Not established anywhere in `docs/deep-research/`; measure in the first beta."
  Google's OAuth page states it plainly: a Testing-status consent screen issues a refresh token
  **expiring in 7 days**, exempt only for name/email/profile scopes. Every beta tester is signed out
  weekly by construction, which makes `auth-repair.html` a routine weekly surface whose copy must not
  read as alarming. The pattern is worth naming: **"not in the corpus" was repeatedly mistaken for
  "not knowable"**, and the first-party source answered it in one fetch.

- 2026-08-15 03:58 **Wave 2 complete; wave 3 dispatched.** SCR-0008 merged after its integration
  pass: **298 tests, 15 skipped, 0 failures** on main, above both branch baselines (218/11 and
  187/10) with no test deleted, renamed, or weakened.

  Three judgement calls in that integration worth keeping, because none was a mechanical
  translation. `AccountDomainMatching` had a function returning the account id *as* the domain
  identifier, with a comment saying it was the one place to change when SCR-0004 landed a real
  scheme — it did, so the function is gone and the join is on `AccountRecord.domainIdentifier`.
  `FileProviderDomainManager.manager(for:)` widened from `private` to internal (module-internal only,
  nothing public changed) so the progress source can retain `globalProgress`; the successful path is
  identical and the failure path strictly narrower, because SCR-0004's version constructs the domain
  value rather than requiring a prior `getDomains()` to have cached it. And the menu bar's test double
  was renamed `RecordingPauseManager`, because `AppCore` now ships a public `RecordingDomainManager`
  and a test-module twin would shadow it.

  Wave 3 went out only after `scripts/plan-collision-check.sh` cleared its three plans — 55 names, no
  duplicate. That check exists because wave 2 shipped two declarations of the same type.

- 2026-08-15 03:50 **Two parallel builds defined the same seam, and only the second merge found it.**
  SCR-0004 and SCR-0008 both independently declared `DomainSnapshot` and `DomainManaging` in
  `AppCore`. Each compiled perfectly in its own worktree; the collision existed only in the union,
  so the first merge was clean and the second failed with `'DomainManaging' is ambiguous for type
  lookup`. **This is an argument for the serialized merge, not against parallel builds** — the gate
  caught it exactly where it was designed to, on the rebased tree before anything landed.

  SCR-0004's definitions win: its `DomainManaging` is a strict superset (it adds `add` and
  `removeDomain`) and its identifiers are the validated `DomainIdentifier` rather than a raw
  `String`. SCR-0008's duplicates are removed and its `PauseController` ported; the remaining
  `String`-vs-`DomainIdentifier` churn through the menu-bar code is with an integration agent.

  **What would have prevented it:** SCR-0008's plan named `DomainManaging` in its Files table and so
  did `plan-SCR-0004`. Both plans were written before either built, and I read both — the duplicate
  was visible on paper and I did not catch it. A cheap check before dispatching a wave: diff the
  Files tables of the plans going out together and flag any type named by two.

  Also worth keeping from SCR-0004's report: it corrected `docs/ARCHITECTURE.md`, which still named
  the App Group as `$(TeamIdentifierPrefix)app.scrim.shared` — the identifier that *lost* the wave-1
  reconciliation. The extension target it added is precisely the second process that mismatch
  silently breaks, and the symptom is a registered location that looks empty.

- 2026-08-15 03:42 **SCR-0004 merged, and the schema key fix landed behind it — deliberately before
  SCR-0005.** 187 tests, 10 skipped, 0 failures. The extension target now exists and builds a real
  `.appex`, which also makes SCR-0001's [ENTITLED] lane runnable for the first time.

  **The key fix found a second defect the spec review could not see.** Changing `items` and `pins`
  to `PRIMARY KEY (domain_id, file_id)` broke three things immediately: `pin_membership`'s foreign
  key pointed at `pins(file_id)`, which SQLite accepts at `CREATE` and then rejects at runtime with
  *"foreign key mismatch"*; GRDB's filter-by-primary-key requires a single-column key; and — the
  real one — **`item(fileId:)` and `removePin(fileId:)` had the same defect as the schema.** Neither
  can address a row without a domain, so both would have returned or unpinned whichever account's
  copy SQLite handed back. A review reading the spec could not have found that; only compiling
  against the corrected schema did.

  Three of the four deferred children are now closed, including the live divergence where SCR-0002
  shipped sign-out clearing the account record that SCR-0004 forbids.

- 2026-08-15 03:32 **The out-of-family review pass is complete: 18 specs reviewed, every finding
  applied.** What it changed, beyond the individual fixes:

  - **Three defects would have destroyed or lost user data.** Editing a Google Doc would have deleted
    it from Drive (`excludedFromSync` downloads the item and every descendant, then calls
    `deleteItem`). A Shared Drive delete would have reported success while the file survived, because
    every Drive write omitted `supportsAllDrives` and a 404 was read as "already gone". And search
    would have upserted Drive's five-field default list over a fully enumerated row, nulling its
    checksums and derived `contentVersion`.
  - **One marketed feature had no implementing owner.** Seven specs read the pin set; none wrote it.
    Seven references across four specs pointed at SCR-0015 as though it were the implementer, and it
    is a spike whose clause 22 says its code is not promoted. Now SCR-0019.
  - **Roughly a dozen acceptance criteria could not do their job** — unfalsifiable (an empty pin set
    compared to itself; `nextPage ≤ 500 bytes` on an implementation that never pages), unsatisfiable
    (`fetchContents` "returns no `Progress`", against a non-nullable signature), or enforcing the
    defect (AC10 requiring `serverUnreachable` for rate limiting, which `DESIGN.md` forbids).
  - **The research corpus contradicted the shipping headers repeatedly, and specs followed the
    corpus**: `globalProgress` idling at 0 rather than 1/`finished`; `isDownloaded` as evidence in
    three separate specs, when it is ignored on a replicated extension; the Sharing decoration as an
    image when the header says it is a string from the `Label` key; `size` absent on Workspace files
    when Google says it is present.
  - **Eleven schema additions were scattered across seven specs**, each stated where it was needed
    rather than where it is owned. Consolidated into SCR-0001, with the field-mask half in
    `plan-SCR-0005`.

  **Two corrections overturned edits made in this same session**, which is the part worth keeping:
  `notAuthenticated` for a Workspace stub write (a second review disagreed with the first and the
  header settled it), and per-container `signalEnumerator` in SCR-0009 (I propagated SCR-0005's error
  into a clause that had been accidentally right). Applying review findings mechanically would have
  shipped both.

- 2026-08-15 03:20 **One header sentence invalidated a pattern, and I had just propagated it.**
  `NSFileProviderManager.h`: *"When using `NSFileProviderReplicatedExtension`, only call this method
  with `NSFileProviderWorkingSetContainerItemIdentifier`. Other container identifiers are ignored.
  The system will automatically propagate working set changes to the UI, without explicitly signaling
  the containers currently being viewed in the UI."*

  SCR-0005 clause 19 required one `signalEnumerator` per affected parent container and its AC7
  asserted those calls were made — a criterion that would go green over calls the system discards.
  **I made it worse before I made it better:** SCR-0009 clause 13 had been accidentally right
  (working-set only), a review told me to add per-container signalling citing clause 19, and I
  applied it. Both are now correct and each carries the reason inline so it is not "fixed" a third
  time.

  **Swept every spec for the same pattern.** SCR-0018 and SCR-0019 already signal `.workingSet`
  correctly; the SCR-0002 / SCR-0004 / SCR-0006 mentions are about *ownership* of the
  `signalErrorResolved` signal, not per-container calls. Only 0005 and 0009 carried the defect.

  The finding came from the SCR-0019 triage agent, which read the header while specifying a feature
  that depends on it — worth noting because it is the second time a *builder or triager* reading
  first-party sources has corrected a reviewer, after the SCR-0008 plan corrected the store's
  observation model. Reviews are not the only place defects surface.

  **The real consequence outlives the fix:** working-set membership is the delivery mechanism, not
  bookkeeping. A change reaches the folder on screen only because the affected item is in the working
  set, which makes SCR-0005 clause 20's membership rules load-bearing for correctness.

- 2026-08-15 03:12 **Merge-review checkpoint for SCR-0008, noted while it builds.** SourceKit warned
  on `ProgressObserving.swift`: *"Passing reference to non-`@objc dynamic` property
  `fileCompletedCount` to KVO method `observe(_:options:changeHandler:)` may lead to unexpected
  behavior or runtime trap."* Swift's typed key-path KVO requires `@objc dynamic`, and `NSProgress`'s
  `fileCompletedCount` is not that from Swift's side.

  This is exactly the failure SCR-0008's own Risks section puts first — "Failing to retain
  `globalProgress` produces a menu bar that never moves and looks like a sync failure" — reached by a
  different route. It will **not** fail the gate: it is a warning, and a unit test driving a fake
  progress object never exercises the real KVO path, so only AC14 (device) would catch it, late.
  Check it at merge: either use `\.fileCompletedCount` via `NSObject.observe` on a genuinely
  KVO-compliant path, or observe with the string-keypath API and say why. Do not accept a green
  `swift test` as evidence this works.

- 2026-08-15 03:07 **A marketed feature had no implementation item. SCR-0019 allocated.**
  `MARKETING-FEATURES.md` row 3 sells "Keep a folder offline … still there after a reboot", and the
  backlog had a **spike** (SCR-0015, whose clause 22 says "neither arm's code is promoted into the
  shipping feature"), a **menu action** (SCR-0010), an **eviction feature that depends on the pin
  set** (SCR-0016), tables for it (SCR-0001), and four surfaces that render it (SCR-0008, 0009,
  0014, 0018). **Nothing wrote it.**

  It surfaced from the vacuous-pass angle rather than from reading the plan: SCR-0010's AC10/AC11/AC15
  assert the pin set is "unchanged", and an empty set compared to itself is unchanged — so those
  criteria would have gone green the day the empty-store fixture was written, on a feature nobody had
  built. That is the third time this run that "which acceptance criterion could pass while the
  feature is broken?" found something a straight read of the spec did not.

- 2026-08-15 03:10 **The out-of-family review lane has become the most productive thing in this run,
  and it is worth saying why so it is not treated as optional later.** It runs on grok-4.6 via xAI,
  so it costs the Anthropic gateway nothing and cannot starve a build wave — which is what makes it
  the right work to do *alongside* builds rather than instead of them. Across ten specs it has found:

  - a **data-loss path** (SCR-0007 R24: `excludedFromSync` makes the system download an item and
    every descendant and then `deleteItem` it — editing a Google Doc would have deleted it);
  - a **silent-corruption path** (SCR-0007: every Drive write omitted `supportsAllDrives`, so a
    Shared Drive delete 404s, is read as "already gone", and reports success while the file survives);
  - a **schema defect in merged code** (SCR-0001: `items`/`pins` keyed on `file_id` alone, so two
    accounts sharing one Shared Drive collide);
  - an **API that does not exist** (SCR-0008 c20: `NSFileProviderManager.domains`);
  - **two mechanisms that do nothing** on a replicated extension (SCR-0009 c5's
    `isDownloaded`/`isDownloading`; SCR-0009 c13's `metadataVersion` bump);
  - and a **corpus claim that contradicts the header** (SCR-0008: `globalProgress` idles at 1 and
    `finished`, not at 0 — the spec followed `claude-local.md` over the SDK).

  The pattern worth carrying: **the majority are cross-spec contradictions, which single-spec review
  structurally cannot find**, and several passed their own acceptance criteria while broken. Two of
  the corrections overturned text *this session* had just written and been confident about.

- 2026-08-15 03:00 **A schema defect is sitting in merged code, and it is the highest-priority item
  in the project right now.** `items` and `pins` are keyed `PRIMARY KEY (file_id)` while carrying
  `domain_id` as an ordinary column; `pin_membership` is keyed `(pin_root_id, file_id)`. Drive
  `fileId` is unique per *resource*, not per account — so two signed-in accounts that both belong to
  one Shared Drive (SCR-0004 AC2 mounts two accounts; SCR-0005 c2 enumerates Shared Drives under each
  root) produce the same `fileId`, and the second account's insert is a collision or a silent
  overwrite.

  SCR-0001's own Risks section predicted this as "if a domain column is ever forgotten". The column
  was not forgotten — it is on both tables. **The key was.** A version-number-only migration test
  passes a `fileId`-only primary key, which is why review found it and the suite did not.

  Nothing has written production data, so this is a migration edit rather than a data migration —
  **but only until SCR-0005 populates `items`.** It is a prerequisite of SCR-0005, not a cleanup
  after it. Not fixed in this turn deliberately: SCR-0004 and SCR-0008 are building against main
  right now and SCR-0008's plan already expects to add schema v2 tables, so the edit goes in with
  whichever of them touches `Migrations.swift`, or immediately after they merge.

- 2026-08-15 02:55 **Wave 1 complete: all three items merged.** 107 XCTest tests, 6 skipped, 0
  failures on the merged tree — the first time SCR-0001's store and SCR-0002's auth have been
  compiled against each other. Two things worth carrying forward.

  **The App Group identifier was a real cross-item conflict, not a mechanical one.** SCR-0002 shipped
  `group.scrim.fledgeling.app`; SCR-0001 declared `$(TeamIdentifierPrefix)app.scrim.shared`. They must be
  identical or the two processes never share a container — and the failure is silent: no crash, no
  entitlement error, just a registered domain that looks empty, which is exactly the symptom
  SCR-0001's own agent named when it fixed the unentitled-container bug. Settled out-of-family toward
  `group.scrim.fledgeling.app`: Xcode's capability requires the `group.` prefix, and only a `group.*` id can
  also serve as a keychain access group, which SCR-0002 needs for the refresh token. `AppGroupContainer`
  takes the id as a parameter, so only entitlements and docs had to conform.

  **`swift test` reports twice and one of the reports lies.** The tail of the run reads
  `Test run with 0 tests in 0 suites passed` — that is swift-testing finding no swift-testing suites,
  sitting *after* XCTest's real `Executed 107 tests`. Reading the tail alone turns a 107-test pass
  into a zero-test pass, and would turn a zero-test regression into a green one. Grep
  `Executed [0-9]+ test`, never the last line.

  **SCR-0001 merged `partial`, deliberately.** Its [SPM] lane is green; AC4 [ENTITLED] and AC11 (the
  WAL-across-sandbox spike verdict) are open and recorded as open in
  `docs/spikes/SCR-0001-wal-spike.md`. They need signed App-Group-entitled processes, which need the
  extension target SCR-0004 has not built yet — a genuine circularity the spec anticipated with its
  [SPM]/[ENTITLED] split. Merging was the only non-deadlocking option; **the store therefore ships
  unverified at the sandbox boundary and that is not a formality.** If AC4 fails later, the fallback
  (R20: per-process store + XPC) is a materially larger build, so it should be run as soon as
  SCR-0004 produces an extension target rather than at the end.

- 2026-08-15 02:35 **SCR-0002 merged — the first item to land.** 2 commits, gate green post-rebase in
  its own worktree (pnpm typecheck + build, swift build + test: 58 tests, 3 skipped, 0 failures, run
  twice). The salvaged commit turned out never to have compiled — `PKCE.makeVerifier` was missing its
  `return` and `Package.swift` named three targets that did not exist — which is exactly why the
  resume brief told each agent to treat salvaged work as an unreviewed draft rather than a baseline.
  **The merge gate had a defect of its own and it was fixed rather than skipped:** a fresh worktree
  has no `node_modules`, so `pnpm typecheck` died with `turbo: command not found` — the gate could
  not run at all, which is not the same as the item failing. `merge-item.sh` now installs deps first
  and fails loudly if the install fails, because a gate that silently does not run is
  indistinguishable from one that passed.
  Three device-lane items are parked with reasons and skipped tests present: A14/A15 and the live
  loopback bind, all of which need a signed build. Two judgement calls the agent flagged and I am
  letting stand: `maxRefreshAttempts = 8` (R21 names no bound, and unbounded retry suspends a caller
  forever), and `openid`/`email` added to the scope set because the id_token is the only in-scope way
  to get the account identifier R10 keys storage by — that one widens the consent screen and is
  listed under Needs input.
- 2026-08-15 02:30 **Out-of-family reviews are the work that fits alongside a build wave.** They run
  on xAI via the grok CLI, so they cost the exhausted Anthropic gateway nothing and cannot starve the
  three build agents — which is why this is the right parallel work rather than more builders.
  SCR-0004 done and applied (six defects, four decisions, `f1ce434`); SCR-0001, SCR-0007 and SCR-0008
  running. **SCR-0001 is being built while it is reviewed**, deliberately: its findings are held for
  merge rather than edited into the spec underneath a running agent, because editing a spec mid-build
  is how the earlier stale-spec risk was created.
  Still unreviewed after these: SCR-0009 to SCR-0013.
- 2026-08-15 02:20 **SCR-0004 reviewed out-of-family and all four open questions decided.** Six
  defects, three of them contradictions with *other* specs that no single-spec pass could catch. The
  worst was silent: removal deleted the account record but never the domain-scoped sync rows, and
  SCR-0001 R4 forbids the host from writing them — so a removed-and-re-added 100k-item account left a
  100k-row corpse in the store while AC8 stayed green. Requires a `purgeDomain(_:)` host exception in
  SCR-0001 and a `domainIdentifier` field in SCR-0002; both are recorded in SCR-0004's own
  "Cross-spec changes this review requires" section rather than applied, because both specs are
  currently being built.
- 2026-08-15 16:10 **Capacity returned; wave 1 resumed in place, not restarted.** A one-agent
  probe (`wf_cd89e44c-d3c`) came back `{"alive": true}`, so the three parked items are building
  again as `wf_4d05619b-b0f`. Each agent is pinned to the worktree and branch its salvaged
  commit already lives on, because all three branches are one commit ahead of their merge-base
  — starting over would have discarded 2,994 lines and risked conflicting with them
  (workflow-resume §6: *branch ahead of main means real work survived; resume there*).
  Each agent is told the salvaged commit is an unreviewed draft by someone else, not a
  baseline to preserve, and that a test deleted to make the gate green is a failure. Ledger
  flipped Parked → Running for 0001/0002/0003: they are genuinely in flight, and a terminal
  status on an item being built is a lie the drained gates would have accepted.
- 2026-08-15 02:03 **SECOND WAVE KILLED BY THE SAME INFRASTRUCTURE FAILURE.** All three builds died:
  SCR-0002 and SCR-0003 on 503 `no-eligible-account / over_reserve` ("9 of 11 accounts at or
  over their usage reserve"), SCR-0001 on a 429. Both workflows reported `completed` and
  returned empty. The stall watcher fired correctly at 45m.
  **Nothing was lost.** Each worktree's uncommitted work was committed in place before
  anything else — 2,994 lines across three branches, marked WIP and UNVERIFIED (no gate ran,
  no tests ran, no agent reported). The branches are:
    · `worktree-wf_4cedf42e-376-1` — SCR-0001, 17 files, SyncStore + spike helper + tests
    · `worktree-wf_1e547e2a-014-1` — SCR-0002, 7 files, AppCore/Auth
    · `worktree-wf_1e547e2a-014-2` — SCR-0003, 2 files, design-tokens
  All three items are **Parked**, not failed: the code is a starting point for a resumed
  build, and resuming beats restarting because the branches are ahead of the merge-base.
  A workflow resume recovers nothing here — journals show 0 results for every run, and
  replay stops at the first cache miss, so the outstanding items get built directly when
  capacity returns.
- 2026-08-15 02:03 **This is now the binding constraint on the whole run, not a transient.** It has
  killed two consecutive build waves roughly an hour apart. Specs, reviews, plans, mocks and
  the icon are all done and committed; the remaining work is 18 builds, and none of them can
  run while the gateway is over reserve. Escalated to the user.
- 2026-08-15 00:47 SCR-0001 build started (`wf_4cedf42e-376`) in parallel with the spec-fix run. It is
  the only item both fully unblocked and NOT in the fix set — its review completed in-family,
  so its spec is settled while nine others are still being corrected — and it blocks three
  items. Code and specs are disjoint paths, so the two runs cannot collide.
  The runner is told explicitly that R1's WAL spike CANNOT be answered by an unsandboxed SPM
  helper, per the spec's own warning that faking it is "the most likely way the feature ships
  broken", and that a parked spike with a written reason beats a green tick. Its verifier
  checks that specific substitution first.
- 2026-08-15 00:45 gateway RECOVERED — a one-agent probe returned in 2.5s. Wave 1 can be rebuilt, but
  not yet: the nine out-of-family reviews recorded ~35 defects and building from a defective
  spec propagates it. `wf_a11c1384-026` fans the fixes out, one agent per spec, each given
  its own review file. Each finding must be FIXED, REJECTED with a reason, or ESCALATED —
  a cross-spec contradiction has exactly one correct home, so agents may not edit a sibling
  spec to "resolve" a disagreement. Rejection is explicitly allowed: out-of-family does not
  mean correct, and some findings may be stale because a dying in-family reviewer had already
  edited the file (SCR-0017 demonstrably was).
  Wave 1 rebuild follows once the specs settle.
- 2026-08-15 00:41 **WAVE 1 PRODUCED NOTHING. Both workflows reported `completed` and neither was.**
  · wave 1 (`wf_907b51c1-a4f`): 4 agents, 1 done, 3 dead — all HTTP 503
    `no-eligible-account / over_reserve`, "9 of 11 accounts at or over their usage reserve".
    Returned `{"items":[]}`. Only plan-SCR-0002 survived, committed in its worktree.
    SCR-0001/0002/0003 are back to `Ready for work`; the three worktrees still exist and
    hold nothing but that one plan.
  · pre-triage (`wf_6062eb57-def`): 36 agents, 27 done, **9 review agents dead**, same cause.
    So 9 of 18 specs shipped unreviewed while the run said `completed`.
- 2026-08-15 00:41 **Out-of-family review recovered, and it is no longer a downgrade.** The exhaustion is
  specific to the workflow agent gateway (127.0.0.1:8787). The Grok CLI answers normally, and
  grok-4.6 is a DIFFERENT MODEL FAMILY — the property Codex was being used to buy. All nine
  unreviewed specs went through it at high effort; findings verbatim in `docs/reviews/`.
  It immediately found defects nine in-family reviews had not, including three cross-spec
  contradictions: SCR-0017 cites SCR-0005 for the opposite of what 0005 says (trash is a
  re-parent via `didUpdate`, not `didDeleteItems`; `version` is explicitly kept out of
  `contentVersion`), SCR-0018 classifies the 750 GB/day upload block as `driveFull` and so
  routes the user to the wrong fix, and SCR-0003 contains a regex test that bans copy
  `MARKETING-FEATURES.md` requires. It also found my own praised quota floor in SCR-0015 to
  be circular. **These are unfixed. Fixing them is the next body of work, before any rebuild.**
- 2026-08-15 00:13 plan review, SCR-0002 (spot-check, not a gate). Quality is high and it caught a
  gate defect on its own: SwiftUI views placed in `Sources/AppMain` are compiled only by
  Xcode, so R26-R28 would have shipped OUTSIDE `swift test`. The plan adds an `AppUI` SPM
  target so `swift build` covers them, and updates `docs/TESTING.md` in the same change.
  It also enforces `code_challenge_method=S256` structurally (one URL producer, unconditional)
  rather than by convention, and orders the work so the redaction boundary exists before
  anything that could log a token. Wave 1 remains in the plan phase: 2 of 3 plans written.
- 2026-08-15 00:12 STALE-SPEC RISK in wave 1, mitigated not eliminated. I reported pre-triage complete
  when 18 spec *files* existed; the review stage was still running (journal: 33 started, 19
  results). Three specs were edited afterwards, and the wave-1 worktrees branched from
  db62e1d — before those edits. Two of the three edits are clarifications. The third is
  material and lands on a wave-1 item: SCR-0003's pricing moved from "open question" to
  PROHIBITED COPY, so its build agent may ship pricing the corrected spec forbids.
  The save is accidental but real: the verify stage reads the spec by ABSOLUTE main-repo
  path, not the worktree copy, so it evaluates against the corrected text and will catch a
  pricing violation. Confirm that specifically at SCR-0003's merge, and rebase every wave-1
  branch onto main before merging so the corrected specs are in the tree.
  Lesson recorded: file existence is not workflow completion — check the run, not the files.
- 2026-08-15 00:10 LEDGER DRIFT, found and repaired. Setting wave-1 statuses with a regex on
  `| SCR-000N |` also matched that id where it appears in another row's **Depends on**
  cell, so SCR-0004 and SCR-0008 were silently marked Running and given worktrees they do
  not own. An id in a dependency column is indistinguishable from an id column to an
  unanchored pattern. Both rows restored to `Ready for work`. Status and worktree are now
  written positionally by `scripts/ledger.py`, which refuses to report success unless the
  number of rows it changed equals the number of ids it was given. The worktree column for
  the running three names the workflow rather than a per-item path, because the agent→
  worktree mapping is assigned by the runtime and has not been verified from this side.
- 2026-08-15 00:09 wave 1 started — SCR-0001, SCR-0002, SCR-0003 (the three items with no unmerged
  internal deps), workflow `wf_907b51c1-a4f`. Each runs plan → build → verify as a pipeline
  in its OWN git worktree, so parallel builds cannot collide; runners commit to their branch
  and stop before merge. Verify is in-family and logged as a downgrade. Three concurrent is
  within the 5-cap for implementation runners.
- 2026-08-15 00:08 pre-triage COMPLETE. 18/18 specs written and adversarially reviewed (in-family —
  codex still rate-limited). Specs run 182-265 lines. Briefs moved to
  `docs/features-to-triage/consumed/` rather than deleted, and each spec's `Brief:`
  back-reference was rewritten to the new path so traceability survives; the queue-empty
  gate globs the top level only, so archiving satisfies it without losing the source.
  Spot-check of SCR-0015 (the panel's central disagreement): the spec carries both arms with
  citations, identifies the precise unanswered question (whether an already-enumerated
  subtree materializes when its root's policy changes), and derives a Drive-quota floor it
  then uses as a validity check — a run finishing faster than the floor is invalid, not fast.
- 2026-08-15 00:04 concurrency correction: this file claimed ≤5 concurrent while the pre-triage fleet
  ran at 14. The 5-cap governs implementation runners (worktrees, shared files, merges), not
  read-mostly stages whose writes are disjoint. Two triage agents independently re-verified
  claims against the macOS SDK headers rather than trusting the research corpus — the same
  check that settled the panel's central disagreement.
- 2026-08-15 00:01 pre-triage fleet launched — workflow `wf_6062eb57-def`, 18 items through
  triage→adversarial-review as a pipeline (no barrier: each spec is reviewed the moment it
  lands). Ids were pre-allocated centrally, which is the only reason triage can fan out at
  all — the serial rule exists to protect LEDGER id allocation, and that write is already done.
  Spec review runs IN-FAMILY and is a logged downgrade: codex is rate-limited until 20 Aug.
- 2026-08-14 23:59 artifacts written, 18 ids allocated SCR-0001..SCR-0018, DESIGN.md authored. No slot started.

### If SCR-0016's runner does not return — what is in its worktree (recorded 2026-08-15 08:25)

Its agent went quiet for several minutes with no compiler running, so this is written while the
information is cheap rather than after a recovery has already started. **Nothing here needs doing
while it is alive**; `workflow-resume`'s rule holds — a dirty worktree is a build in progress, and
the recovery for a live run is to leave it alone.

`/Users/lukerhodes/Dev/scrim-SCR-0016` on `feat/SCR-0016`, 0 commits, 26 dirty paths, and the shape
is a finished-looking item rather than a fragment:

- **New:** `Sources/AppCore/Eviction/`, `Sources/AppUI/Eviction/`, `SyncStore/EvictionModels.swift`,
  `SyncStore/EvictionStore.swift`, and test directories under `AppCoreTests/`, `AppUITests/` and
  `SyncStoreTests/`.
- **Modified:** `Migrations.swift` (a `registerV8`, which is the correct next number — main's head is
  7 and nothing has landed on it since this branch was cut), `Models.swift`, `ExtensionStore.swift`,
  `AppGroupContainer.swift`, `FileProviderExtension.swift`, `StorageSection.swift`,
  `EvictionReporter.swift`, `DiagnosticsReport.swift`, `Redaction.swift`, plus
  `ARCHITECTURE.md`, `MARKETING-FEATURES.md`, `TESTING.md` and its own spec.

**Read-only review of what is there, so far so good.** `registerV8` freezes its three vocabularies as literals — `v8EvictionReasons`, `v8EvictionTerminationReasons`, `v8EvictionTriggers` — rather than deriving them from live `allCases`, and `EvictionVocabularyTests` carries `testTheFrozenReasonListAndTheEnumStillAgree()`, which is the pattern SCR-0019 established and the thing that stops a frozen literal going stale. It also has a negative control (`testTheSchemaRejectsNonEvictableChildrenAsAReason`) and a tombstone-trigger test. Both were lessons written into its dispatch brief, and both landed — which is evidence the brief-writing is doing work rather than only costing tokens.

**Recovery if it is confirmed dead:** commit in place on that branch and run the gate here — do not
re-dispatch, which would discard the work. **Expected merge conflicts either way:**
`ORCHESTRATOR.md`, `docs/MARKETING-FEATURES.md` and `docs/TESTING.md`, all three because main edited
them today. The v8 migration is clean.

