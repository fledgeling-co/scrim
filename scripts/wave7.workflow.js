export const meta = {
  name: 'scrim-wave7',
  description: 'SCR-0016 Reclaiming disk, honestly — the last consumer in the tail chain',
  phases: [{ title: 'Build', detail: 'one worktree, gate green, no merges' }],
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
(\`docs/reviews/decisions-<ID>.md\` where one exists), and was corrected again by the pass that wrote
your plan. **Where the plan and an older paragraph of the spec disagree, the plan is the later
reading** — it was written against the shipping SDK and says so at the point of disagreement.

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

const ALL = [
  {
    id: 'SCR-0016',
    what: 'Reclaiming disk, honestly',
    extra: `SCR-0019 merged this morning, which is what unblocked you: you consume its
\`clearPin(root:)\` and the ordered \`clearPin → waitForStabilization → evictItem\`. Keep those two
ideas apart. **Unpinning ends a commitment; it does not free disk. This feature frees disk.**
Conflating them is how a repair button deletes a user's offline files.

Your plan's first sentence is the shape and it is right: the run reports on work it cannot watch
happen, and its two reported quantities come from different places in different currencies. Build it
as a **pass structure, not a call-and-check loop** — enumerate the materialized set, issue eviction,
re-enumerate, diff. The error supplies the reasons; the enumeration supplies the counts.
\`bytesFreed\` is a diff of two enumerations, never a return value and never a free-disk delta.

Four SDK facts, each read from the shipping headers, that a plausible reading gets wrong:

1. **A failure names its offenders by URL, not by item identifier.** \`NSFileProviderError.h\` on
   \`NonEvictableChildren\`: "Each one has \`NSURLErrorKey\` set to identify the particular file or
   directory affected by this error." There is a translation step
   (\`getIdentifierForUserVisibleFileAtURL:\`) between the OS's report and ours, and R6's fallback
   lives at that translation rather than in the view.
2. **That list is "capped to an implementation-defined number."** So clause 7's re-drive is not only
   how you get past the first blocker — it is the only way blockers past the cap are ever seen. An
   engine that trusts one error to be the complete blocker set under-reports on a tree with many
   offenders and looks correct doing it.
3. **\`isDownloaded\` / \`isDownloading\` are ignored on a replicated extension**, so the call cannot
   tell you what it evicted. Materialization state comes only from
   \`enumeratorForMaterializedItems\`. AC10's \`isDownloaded == false\` assertion is not implementable
   and your plan replaces it.
4. **\`quotaPaused\` is not a fault.** \`ErrorClass\` groups it with \`rateLimited\` and \`offline\` under
   "the system working as designed"; \`driveQuotaExceeded\` is the fault. \`DESIGN.md\` forbids badging
   a non-fault.

**\`CommandName\` gains \`freeUpSpace\`.** SCR-0017 and SCR-0019 each added their cases to the same
closed enum and both merged; add yours in the obvious place.

**If you add a migration, its number is the next free one AT LANDING TIME, not at authoring time**,
and its column set and any CHECK vocabulary are **frozen literals** rather than derived from a live
enum. Four items in this fleet each wrote "the next migration" against a number that was free when
they started. Separately: \`registerV1\` derived its CHECK from \`WorkingSetReason.allCases\` and its
triggers from \`StoreLayout.tombstoneGuardedTables\`, so a v1 database already accepted a reason v1
never shipped — making the migration that widened it a provable no-op — and v1 tried to create a
trigger on a table four versions away. Both were found and fixed on 2026-08-15; see
\`Migrations.v1WorkingSetReasons\` and \`v6ConflictCauses\` for the shape.

One fixture trap that has now bitten twice: **do not insert a current model struct into an
old-version fixture database.** \`MigrationTests.seedV1\` builds its \`transfers\` and \`conflicts\` rows
as raw SQL naming only v1's columns, because a fixture written against a moving model stops being a
fixture the moment anyone adds a column.`,
  },
]

const requested = (typeof args !== 'undefined' && Array.isArray(args) && args.length > 0)
  ? args.map(String)
  : ['SCR-0016']
const ITEMS = requested.map(id => {
  const found = ALL.find(i => i.id === id)
  if (!found) throw new Error(`no brief for ${id} in wave7.workflow.js — add one rather than dispatching without it`)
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
