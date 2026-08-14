#!/usr/bin/env python3
"""Fail when a mock reference and the mock set disagree — in either direction.

Two invariants, same family:

1. Every backticked `*.html` in code or docs resolves to a real mock.
2. `INDEX.md`'s inventory table and the files on disk are a bijection.

The Swift cites mocks by path on purpose — `ExportFormatCatalog` names
`finder-workspace-doc.html`, `EnumerationModels` names `settings-sync.html` — and those
citations are load-bearing: they are how a reader checks that a shipped enum still matches
the surface it was drawn from. A citation pointing at a renamed or never-existent file
looks exactly like a good one, and rots silently.

Found one real break on 2026-08-15: `plan-SCR-0014.md` cited `settings-diagnostics.html`,
which has never existed; the diagnostics surface is `menubar-diagnostics.html`.

    scripts/mock-citation-check.py
    scripts/mock-citation-check.py --self-test
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).parent.parent
MOCKS = ROOT / "design/mocks/html"
# Not mocks: generated pages, the icon sheet, and the orchestrator's own tree view.
EXEMPT = {"audit.html", "index.html", "orchestrator-hierarchy.html"}
CITE = re.compile(r"`([A-Za-z0-9_-]+\.html)`")
SEARCH = ["apps/macos/Sources", "apps/macos/Tests", "docs", "apps/web"]
SUFFIXES = {".swift", ".md", ".ts", ".tsx"}


def scan():
    names = {p.name for p in MOCKS.glob("*.html")}
    broken, resolved = [], 0
    for rel in SEARCH:
        root = ROOT / rel
        if not root.exists():
            continue
        for f in root.rglob("*"):
            if not f.is_file() or f.suffix not in SUFFIXES:
                continue
            if "/node_modules/" in str(f) or "/.build/" in str(f):
                continue
            try:
                text = f.read_text()
            except (UnicodeDecodeError, OSError):
                continue
            for name in sorted(set(CITE.findall(text))):
                if name in EXEMPT:
                    continue
                if name in names:
                    resolved += 1
                else:
                    broken.append((f.relative_to(ROOT), name))
    return resolved, broken


if __name__ == "__main__":
    if "--self-test" in sys.argv:
        # Backticks are what make this precise: an unbacktick'd `Foo.htmlBytes` or a URL like
        # `sqlite.org/wal.html` is prose, not a citation, and matching those produced three
        # false positives before the pattern was tightened.
        cases = [("`settings-diagnostics.html`", 1), ("ThumbnailFixtures.htmlBytes", 0),
                 ("https://www.sqlite.org/wal.html", 0)]
        ok = all(len(CITE.findall(t)) == n for t, n in cases)
        print(f"self-test: backtick-only citation matching -> {'PASS' if ok else 'FAIL'}")
        sys.exit(0 if ok else 2)

    resolved, broken = scan()
    print(f"mock citations: {resolved} resolved, {len(broken)} broken")
    for f, name in broken:
        print(f"  BROKEN CITATION  {f} -> {name}")

    # The inventory is a deliverable (goal G-005), so a mock added without an INDEX row is a
    # gap in it. Checked as a bijection because both directions rot: a new mock nobody indexed,
    # and a row left behind by a rename.
    files = {p.name for p in MOCKS.glob("*.html")}
    rows = set(re.findall(r"\|\s*`([A-Za-z0-9_-]+\.html)`\s*\|", (MOCKS / "INDEX.md").read_text()))
    unindexed, orphaned = sorted(files - rows), sorted(rows - files)
    print(f"mock inventory: {len(files)} on disk, {len(rows)} in INDEX.md")
    for n in unindexed:
        print(f"  NOT IN THE INVENTORY  {n}")
    for n in orphaned:
        print(f"  INVENTORY ROW WITH NO FILE  {n}")

    sys.exit(1 if (broken or unindexed or orphaned) else 0)
