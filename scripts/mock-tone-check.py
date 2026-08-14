#!/usr/bin/env python3
"""Fail when a mock paints a NON-FAULT state in the fault tone.

`DESIGN.md` is explicit that rate limiting, going offline and a paused quota are the
system working as designed, and that presenting one as an error generates support load
for a system that is behaving correctly. `ErrorClass` groups them under "non-faults";
only `driveQuotaExceeded`, a revoked sign-in and a full local disk are real faults.

This exists because `menubar-conflicts.html` announced "both kept" in `pill-bad` — the
fault red — on the one outcome the feature exists to produce, on a card that also said
"Nothing was overwritten". Nothing caught it: the visual gate checks contrast, overflow
and clipped labels, and a fault-red badge passes all three. It was found by looking, and
looking does not scale to 40 surfaces on every change.

    scripts/mock-tone-check.py design/mocks/html
    scripts/mock-tone-check.py design/mocks/html --self-test
"""
import re
import sys
import pathlib

NONFAULT = re.compile(
    r"rate[- ]?limit|limiting|offline|paused|waiting|queued|both kept|complete|"
    r"up to date|synced|normal",
    re.I,
)
CARRIER = re.compile(
    r'class="[^"]*(?:pill-bad|st-error|card-bad|notice-bad|badge-bad)[^"]*"[^>]*>([^<]{1,80})'
)


def scan_text(name, text):
    out = []
    for i, line in enumerate(text.split("\n"), 1):
        for m in CARRIER.finditer(line):
            label = m.group(1).strip()
            if label and NONFAULT.search(label):
                out.append((name, i, label))
    return out


def main(argv):
    if "--self-test" in argv:
        # A checker that cannot fail is not a checker. This is the exact markup that
        # shipped, so the control tracks the real defect rather than a synthetic one.
        bad = scan_text("<self-test>", '<span class="pill pill-bad">both kept</span>')
        good = scan_text("<self-test>", '<span class="pill pill-cool">both kept</span>')
        ok = len(bad) == 1 and len(good) == 0
        print(f"self-test: fault-toned non-fault caught={len(bad)} "
              f"false-positive-on-correct-tone={len(good)} -> {'PASS' if ok else 'FAIL'}")
        return 0 if ok else 2

    root = pathlib.Path(argv[1] if len(argv) > 1 else "design/mocks/html")
    files = sorted(root.glob("*.html"))
    hits = []
    for f in files:
        hits += scan_text(f.name, f.read_text())
    print(f"tone check: {len(files)} mocks scanned")
    for name, line, label in hits:
        print(f"  NON-FAULT PAINTED AS A FAULT  {name}:{line}  {label!r}")
    if not hits:
        print("  no non-fault state is painted in a fault tone")
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
