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
#
# Three classes were added after a wave-4 run flagged 14 names of which 0 were real:
#   - SDK capability and error constants (`AllowsWriting`, `NSUserCancelledError`) — two plans
#     naming the same framework constant is agreement, not a clash.
#   - Info.plist keys (`UT*TypeDeclarations`, `NSExtension*`) — plans coordinate through plists
#     routinely, and two plans writing *different* plists both mention the key.
#   - FPUI/framework class names (`FPUI*`, `NSFileProvider*`).
# What remains flagged is a name two plans could both *declare*, which is the only case that
# breaks the union build.
DENY='^(URLSession|URL|Data|Date|Progress|NSProgress|NSError|NSData|NSFileProvider[A-Za-z]*|NSExtension[A-Za-z]*|NSWorkspace|NSSavePanel|NSPasteboard|NSPredicate|NSXPCConnection[A-Za-z]*|NS[A-Za-z]*ErrorDomain|NS[A-Za-z]*ErrorKey|NSUserCancelledError|NSFileWrite[A-Za-z]*|FPUI[A-Za-z]*|UT[A-Za-z]*TypeDeclarations|UTType[A-Za-z]*|Allows[A-Za-z]+|SwiftUI|Foundation|XCTest|GRDB|Combine|CryptoKit|AppCore|AppUI|SyncStore|AppMain|FileProviderExtension|ScrimFileProvider|ScrimLockProbe|Package\.swift|CLAUDE\.md|DESIGN\.md)$'

# Names already owned by a merged or in-flight plan. A wave plan that mentions one of these is
# consuming it — which is what it was told to do — so flagging it is noise. Regenerate with:
#   grep -oh '`[A-Z][A-Za-z0-9]*\(\.swift\)\?`' docs/plans/plan-SCR-<merged ids>.md \
#     | tr -d '`' | sort -u > /tmp/declared-seams.txt
OWNED="${OWNED_SEAMS:-/tmp/declared-seams.txt}"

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

# Drop names an earlier plan already owns. Two wave plans both naming SCR-0005's `DriveClient`
# is both of them consuming it, which is correct; only a name nobody owns yet can be declared
# twice. When the owned-seams file is absent the filter is a no-op and everything is reported,
# which is the safe direction.
if [ -f "$OWNED" ]; then
  # A plan's Files table names `DriveClient.swift`; another plan refers to the type as
  # `DriveClient`. Both are the same owned thing, so the owned set carries each entry with and
  # without its `.swift` suffix — otherwise the bare type reads as unowned and is reported.
  OWNED_EXPANDED="$(mktemp)"
  sed 's/\.swift$//' "$OWNED" | cat - "$OWNED" | sort -u > "$OWNED_EXPANDED"
  DUPES="$(printf '%s\n' "$DUPES" | grep -vxF -f "$OWNED_EXPANDED" || true)"
  rm -f "$OWNED_EXPANDED"
fi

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
