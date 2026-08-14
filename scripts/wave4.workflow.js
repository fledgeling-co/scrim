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

// Wave 4 is five items, not seven. SCR-0011 and SCR-0012 are held back deliberately:
// both consume `ContentFetcher`, `StagingLocation` and `WorkspaceContentProviding`,
// which SCR-0006 declares — and a consumer cannot consume what has not merged, so
// putting them in the same wave forces one of them to declare a second copy. That is
// exactly the union-build failure SCR-0004 and SCR-0008 shipped. See ORCHESTRATOR.md's
// seam ownership table.
const ITEMS = (typeof args !== 'undefined' && Array.isArray(args) && args.length > 0)
  ? args
  : [
      {
        id: 'SCR-0006',
        what: 'fetchContents — the download path that makes a dataless file real',
        extra: `\`fetchContents\` returns a **non-nullable** \`NSProgress\`; returning nil is not
available to you, and a caller that idles at 0 is a progress nobody advanced rather than a progress
nobody returned.

You declare three seams two later items consume, so name them exactly as your plan does:
\`ContentFetcher\`, \`StagingLocation\`, \`WorkspaceContentProviding\`. SCR-0011 clause 9 is the real
implementation of the last one — you reserve the protocol, it does not.

Ship the interactive-fetch count even though its only consumer (SCR-0012) is not merged: a count
that does not exist is a thumbnail scheduler that never yields.`,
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
      {
        id: 'SCR-0009',
        what: 'the states macOS does not draw — Finder decorations',
        extra: `Two header facts your plan carries that the spec did not:

- **The decoration key is \`Label\`, not \`LocalizedTitle\`, for the VoiceOver string — on every
  category.** The corpus's "four keys verbatim" is wrong on one of four. Ship both keys on all three
  entries; that satisfies AC5 and closes an accessibility hole AC5 would not have caught.
- **A \`Sharing\` decoration is a string taken from \`Label\`, not an image.** Apple's published web
  page calls it a badge image and contradicts its own shipping header; the header wins.

The design tension your plan found is the one to respect: every input to the resolver is local and
the only channel out is not. Per-container signalling is discarded on a replicated extension, so a
decoration change reaches Finder **only** through working-set membership — and an item with
\`ENOSPC\`/quota that is neither pinned, uploading nor conflicted has no membership reason at all,
so a correct resolver would produce a badge nobody ever sees. Add the \`attention\` reason as an
additive extension of SCR-0005's vocabulary, which was designed to be extended.

The UTIs go in \`Signing/Info-Extension.plist\`, never the app plist.`,
      },
      {
        id: 'SCR-0010',
        what: 'the right-click menu — custom actions, predicates and the pre-flight gate',
        extra: `**The predicate is \`app.scrim.isPinned != YES\`, not \`== NO\`.** An absent
\`userInfo\` key is nil and \`nil == NO\` is false, so the \`== NO\` form hides Keep Offline on every
item whose key has not been written — which is every item until the pin engine ships. Correct
predicate, correct action, empty menu, and nothing to see.

Three more that landed on 2026-08-15:

- **\`NSExtensionFileProviderAllowsContextualMenuDownloadEntry\` is 0.** Left at its default the
  system draws its own "Download Now" beside Keep Offline, and the two mean different things.
- **There is no host round-trip.** The pasteboard is written from \`performAction\` directly;
  \`openURL\` goes through \`NSExtensionContext\` from FileProviderUI. Do not build an extension→host
  channel, and do not write a "host unreachable" test — it would pass while both real arms were
  broken.
- **\`performAction\` returns \`NSProgress\`**, and a cancelled progress obliges completion with
  \`NSUserCancelledError\`. AC5 has a fifth case for it.

There is no selection-count cap on custom actions, and no plist pre-flight alert exists for a custom
action — the alert's \`action\` values are a closed set that contains no custom entry.`,
      },
      {
        id: 'SCR-0013',
        what: 'finding cloud-only files — the search enumerator',
        extra: `**The Swift name is \`didEnumerate(_:)\`.** The ObjC selector
\`didEnumerateSearchResults:\` reads fine in \`NSFileProviderSearch.h\` and is
\`@available(swift, obsoleted: 3, renamed: "didEnumerate(_:)")\` in the framework's apinotes, so it
will not compile. Typecheck a probe rather than reading the header — that is how this was settled.

**Exceeding \`maximumNumberOfResultsPerPage\` crashes the extension process.** It is the one loud
failure in this feature; every other way it can be wrong is silent — an unset domain flag, \`and\`
for \`or\`, the default Drive corpus, a long page token, an empty budget, a rate-limited page — and
all of those are indistinguishable from "Drive had no matches".

**Send SCR-0005's shared field mask, not a narrower one.** This clause writes \`items\` rows, and a
mask correct for *resolving* an item is short for *persisting* one: without \`resourceKey\`,
\`shared\`/\`ownedByMe\` and the three thumbnail fields, every search-inserted row reads as "no
thumbnail" to SCR-0012 and "not shared" to SCR-0009, with every criterion in all three specs green.
Add \`nextPageToken\` and \`incompleteSearch\` to that mask rather than replacing it.

\`desiredNumberOfResults\` of zero or less means *no hint* and is dropped from the \`min\`, never
floored to 1 — flooring walks every search one row at a time.`,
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
