#!/usr/bin/env bash
# plan-collision-check.sh [plan files…] — flag a type or file named by two plans
# going out in the same wave.
#
# Why this exists: SCR-0004 and SCR-0008 were dispatched together and both declared
# `DomainSnapshot` and `DomainManaging` in `AppCore`. Each compiled perfectly in its own
# worktree — the collision existed only in the union, so the first merge was clean and the
# second failed with `'DomainManaging' is ambiguous for type lookup`, after the build work
# was already done. The duplicate was visible in both plans' Files tables before either
# agent started, and nobody diffed them.
#
# Run this before dispatching a wave. It is not a substitute for reading the plans; it
# catches the one thing that is tedious to check by eye and expensive to find late.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

FILES=("$@")
if [ ${#FILES[@]} -eq 0 ]; then
  echo "usage: plan-collision-check.sh docs/plans/plan-SCR-0005.md docs/plans/plan-SCR-0006.md …" >&2
  echo "       (pass the plans for the wave you are about to dispatch)" >&2
  exit 2
fi

# Names that are shared by construction and are never a declaration collision: SDK and
# stdlib types, our own module names, and files every plan touches. Without this the check
# reports `URLSession` and `Package.swift` on every wave, and a check that cries wolf is a
# check nobody reads.
DENY='^(URLSession|URL|Data|Date|Progress|NSProgress|NSError|NSData|NSFileProvider[A-Za-z]*|NSWorkspace|NSSavePanel|NSPredicate|UTType[A-Za-z]*|SwiftUI|Foundation|XCTest|GRDB|Combine|CryptoKit|AppCore|AppUI|SyncStore|AppMain|FileProviderExtension|ScrimLockProbe|Package\.swift|CLAUDE\.md|DESIGN\.md)$'

TMP="$(mktemp)"; trap 'rm -f "$TMP"' EXIT

for f in "${FILES[@]}"; do
  [ -f "$f" ] || { echo "no such plan: $f" >&2; exit 2; }
  id="$(basename "$f" .md | sed 's/^plan-//')"
  # Swift file names and bare type names in backticks. Deliberately loose: a false
  # positive costs one glance, a false negative costs a failed merge.
  grep -o '`[A-Z][A-Za-z0-9]*\(\.swift\)\?`' "$f" \
    | tr -d '`' \
    | grep -Ev "$DENY" \
    | sort -u \
    | sed "s|\$| $id|" >> "$TMP"
done

DUPES="$(awk '{print $1}' "$TMP" | sort | uniq -d)"

if [ -z "$DUPES" ]; then
  echo "no collisions across ${#FILES[@]} plans ($(wc -l < "$TMP" | tr -d ' ') names)"
  exit 0
fi

echo "COLLISIONS — each of these is named by more than one plan in this wave:"
while read -r name; do
  [ -n "$name" ] || continue
  owners="$(grep -E "^${name} " "$TMP" | awk '{print $2}' | tr '\n' ' ')"
  echo "  $name  →  $owners"
done <<< "$DUPES"
echo
echo "Decide an owner for each before dispatching, and say in the other plan that it consumes"
echo "rather than declares it. Two agents declaring one type in one module compiles in both"
echo "worktrees and fails only in the union, which is the most expensive place to find it."
exit 1
