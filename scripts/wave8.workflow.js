export const meta = {
  name: 'scrim-wave8',
  description: 'SCR-0020 — the durable account and the composition root: the last item',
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
    id: 'SCR-0020',
    what: 'the durable account and the composition root',
    extra: `**This is the last item, and it is the one that makes the other nineteen reachable.**
Nineteen merged, every gate green, and the product cannot mount a Google Drive.

Read \`docs/specs/spec-SCR-0020.md\` and \`docs/plans/plan-SCR-0020.md\` — both were written for this
run and carry the measurements. The short version, taken on \`Sources/\` only with tests excluded:
\`DomainCoordinator\`, \`DeltaLoop\`, \`ThumbnailService\` and \`ConflictCommandExecutor\` are each
constructed at **zero** sites; \`OrphanSweep\` takes a \`DomainCoordinator\` so it is unreachable for
the same reason; \`FileProviderDomainManager.add\` has no caller; and \`App.swift\`'s \`onSignIn\` and
\`onOpenInFinder\` are empty closures.

**The root cause is not "somebody forgot to wire it up", and the extension's own code names it.**
\`FileProviderExtension.init(domain:)\` — the initialiser the *system* calls — sets every dependency
to nil and says why: assembling them needs a durable account record, and SCR-0002's
\`AccountRecordStore\` is in-memory. That comment is exactly right. SCR-0002 R16 deliberately depended
on the **protocol** so the credential layer could be built ahead of SCR-0001's store; SCR-0001 then
shipped without ever conforming to it. So \`InMemoryAccountRecordStore\` is the only conformance in
\`Sources/\`, \`AuthEnvironment\` and \`MenuBarEnvironment\` **default** to it, \`App.swift\` takes the
default, and there is no \`accounts\` table in the migrator.

Two consequences, neither subtle: sign in, quit, relaunch and you are **signed out**; and the
extension can never see the account even within one launch, because it is a separate process and an
in-memory dictionary does not cross a process boundary. The second is why host-side wiring alone
would not fix this, and it fixes your order — **the account first, the wiring second.** Commit one
is the migration plus the store conformance, and it is testable alone with no composition root
anywhere: write through a host-role handle, open a **second** store instance, read it back.

Things to get right:

1. **Remove the \`= InMemoryAccountRecordStore()\` defaults** in \`AuthEnvironment\` and
   \`MenuBarEnvironment\`. They are the bug wearing the costume of a convenience — they make an
   unwired app compile, run and look fine. Keep the type itself; it is the right double for the
   many tests that use it, and dangerous only as a default. Removing them is also what makes the
   reachability test possible, because a graph assembled from defaults has no one place to assert
   about.
2. **The reachability gate must assert over a discovered set**, not a hand-written list, or it
   silently stops covering the next coordinator added. Include the negative control — a
   deliberately unreferenced fixture type — because that is what proves it reads anything at all.
   A grep for \`Type(\` is what found this defect and is defeated by any factory, so build the real
   graph instead.
3. **The purge is asserted by identity over the registered set, never by count.** SCR-0012's report
   is explicit that passing the store alone means R25's purge never reaches the thumbnail cache. A
   count check passes forever at two.
4. **The drain leaves an unknown command name alone** rather than consuming it. Both processes
   share that table, and an older build draining a newer build's row is a row destroyed.
   \`CommandName\` is complete now: SCR-0016, SCR-0017 and SCR-0019 have all merged their cases.
5. **\`init(domain:)\` must not throw or block.** The system calls it. The existing no-record path is
   the fallback — keep it as the failure mode rather than inventing a new one, and keep its
   behaviour byte for byte so today's \`notAuthenticated\` arm does not regress.

**Your migration's number is the next free one AT LANDING TIME.** Head is **8** as of SCR-0016's merge, and you are the only item left, so v9 should still be free when you land.
Four items in this fleet each authored "the next migration" against a number free when they
started, and SCR-0019's merge this morning cost a seven-site renumber. Freeze its column set and any
CHECK vocabulary as **literals**: \`registerV1\` derived its CHECK from \`WorkingSetReason.allCases\`
and its triggers from \`StoreLayout.tombstoneGuardedTables\`, so a v1 database already accepted a
reason v1 never shipped — making the migration that widened it a provable no-op — and v1 tried to
create a trigger on a table four versions away. See \`Migrations.v1WorkingSetReasons\`,
\`v6ConflictCauses\` and \`v7PinMembershipStates\` for the shape.

**\`AppMain\` has no test target** — it is Xcode-only, which is exactly why nothing in it was ever
gated. Adding an SPM target for it is part of this item, as SCR-0002 did for \`AppUI\`. Without it
AC1 cannot run in the lane that matters.

One fixture trap that has now bitten three times: **do not insert a current model struct into an
old-version fixture database.** \`MigrationTests.seedV1\` builds its \`transfers\`, \`conflicts\` and
\`pin_membership\` rows as raw SQL naming only v1's columns.

AC7 and AC8 are device-gated and cannot run here. Report \`partial\` for them honestly and skip them
with their reasons named, as the rest of this fleet does.`,
  },
]

const requested = (typeof args !== 'undefined' && Array.isArray(args) && args.length > 0)
  ? args.map(String)
  : ['SCR-0020']
const ITEMS = requested.map(id => {
  const found = ALL.find(i => i.id === id)
  if (!found) throw new Error(`no brief for ${id} in wave8.workflow.js — add one rather than dispatching without it`)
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
