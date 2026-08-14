export const meta = {
  name: 'scrim-wave4',
  description: 'Build the items unblocked by SCR-0005, plus any wave-3 item whose agent died',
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
\`docs/plans/plan-<ID>.md\`. Both are current: every spec was corrected by an out-of-family review
(\`docs/reviews/review-<ID>.md\`), had its open questions settled in a decision pass
(\`docs/reviews/decisions-<ID>.md\` where one exists), and was corrected again on 2026-08-15 by the
pass that wrote your plan. **Where the plan and an older paragraph of the spec disagree, the plan
is the later reading** — it was written against the shipping SDK and says so at the point of
disagreement.

## Things this project has already got wrong, so you do not repeat them

- **\`swift test\` prints two summaries.** The last line is swift-testing's own empty suite
  (\`Test run with 0 tests in 0 suites passed\`). The real count is XCTest's earlier
  \`Executed N tests, with M skipped and 0 failures\`. Quote that one.
- **Defeat the turbo cache** when you report the web gate: \`turbo run typecheck build --force\`.
  A cached replay is not a run.
- **Verify framework claims against the shipping SDK, and prefer the compiler to the header.**
  Headers are under \`$(xcrun --show-sdk-path)/System/Library/Frameworks/FileProvider.framework/Headers/\`,
  but some annotations live in apinotes and are invisible there — \`didEnumerateSearchResults:\`
  reads fine in the header and is \`obsoleted: 3, renamed: "didEnumerate(_:)"\` to the compiler. When
  a name matters, typecheck a three-line probe rather than reading about it.
- **A gate that cannot fail is not a gate.** For every assertion you write, ask what would make it
  pass while the feature is broken, and close that hole. Roughly two dozen criteria in this project
  were unfalsifiable, unsatisfiable, or enforced the defect they guarded — including several that
  read \`isDownloaded\`, which a replicated extension ignores, so they reported the same value
  whatever the code did.
- **Do not delete or weaken a test to go green.** Where a requirement genuinely cannot be met here,
  leave its test present and explicitly skipped with the reason named, and report it.
- **Your plan's "prerequisites this plan does not own" are real.** Several items need a column or an
  enum case that SCR-0001 owns and that is listed in spec-SCR-0001's consolidated table. Add it
  there, as a forward-only migration, as your first commit — not by side effect from your own module.

## Git rules

Create your own worktree off current \`main\` and work only inside it. Commit there. Do **not**
merge, rebase onto main, push, or touch another worktree — the orchestrating session serializes
every merge. Do not spawn subagents.
`

phase('Build')

// Edit this list at dispatch: the wave-3 re-runs go in only if their agents actually died,
// confirmed against git (`rev-list --count` on the branch), never against a cached claim.
const ITEMS = (typeof args !== 'undefined' && Array.isArray(args) && args.length > 0)
  ? args
  : [
      {
        id: 'SCR-0006',
        what: 'fetchContents — the download path that makes a dataless file real',
        extra: `\`fetchContents\` returns a **non-nullable** \`NSProgress\`; returning nil is not
available to you, and a caller that idles at 0 is a progress nobody advanced rather than a progress
nobody returned.

Your plan flags one thing SCR-0012 depends on: an interactive-fetch count it can read to know when
to yield. Ship the seam even though its only consumer is not merged yet — SCR-0012's double returns
zero until then, and a count that does not exist is a scheduler that never yields.`,
      },
      {
        id: 'SCR-0007',
        what: 'uploads — createItem, modifyItem, deleteItem and the resumable path',
        extra: `Four corrections landed in your spec on 2026-08-15 and they change the build:

1. **There is one clause 22.** The duplicate said only "marks the queue row terminal" — no
   completion handler — and the header is explicit that a missing completion makes the system retry
   the creation. Cancel calls the handler exactly once with the cancellation tuple.
2. **Idempotency is \`files.generateIds\` plus Drive's 409**, not \`appProperties\` plus
   \`files.list\`. No criterion may assert a \`files.list\` on the replay path; AC4 asserts there is
   none.
3. **Chunk size is fixed at 8 MiB** (32 x 256 KB), no longer deferred.
4. **The state set is SCR-0001's shipped \`TransferState\`** — \`pending\`/\`inFlight\`/\`completed\` —
   not the presentation words. SCR-0008's \`TransferRowMapping\` owns the translation and already
   exists; do not rename merged code.`,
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

Report the real \`Executed N tests\` line, and confirm **no existing test disappeared** — the count
on main at dispatch is in your brief's baseline and yours should be above it.

Report \`partial\` honestly where a criterion is device-gated and genuinely cannot run here. Several
in this project are, and a parked criterion with a named reason is worth more than a green tick
nobody checked.
${COMMON}`,
  { label: `build:${it.id}`, phase: 'Build', schema: REPORT, effort: 'high' }
)))

return built.filter(Boolean)
