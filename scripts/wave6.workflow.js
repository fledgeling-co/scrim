export const meta = {
  name: 'scrim-wave6',
  description: 'SCR-0019 Keep Offline, for real — the shipping pin set, now that SCR-0015 has merged',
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
    id: 'SCR-0019',
    what: 'Keep Offline, for real: the shipping pin set',
    extra: `SCR-0015 merged this morning and **named no winner**, because it delivered the protocol
and the verdict function rather than a run — read \`docs/decisions/recursive-offline.md\` for what it
does and does not settle. Your plan already takes the declarative arm and gives its reason; build
that, and do not re-litigate it from the spike.

**Do not flatten ancestor pin state onto descendants.** The header already resolves this for you:
\`.inherited\` plus \`inheritedUserInfo\` and \`resolvedUserInfo\` are nearest-ancestor-wins. Writing a
per-descendant policy or decoration makes pinning a 10,000-child folder a 10,000-item metadata
burst, and the plan's \`ContentPolicyResolver\` is one pure function precisely so this stays a
three-case decision on the root.

Five SDK facts that a plausible reading gets wrong, each already paid for once here:

1. **There is no plist pre-flight alert.** \`NSFileProviderUserInteractions\`' \`action\` values are a
   closed set — Move, MoveOut, MoveIn, Copy, CopyOut, CopyIn, Trash, Create, Delete,
   ExcludeFromSync, Rename — and Keep Offline is not among them. The
   \`finder-preflight-alert.html\` mock is therefore presented by the **ScrimFileProviderUI**
   extension when the action runs, not declared in a plist. The declaring target *is* the receiver.
2. **There is no 10-item selection cap on a custom action.** One was proposed in review; no such cap
   exists in the SDK or the docs. Do not build a limit the framework does not impose.
3. **\`signalEnumerator\` takes only \`NSFileProviderWorkingSetContainerItemIdentifier\`** on a
   replicated extension — verbatim: "Other container identifiers are ignored." A per-folder signal
   after a fill is a call that does nothing and reads like a mechanism.
4. **\`nonEvictableChildren\`'s \`underlyingErrors\` name offenders by \`NSURLErrorKey\` — a URL, not an
   item identifier — and the list is "capped to an implementation-defined number".** Any copy or
   assertion that promises the user a complete list of what is holding a folder down is a promise the
   framework does not keep.
5. **Rate limiting, offline and \`quotaPaused\` are non-faults.** \`ErrorClass\` groups them under "the
   system working as designed"; \`driveQuotaExceeded\` is the fault. \`DESIGN.md\` forbids badging a
   non-fault, so a paused fill is a state, not an error record.

**R11's migration is v6, and freeze its vocabulary as literals.** The head is v5 as of this
morning's merge. A migration must never read a live constant: \`registerV1\` derived its CHECK from
\`WorkingSetReason.allCases\` and its triggers from \`StoreLayout.tombstoneGuardedTables\`, so adding a
case or a table retroactively changed what the identifier \`v1\` produced — a v1 database already
accepted SCR-0009's \`attention\`, which made \`registerV2\` a provable no-op, and v1 tried to create a
trigger on a table that would not exist for four more versions. Both were found and fixed today; see
\`Migrations.v1WorkingSetReasons\` for the shape. Write v6's column set and any CHECK as literals.

**Keys are composite.** \`pin_membership\` is \`(domain_id, pin_root_id, file_id)\` per R9 — overlapping
pins are independent, and folding a child pin into a covering ancestor loses the user's separate
choice the moment the ancestor is unpinned. A single-column FK to a composite parent key is accepted
by \`CREATE TABLE\` and fails at runtime with \`foreign key mismatch\`, and GRDB's
\`fetchOne(db, key: <scalar>)\` throws "Filtering by primary key requires a single-column primary key"
against one.

**\`CommandName\` gains \`pinRoot\` and \`unpinRoot\`.** SCR-0017 is in flight and widens the same closed
enum with \`keepMine\`/\`keepTheirs\`. That is a known textual conflict the serialized rebase resolves —
add your two cases in the obvious place and do not restructure the enum to avoid it.`,
  },
]

const requested = (typeof args !== 'undefined' && Array.isArray(args) && args.length > 0)
  ? args.map(String)
  : ['SCR-0019']
const ITEMS = requested.map(id => {
  const found = ALL.find(i => i.id === id)
  if (!found) throw new Error(`no brief for ${id} in wave6.workflow.js — add one rather than dispatching without it`)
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
