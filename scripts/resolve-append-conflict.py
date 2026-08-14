#!/usr/bin/env python3
"""Resolve an append-only conflict in a document by keeping BOTH sides, in order.

Why this exists: five wave-4 items each append a section to `docs/TESTING.md`, and they merge
serially, so every rebase after the first conflicts there. Resolving by hand five times is how a
section gets dropped by accident at 5am.

**It is deliberately narrow.** It refuses unless the conflict is genuinely additive — both sides
non-empty and sharing no line — because "keep both" is the wrong answer to a real disagreement, and
a resolver that silently concatenates two competing definitions is worse than the conflict. Anything
it refuses goes back to being resolved by hand, which is the correct outcome, not a failure.

    scripts/resolve-append-conflict.py docs/TESTING.md
"""
import pathlib
import sys

START, MID, END = "<<<<<<<", "=======", ">>>>>>>"


def resolve(path: pathlib.Path) -> int:
    lines = path.read_text().split("\n")
    out, i, resolved = [], 0, 0

    while i < len(lines):
        if not lines[i].startswith(START):
            out.append(lines[i])
            i += 1
            continue

        # Collect the two sides.
        i += 1
        ours = []
        while i < len(lines) and not lines[i].startswith(MID):
            ours.append(lines[i])
            i += 1
        if i >= len(lines):
            print("unterminated conflict — resolve by hand", file=sys.stderr)
            return 2
        i += 1
        theirs = []
        while i < len(lines) and not lines[i].startswith(END):
            theirs.append(lines[i])
            i += 1
        i += 1  # skip the >>>>>>> line

        a = [l for l in ours if l.strip()]
        b = [l for l in theirs if l.strip()]
        if not a or not b:
            print("one side is empty — that is a deletion, not an append. Resolve by hand.",
                  file=sys.stderr)
            return 2
        shared = set(a) & set(b)
        if shared:
            example = sorted(shared)[0][:70]
            print(f"the two sides share {len(shared)} line(s), e.g. {example!r} — this is not a "
                  "pure append. Resolve by hand.", file=sys.stderr)
            return 2

        # A table row is not an append even when the two sides share no whole line. Two
        # versions of `| SCR-0009 | ... | Running |` and `| SCR-0009 | ... | In review |`
        # differ in every character of the status cell, so the whole-line check above passes
        # them — and concatenating produces two rows for one item, which the ledger gate then
        # reads as a duplicate. This happened on SCR-0009's merge and is why the check exists:
        # `LEDGER.md` and `ORCHESTRATOR.md` are never append-only, and pointing this script at
        # them is a mistake it should catch rather than a usage note nobody reads.
        def first_cell(line):
            if not line.lstrip().startswith("|"):
                return None
            parts = line.split("|")
            return parts[1].strip() if len(parts) > 2 else None

        keys_a = {k for k in (first_cell(l) for l in a) if k}
        keys_b = {k for k in (first_cell(l) for l in b) if k}
        clash = keys_a & keys_b
        if clash:
            print(f"both sides carry a table row keyed {sorted(clash)[0]!r} — that is two versions "
                  "of one row, not an append. Resolve by hand.", file=sys.stderr)
            return 2

        out.extend(ours)
        out.extend(theirs)
        resolved += 1

    path.write_text("\n".join(out))
    print(f"{path}: {resolved} append-only conflict(s) resolved by keeping both sides")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    sys.exit(resolve(pathlib.Path(sys.argv[1])))
