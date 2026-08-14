#!/usr/bin/env python3
r"""Set an item's Status in ORCHESTRATOR.md and LEDGER.md — by COLUMN, not by regex.

Why this exists: a naive `re.sub(r"\| SCR-0002 \|.*Ready for work", ...)` also matches
the *Depends on* cell of any row that depends on SCR-0002, so setting one item's status
silently rewrote another item's row. Two rows drifted that way before it was caught.
Statuses are parsed and rewritten positionally, and the caller asserts the resulting
counts.
"""
import sys, pathlib, datetime

ORCH = pathlib.Path(__file__).parent.parent / "ORCHESTRATOR.md"
LED = pathlib.Path(__file__).parent.parent / "docs/features-to-triage/LEDGER.md"
TERMINAL = {"Merged", "Done", "Parked", "Dropped"}


def _rewrite(path, idcol, statuscol, updates):
    lines = path.read_text().split("\n")
    hit = 0
    for i, l in enumerate(lines):
        if not l.startswith("|"):
            continue
        cells = l.split("|")
        if len(cells) <= max(idcol, statuscol):
            continue
        rid = cells[idcol].strip()
        if rid in updates:
            cells[statuscol] = f" {updates[rid]} "
            lines[i] = "|".join(cells)
            hit += 1
    path.write_text("\n".join(lines))
    return hit


def status_counts(path=ORCH, idcol=1, statuscol=9):
    out = {}
    for l in path.read_text().split("\n"):
        if l.startswith("| SCR-"):
            c = l.split("|")
            if len(c) > statuscol:
                out[c[idcol].strip()] = c[statuscol].strip()
    return out


if __name__ == "__main__":
    # usage: ledger.py SCR-0001=Running SCR-0002=Merged ...
    upd = dict(a.split("=", 1) for a in sys.argv[1:])
    a = _rewrite(ORCH, 1, 9, upd)
    b = _rewrite(LED, 1, 3, upd)
    print(f"ORCHESTRATOR rows updated: {a}   LEDGER rows updated: {b}")
    if a != len(upd) or b != len(upd):
        print(f"!! expected {len(upd)} each — REFUSING to claim success", file=sys.stderr)
        sys.exit(1)
    cs = status_counts()
    from collections import Counter
    print("  now:", dict(Counter(cs.values())))
