export const meta = {
  name: 'scrim-wave5',
  description: 'The tail chain: SCR-0015 first (it is dispatchable now), then the wave-4 dependants',
  phases: [{ title: 'Build', detail: 'one worktree each, gate green, no merges' }],
}

const REPO = '/Users/lukerhodes/Dev/scrim'

const REPORT = {
  type: 'object',
  required: ['id', 'state', 'gateOutcome', 'summary'],
  properties: {
    id: { type: 'string' },
    state: { enum: ['complete', 'partial', 'blocked'] },
    gateOutcome: { type: 'string', description: 'the exact commands run, and the real Executed N tests line' },
    branch: { type: 'string' },
    committed: { type: 'boolean' },
    summary: { type: 'string', description: 'at most 12 lines' },
    openIssues: { type: 'array', items: { type: 'string' } },
  },
}

const COMMON = `
## How this repo works

Read \`CLAUDE.md\` and the two operating specs it names before writing code, and \`DESIGN.md\` before
any user-facing surface. Your spec is \`docs/specs/spec-<ID>.md\` and your plan is
\`docs/plans/plan-<ID>.md\`. Every spec was corrected by an out-of-family review
(\`docs/reviews/review-<ID>.md\`), had its open questions settled in a decision pass
(\`docs/reviews/decisions-<ID>.md\` where one exists), and was corrected again on 2026-08-15 by the
pass that wrote your plan. **Where the plan and an older paragraph of the spec disagree, the plan is
the later reading** — it was written against the shipping SDK and says so at the point of
disagreement.

## Things this project has already got wrong, so you do not repeat them

- **\`swift test\` prints two summaries.** The last line is swift-testing's own empty suite
  (\`Test run with 0 tests in 0 suites passed\`). The real count is XCTest's earlier
  \`Executed N tests, with M skipped and 0 failures\`. Quote that one.
- **Defeat the turbo cache** when you report the web gate: \`turbo run typecheck build --force\`.
- **Prefer the compiler to the header.** Headers are under
  \`$(xcrun --show-sdk-path)/System/Library/Frameworks/FileProvider.framework/Headers/\`, but some
  annotations live in apinotes and are invisible there — \`didEnumerateSearchResults:\` reads fine in
  the header and is \`obsoleted: 3, renamed: "didEnumerate(_:)"\` to the compiler. Typecheck a
  three-line probe when a name matters.
- **\`isDownloaded\` / \`isDownloading\` are ignored on a replicated extension.** Materialization comes
  from \`enumeratorForMaterializedItems\` or from the result of \`fetchContents\`. Several criteria in
  this project rested on them and reported the same non-signal whatever the code did.
- **A gate that cannot fail is not a gate.** For every assertion, ask what would make it pass while
  the feature is broken, and close that hole.
- **Do not run \`pnpm format\` in a worktree** — it reformats the whole repo (99 files) and two
  previous runners had to revert the noise.
- **Do not delete or weaken a test to go green.** Where a requirement genuinely cannot be met here,
  leave its test present and explicitly skipped with the reason named, and report it.

## Git rules

Create your own worktree off current \`main\` and work only inside it. Commit there. Do **not**
merge, rebase onto main, push, or touch another worktree — the orchestrating session serializes
every merge. Do not spawn subagents.
`

phase('Build')

// All four wave-5 briefs live here, but **the default dispatches SCR-0015 alone**, because it is
// the only one whose dependencies have merged. The other three are gated on wave 4:
//
//   SCR-0011, SCR-0012  need SCR-0006 (`ContentFetcher`, `StagingLocation`,
//                       `WorkspaceContentProviding`) — a consumer cannot consume an unmerged seam
//   SCR-0017            needs SCR-0007 (`CloneStore`, `DriveWriting`, `LocalChangeCoordinator`,
//                       `TransferJournal`)
//
// Select them by id once those merge, e.g. `args: ["SCR-0011", "SCR-0012"]`. Passing ids rather
// than whole item objects is deliberate: the briefs are reviewed here, and an inline object passed
// at dispatch would bypass that review.
const ALL = [
      {
        id: 'SCR-0015',
        what: 'the measurement spike that settles how recursive offline actually works',
        extra: `**This is a spike. Nothing here ships** — SCR-0019 is what ships, and clause 22 says
the arms are not promoted. The deliverable is a protocol plus a verdict function, in a separate
\`SCRIM_PIN_SPIKE\`-gated SPM target with spike-prefixed types, so nothing collides with SCR-0016's
eviction or SCR-0019's pin engine.

Three corrections landed in your spec on 2026-08-15 and each changes the experiment:

1. **A7 named a mechanism that does not exist.** "File Provider metrics export" appears once in the
   shipping SDK as CloudKit-console telemetry retrieved after the fact; there is no runtime call
   returning materialized counts. The witness is host-side \`enumeratorForMaterializedItems\` plus
   \`NSFileProviderMaterializedSetDidChange\` — better than availability alone, because it is observed
   from the **host** and survives the \`SIGKILL\` of the extension that R12 performs.
2. **AC2's start state is two-phase, and the old one made gate zero unmeasurable.** \`evictItem\` on
   the root makes every directory dataless, and the header says the system may drop items whose
   parent is not materialized — so a fully-evicted tree can leave nothing already-enumerated, and
   Arm A then returns the null result Q1 predicts **for the wrong reason**. Evict, then re-establish
   a folder skeleton with \`requestDownloadForItem\` per folder. State the cost rather than hiding it:
   neither arm's wall clock then includes discovery, which understates Arm B.
3. **Per-item \`isDownloading\`/\`isDownloaded\` transitions are not recorded** (R14). They are ignored
   on a replicated extension, so an arm measured through them reports the same non-signal whatever
   it did — a measurement that cannot distinguish the arms is worse than none, because it looks like
   data.

The validity gate must not be circular: fixture totals come from a committed manifest recorded
independently of the code under test. An out-of-family review found AC6 gating on a figure the run
computed from its own item count.

Rate limiting is normal operation. 403/429 is a recorded metric, never a pass/fail and never a
reason to pick an arm.`,
      },
      {
        id: 'SCR-0011',
        what: 'Google Docs, Sheets and Slides — the items that are not files',
        extra: `**The framework has no vocabulary for "not a file", so every refusal this feature
makes is spelled as a success.** Four of them, and in each case the plausible-looking alternative
destroys something:

1. **A \`.contents\` write to a stub is rejected by returning success with
   \`shouldFetchContent == YES\`**, which restores the stub. Two alternatives were proposed in review
   and both are wrong. \`NSFileProviderError.excludedFromSync\` — verbatim: "The system will ensure
   that the item (and any descendents …) are downloaded, and then issue a \`deleteItem\` call" — would
   have **deleted the user's Google Doc from Drive**. \`notAuthenticated\` (-1000, "The user
   credentials cannot be verified") makes the system "back off until the next time it is signalled",
   stalling the whole domain and telling a signed-in user they are signed out.
2. **A finished \`Progress\` is 1/1, not 0/0.** Measured on this machine:
   \`Progress(totalUnitCount: 0)\` reports \`isFinished == false\` and \`fractionCompleted == 0.0\`, so
   the "both zero" form a review specified satisfies the stated equality while being an unfinished,
   0% progress. Assert \`isFinished\`.
3. **Menu absence, not a disabled item** — there is no documented way to show a custom action
   disabled rather than absent.
4. **Keep Offline is offered on a Workspace item and downloads nothing** (clause 13). Its old
   acceptance criterion said the predicate matches nothing; that criterion has been replaced, because
   an action that silently vanishes teaches the user nothing while one that appears and explains
   itself is the row's whole point.

You consume \`WorkspaceContentProviding\` and \`StagingLocation\` from SCR-0006 — clause 9 is the real
implementation of the protocol SCR-0006 reserves. \`app.scrim.canExport\` is an admitted eighth
\`userInfo\` key (SCR-0010 R6).`,
      },
      {
        id: 'SCR-0012',
        what: 'previews without downloading — the thumbnail scheduler',
        extra: `**The disk cache key is two components, \`{fileId, thumbnailVersion}\`, not three.**
No documented parameter exists for requesting a thumbnail at a chosen size, so \`requestedSize\` is
neither a key component nor a URL parameter — keying on it fragments the cache by a value Finder
chooses and we cannot influence, while every entry holds identical bytes. The research corpus
proposes three components; it assumed a size parameter that does not exist. The structural assertion
is the one that cannot be faked: **the URL builder takes no size argument**.

Three criteria were added on 2026-08-15 because the originals could not fail:

- **AC4c** — the retry bound is a hard cap, not per-class: at most two image GETs and one
  \`files.get\` per item per batch. A 401 followed by a 403 is the only sequence that tests it; a
  per-class counter satisfies AC4 and AC4b while permitting three GETs.
- **AC7b** — a **system**-initiated \`fetchContents\` (\`isSystemRequest == true\`) must **not** freeze
  the scheduler. Without it, R14's freeze is satisfiable by halting on any fetch at all, which stalls
  previews through every background fill.
- **AC10** — on cancel, \`completedUnitCount\` equals the handlers that ran and stays short of the
  total, or an implementation can complete the progress to full and report a batch that never
  finished.

You extend SCR-0006's \`ContentFetcher\` for the interactive-fetch count. \`isDownloaded\` is ignored
on a replicated extension and is not evidence of anything.`,
      },
      {
        id: 'SCR-0017',
        what: 'never overwrite — conflict detection and the conflict copy',
        extra: `**The guarantee is an ordering inside a callback whose length the system controls,
and the only copy of the local bytes is the system's clone URL, unlinked the instant the handler
returns — so returning the server item *is* the discard.** Make the loss state unconstructable: the
success arm takes a \`ConflictCopyReceipt\` that only a Drive-confirmed \`files.create\` can mint, so
R2 is a type property rather than a code review. Build that first.

Four things to get right, each of which a plausible reading gets wrong:

1. **Read SCR-0005 clause 16 yourself.** A review claimed it routes trash to \`didDeleteItems\`. It
   says the opposite.
2. **\`baseVersion\` may carry \`beforeFirstSyncComponent\`.** Byte-compared it always mismatches, so
   it is a row in the decision table — otherwise clause 1 declares conflicts on files that never
   diverged.
3. **There is no numeric upload deadline in the SDK.** One was proposed for the conflict path and
   rejected: inventing a deadline manufactures a failure mode the framework does not have.
4. **The system's \`Progress.cancel()\` completes with \`(nil, [], NO, NSUserCancelledError)\`**, per
   the header and SCR-0007 R22 — not \`localVersionConflictingWithServer\`, which the decisions
   document maps it to. Build to the header and say so.

One trap in merged code: the shipped \`Conflict\` row's \`local*\` columns are the **conflict copy**
and \`remote*\` the original, which reads backwards. \`CommandName\` gains \`keepMine\` and
\`keepTheirs\` — the host cannot resolve a conflict directly because \`HostStore\` has no sync-state
write, so these are commands the extension executes.`,
      },
    ]

const requested = (typeof args !== 'undefined' && Array.isArray(args) && args.length > 0)
  ? args.map(String)
  : ['SCR-0015']
const ITEMS = requested.map(id => {
  const found = ALL.find(i => i.id === id)
  if (!found) throw new Error(`no brief for ${id} in wave5.workflow.js — add one rather than dispatching without it`)
  return found
})
log(`dispatching ${ITEMS.map(i => i.id).join(', ')}`)

const built = await parallel(ITEMS.map(it => () => agent(
`Implement ${it.id} — ${it.what} — in the Scrim repo at ${REPO}. Deliver what the spec asks, at the
scope it intends.

${it.extra || ''}

## Definition of done

From the root of your worktree, both exit 0:

    pnpm install --frozen-lockfile && pnpm typecheck && pnpm build
    cd apps/macos && swift build && swift test

Report the real \`Executed N tests\` line and confirm no existing test disappeared. Measure the
baseline in your own worktree before writing code rather than trusting a number in this brief — a
previous wave's brief carried a stale one and the runner was right to correct it.

Report \`partial\` honestly where a criterion is device-gated and genuinely cannot run here.
${COMMON}`,
  { label: `build:${it.id}`, phase: 'Build', schema: REPORT, effort: 'high' }
)))

return built.filter(Boolean)
