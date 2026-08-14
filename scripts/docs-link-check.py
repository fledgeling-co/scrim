#!/usr/bin/env python3
"""Fail when a relative Markdown link in the docs points at a file that is not there.

Found 18 broken links on its first run: every entry in
`docs/features-to-triage/README.md`'s index still pointed at a brief in that directory
after all nineteen had been moved to `consumed/`. Each one looked fine in the source and
resolved to nothing, which is the same silent rot as a code comment citing a renamed mock
— and the index is the pipeline's own front door.

Relative links only. External URLs are `research_verify_citations`' job, not this one, and
a checker that tries to dereference the web is one nobody runs.

    scripts/docs-link-check.py
    scripts/docs-link-check.py --self-test
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).parent.parent
ROOTS = ["docs", "design", "."]
LINK = re.compile(r"\]\(\s*([^)\s#]+?)(?:\s+\"[^\"]*\")?\s*\)")
SKIP = re.compile(r"^(https?:|mailto:|#|<)")


def scan():
    broken, checked, files, linked = [], 0, 0, 0
    seen = set()
    for rel in ROOTS:
        base = ROOT / rel
        if not base.exists():
            continue
        for f in base.rglob("*.md"):
            if any(part in {"node_modules", ".build", ".git"} for part in f.parts):
                continue
            if f in seen:
                continue
            seen.add(f)
            files += 1
            before = checked
            for target in LINK.findall(f.read_text()):
                if SKIP.match(target):
                    continue
                checked += 1
                if not (f.parent / target).exists():
                    broken.append((f.relative_to(ROOT), target))
            if checked > before:
                linked += 1
    return checked, broken, files, linked


if __name__ == "__main__":
    if "--self-test" in sys.argv:
        cases = [("[a](consumed/x.md)", "consumed/x.md"), ("[b](https://e.com/x.md)", None),
                 ("[c](#anchor)", None), ("[d](x.md \"title\")", "x.md")]
        ok = True
        for text, want in cases:
            got = [t for t in LINK.findall(text) if not SKIP.match(t)]
            ok &= (got == ([want] if want else []))
        print(f"self-test: relative-link extraction -> {'PASS' if ok else 'FAIL'}")
        sys.exit(0 if ok else 2)

    checked, broken, files, linked = scan()
    # The denominator matters more here than usual: this repo cites paths in backticks
    # almost everywhere, so only a couple of files carry real Markdown links. "19 checked"
    # without "across 2 of 116 files" reads like coverage it does not have.
    print(f"docs links: {checked} relative links across {linked} of {files} markdown files, "
          f"{len(broken)} broken")
    for f, t in broken:
        print(f"  BROKEN LINK  {f} -> {t}")
    sys.exit(1 if broken else 0)
