#!/usr/bin/env bash
# merge-item.sh <ITEM-ID> <BRANCH> — land one fleet item, serially and safely.
#
# ship-fleet's rule: runners stop before merge and the orchestrator finalizes ONE
# branch at a time. Two merges into one integration branch is how a fleet corrupts
# a repo. This script exists so that step is a command with an exit code rather
# than something improvised per item.
#
# It refuses rather than proceeding on: a dirty main, a branch with no commits, a
# failing gate after rebase, or a rebase conflict. A parked item with a reason is
# worth more than a merge nobody checked.
set -uo pipefail

ID="${1:-}"; BRANCH="${2:-}"
[ -n "$ID" ] && [ -n "$BRANCH" ] || { echo "usage: merge-item.sh <ITEM-ID> <BRANCH>" >&2; exit 2; }
cd "$(dirname "$0")/.." || exit 2
ROOT="$PWD"

die() { echo "REFUSED ($ID): $*" >&2; exit 1; }

# 1. main must be clean — a merge on top of uncommitted work is unreviewable.
#    Only TRACKED changes block. Untracked files are reported but allowed: background
#    review jobs drop new files into docs/reviews/ at unpredictable times, and letting
#    an unrelated new file block an unrelated merge is a stall with no safety value.
#    A genuine collision still fails at merge time, which is where it should.
git diff --quiet && git diff --cached --quiet \
  || die "main has uncommitted changes to tracked files; commit or stash first"
UNTRACKED="$(git ls-files --others --exclude-standard)"
[ -z "$UNTRACKED" ] || echo "── note: untracked files present (not blocking): $(echo "$UNTRACKED" | tr '\n' ' ')"
git rev-parse --verify "$BRANCH" >/dev/null 2>&1 || die "no such branch: $BRANCH"

# 2. the branch must actually contain work (workflow-resume §6: reconcile against git,
#    never trust a cached 'merged' claim)
BASE="$(git merge-base main "$BRANCH")"
AHEAD="$(git rev-list --count "$BASE".."$BRANCH")"
if [ "$AHEAD" -eq 0 ]; then
  # "No commits" has two very different causes and the message used to assert the wrong one.
  # A worktree with uncommitted changes is an agent still working; an empty one is an agent that
  # died. Reporting "the agent died" over a live build invites killing work in progress, so the
  # working tree is inspected rather than guessed at.
  WT_CHECK="$(git worktree list --porcelain | awk -v b="$BRANCH" '/^worktree /{w=$2} /^branch /{if ($2=="refs/heads/"b) print w}')"
  DIRTY=0
  [ -n "$WT_CHECK" ] && [ -d "$WT_CHECK" ] && DIRTY="$(git -C "$WT_CHECK" status --porcelain | wc -l | tr -d ' ')"
  if [ "$DIRTY" -gt 0 ]; then
    die "branch has no commits yet, but its worktree has $DIRTY changed file(s) — a build in progress. Wait for it; do not merge and do not clean the worktree."
  fi
  die "branch is at the merge-base and its worktree is clean — nothing was ever written. Re-dispatch the item rather than merging."
fi
echo "── $ID: $AHEAD commit(s) on $BRANCH"

# 3. rebase onto current main. Specs moved twice under these branches, so a branch
#    built against an older spec must be brought forward before it is judged.
WT="$(git worktree list --porcelain | awk -v b="$BRANCH" '/^worktree /{w=$2} /^branch /{if ($2=="refs/heads/"b) print w}')"
if [ -n "$WT" ] && [ -d "$WT" ]; then
  echo "── rebasing in its worktree: $WT"
  git -C "$WT" rebase main || { git -C "$WT" rebase --abort 2>/dev/null; die "rebase conflict — resolve by hand, do not force"; }
else
  die "no worktree found for $BRANCH; rebase it manually before merging"
fi

# 4. the gate must pass AFTER the rebase, in the worktree, on the merged content
#
# A fresh worktree has no node_modules, so `pnpm typecheck` dies with
# "turbo: command not found" — which is not the item failing, it is the gate being
# unable to run. Install first and fail loudly if that install fails, rather than
# skipping the web gate when it is inconvenient: a gate that silently does not run
# is indistinguishable from one that passed.
echo "── gate (post-rebase, in worktree)"
if [ ! -d "$WT/node_modules" ]; then
  echo "   installing workspace deps (worktree has none)"
  ( cd "$WT" && pnpm install --frozen-lockfile >/tmp/mi-inst.log 2>&1 ) \
    || { tail -20 /tmp/mi-inst.log; die "pnpm install failed — the web gate cannot run, so nothing is proven"; }
fi
( cd "$WT" && pnpm typecheck >/tmp/mi-tc.log 2>&1 ) || { tail -20 /tmp/mi-tc.log; die "typecheck failed after rebase"; }
( cd "$WT" && pnpm build     >/tmp/mi-b.log  2>&1 ) || { tail -20 /tmp/mi-b.log;  die "build failed after rebase"; }
if [ -f "$WT/apps/macos/Package.swift" ]; then
  ( cd "$WT/apps/macos" && swift build >/tmp/mi-sw.log 2>&1 ) || { tail -20 /tmp/mi-sw.log; die "swift build failed after rebase"; }
  ( cd "$WT/apps/macos" && swift test  >/tmp/mi-st.log 2>&1 ) || { tail -30 /tmp/mi-st.log; die "swift test failed after rebase"; }
fi
echo "   gate green"

# 5. merge — no fast-forward, so the item is one identifiable landing
git merge --no-ff "$BRANCH" -m "Merge $ID

$(git log --format='  %s' "$BASE".."$BRANCH")

Gate verified post-rebase in the item's own worktree: typecheck, build, and
swift build+test where a Swift package is present.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>" \
  || die "merge failed — main is unchanged"

# 6. clean up only after the merge is proven
git worktree remove --force "$WT" 2>/dev/null
git branch -d "$BRANCH" 2>/dev/null || git branch -D "$BRANCH"
python3 scripts/ledger.py "$ID=Merged" || die "MERGED but the ledger write failed — fix the ledger before the next item"

# 7. verify MAIN after the merge, not just the worktree before it.
#    The pre-merge gate runs inside the worktree's own node_modules, so it cannot see a
#    stale install on main. That is not hypothetical: SCR-0003 added @scrim/design-tokens
#    as a web dependency, its worktree gate passed, and main's build then failed on a
#    missing workspace link because main's node_modules predated the dependency.
echo "── post-merge verification on main"
pnpm install --frozen-lockfile >/tmp/mi-main-inst.log 2>&1 \
  || { tail -20 /tmp/mi-main-inst.log; echo "WARNING ($ID): merged, but pnpm install on main failed — main may not build" >&2; }
if ! pnpm build >/tmp/mi-main-build.log 2>&1; then
  tail -25 /tmp/mi-main-build.log
  echo "WARNING ($ID): merged, but main does not build. Fix main before the next merge." >&2
else
  echo "   main builds"
fi

# 8. commit the ledger write immediately. Leaving it uncommitted blocks the NEXT
#    merge on this script's own step-1 clean check, and an uncommitted ledger is
#    the state a `git reset --hard` has already silently discarded once.
git add docs/features-to-triage/LEDGER.md ORCHESTRATOR.md 2>/dev/null
git commit -q -m "Mark $ID merged in the ledger" 2>/dev/null || true

echo "── $ID merged and ledger updated. main is now $(git rev-parse --short HEAD)"
