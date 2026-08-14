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

// Default is SCR-0015 alone: it is the head of the tail chain
// (SCR-0015 -> SCR-0019 -> SCR-0016) and its four dependencies have merged, while
// SCR-0011/0012/0017 still need SCR-0006 and SCR-0007 from wave 4. Pass `args` to
// dispatch a different set once those land.
const ITEMS = (typeof args !== 'undefined' && Array.isArray(args) && args.length > 0)
  ? args
  : [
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
    ]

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
