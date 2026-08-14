export const meta = {
  name: 'scrim-wave3',
  description: 'Build SCR-0005 (enumeration), SCR-0014 (diagnostics/rebuild) and SCR-0018 (failure classes)',
  phases: [{ title: 'Build', detail: 'three items, each in its own worktree, gate green' }],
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
\`docs/plans/plan-<ID>.md\`; both are current and both were corrected by an out-of-family review whose
findings are in \`docs/reviews/review-<ID>.md\`. Read the review — several clauses read the way they
do because the obvious reading was wrong.

## Things this project has already got wrong, so you do not repeat them

- **\`swift test\` prints two summaries.** The last line is swift-testing's own empty suite
  (\`Test run with 0 tests in 0 suites passed\`). The real count is XCTest's earlier
  \`Executed N tests, with M skipped and 0 failures\`. Quote that one.
- **Defeat the turbo cache** when you report the web gate: \`turbo run typecheck build --force\`.
  A cached replay is not a run.
- **Verify framework claims against the shipping SDK headers**, not against \`docs/deep-research/\`.
  The corpus has contradicted the headers repeatedly here and specs followed it — \`globalProgress\`
  idling at 0 when the header says 1/\`finished\`, \`isDownloaded\` as evidence when it is ignored on a
  replicated extension, a Sharing decoration described as an image when the header says it is a
  string. Headers are under \`$(xcrun --show-sdk-path)/System/Library/Frameworks/FileProvider.framework/Headers/\`.
- **A gate that cannot fail is not a gate.** If you write an assertion, ask what would make it pass
  while the feature is broken, and close that hole. Roughly a dozen criteria in this project were
  unfalsifiable, unsatisfiable, or enforced the defect they guarded.
- **Do not delete or weaken a test to go green.** If a requirement genuinely cannot be met here,
  leave its test present and explicitly skipped with the reason named, and report it.

## Git rules

Create your own worktree off current \`main\` and work only inside it. Commit there. Do **not**
merge, rebase onto main, push, or touch another worktree — the orchestrating session serializes
every merge. Do not spawn subagents.
`

phase('Build')

const ITEMS = [
  {
    id: 'SCR-0005',
    what: 'listing Drive and tracking changes — the four enumerators and the delta loop',
    extra: `**This item blocks seven others, so its correctness matters more than its speed.**

Three prerequisites are named in your plan and are not cleanup — do them first:
1. The working-set membership table with a **reason** column (spec clause 20). SCR-0001 has no such
   table, and the removal rule must be "remove when no reason remains" or SCR-0019/0007/0017 cannot
   add theirs later without a schema change.
2. The field mask and item-row columns listed in \`docs/specs/spec-SCR-0001.md\`'s consolidated table
   — \`drive_id\`, \`resourceKey\`, \`webViewLink\`, \`thumbnailLink\`/\`thumbnailVersion\`/\`hasThumbnail\`,
   \`shared\`/\`ownedByMe\`. Every one is free to request, and three downstream specs have already been
   found depending on a field nobody captured.
3. The \`(domain_id, file_id)\` key is **already fixed on main** — do not undo it. \`item(domainId:fileId:)\`
   and \`removePin(domainId:fileId:)\` take a domain because Drive's \`fileId\` is unique per resource
   and not per account.

Two settled facts your plan depends on: shared drives keep **separate change logs** from the user's
(Google's \`about-changelogs\`), so the loop reads N+1 logs with a token row each; and
\`signalEnumerator\` on a replicated extension is **working-set only** — other container identifiers
are ignored, so per-folder signalling does nothing.`,
  },
  {
    id: 'SCR-0014',
    what: 'diagnostics collection, location rebuild, and the launch orphan sweep',
    extra: `Your plan's ordering is deliberate: build \`Redaction\` and its test **first**, because it
decides everything the report can leak and the rest is assembly. Its test asserts fixture secrets
appear zero times **with a positive control**, so a test over an empty report cannot pass.

Rebuild is the dangerous half: try Apple's documented \`reimportItems(below:)\` **before** the
remove-and-re-add composition, and assert that ordering. A user pressing a button labelled "Rebuild"
gets the destructive path by default unless the code enforces it. The launch sweep calls SCR-0004
clause 21a's remove-only action and issues **no** \`add\` — re-adding an orphan recreates the orphan.`,
  },
  {
    id: 'SCR-0018',
    what: 'the failure classifier and the surfaces for each cause',
    extra: `The classifier is one pure function over \`(Drive status, Drive error body, transport
error, local errno)\` and it is the deliverable — no call site classifies inline.

**Three of the five causes are not faults.** Rate limiting, automatic eviction and offline are normal
operation, and \`DESIGN.md\` is explicit that presenting them as errors generates support load for a
system working correctly. \`isFault\` is therefore a property of the \`Cause\`, answered once, not a
judgement each view makes.

You also own \`signalErrorResolved\` / \`signalEnumerator(.workingSet)\` on recovery — SCR-0002 R24
assigned it to SCR-0004, which declined it, while SCR-0006 assigned it here, so nobody emitted it and
a domain would stay \`notAuthenticated\` after a successful sign-in.`,
  },
]

const built = await parallel(ITEMS.map(it => () => agent(
`Implement ${it.id} — ${it.what} — in the Scrim repo at ${REPO}. Deliver what the spec asks, at the
scope it intends.

${it.extra}

## Definition of done

From the root of your worktree, both exit 0:

    pnpm install --frozen-lockfile && pnpm typecheck && pnpm build
    cd apps/macos && swift build && swift test

Report the real \`Executed N tests\` line. The baseline on main is 187 tests / 10 skipped / 0
failures; your branch should be above it and **no existing test may disappear**.

Report \`partial\` honestly where a criterion is device-gated and genuinely cannot run here — several
in this project are, and a parked criterion with a reason is worth more than a green tick nobody
checked.
${COMMON}`,
  { label: `build:${it.id}`, phase: 'Build', schema: REPORT, effort: 'high' }
)))

return built.filter(Boolean)
