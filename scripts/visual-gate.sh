#!/usr/bin/env bash
# visual-gate.sh — deterministic Tier-1 sweep over every mock, in both themes.
#
# What it can and cannot see, established by poisoning the page and watching the
# detectors fire (see `design/mocks/probe.js`):
#
#   CAN   contrast, over the composited background, in both themes.
#   CAN   a nowrap label far wider than its box (the `.btn` clipping class).
#   CAN   an element whose child content overflows it (`scrollWidth`).
#   CANNOT anything depending on CSS animation, transition, web fonts, or
#          `Emulation.setEmulatedMedia` — none of which this engine runs. The theme
#          is therefore forced by attribute, not by emulating the media query.
#
# Exit 1 if any mock reports a finding, so this is usable as a gate rather than a
# report nobody reads. Run the server first:
#     (cd design/mocks/html && python3 -m http.server 8901 &)
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

HTML_DIR="design/mocks/html"
PROBE="design/mocks/probe.js"
PORT="${MOCK_PORT:-8901}"
OUT="${1:-/tmp/scrim-visual-gate.jsonl}"
: > "$OUT"

command -v obscura >/dev/null || { echo "obscura not on PATH" >&2; exit 2; }
curl -s -o /dev/null "http://127.0.0.1:$PORT/" || { echo "no server on $PORT — start one in $HTML_DIR" >&2; exit 2; }

total=0
for f in "$HTML_DIR"/*.html; do
  name="$(basename "$f")"
  for theme in light dark; do
    sed -e "s/__THEME__/$theme/" -e "s/__SELFTEST__/false/" "$PROBE" > /tmp/scrim-probe-run.js
    # `--allow-private-network` is mandatory for localhost; without it this fails
    # as an SSRF block rather than as a page error.
    res="$(obscura --allow-private-network fetch "http://127.0.0.1:$PORT/$name" \
             --eval "$(cat /tmp/scrim-probe-run.js)" 2>/dev/null | tail -1)"
    case "$res" in
      \{*) printf '{"mock":"%s",%s\n' "$name" "${res#\{}" >> "$OUT" ;;
      *)   printf '{"mock":"%s","theme":"%s","error":"probe returned no JSON"}\n' "$name" "$theme" >> "$OUT" ;;
    esac
    total=$((total + 1))
  done
done

python3 - "$OUT" "$total" <<'PY'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
runs = int(sys.argv[2])
errs = [r for r in rows if 'error' in r]
examined = sum(r.get('examined', 0) for r in rows)
bad = [r for r in rows if r.get('contrastCount') or r.get('overflowCount') or r.get('escapeCount')]
# Reported separately from `bad`, and it does NOT fail the gate: a collapsed box means the
# renderer did not lay the surface out, so every other number for that run is untrustworthy
# rather than clean. Failing on it would make an engine gap look like a design defect; hiding
# it would let "0 findings" stand over a page that never rendered.
unrendered = [r for r in rows if r.get('collapsedCount')]

# The denominator is the point: "0 failures" over 0 examined nodes is a gate that
# never ran, and reads identically to a clean sweep.
print(f"runs {len(rows)}/{runs}  text nodes examined {examined}  probe errors {len(errs)}")
if unrendered:
    print(f"  NOT MEASURABLE on this engine: {len(unrendered)} run(s) contain a text-bearing block "
          f"with a zero-width box — obscura failed to lay them out, so their other numbers below "
          f"prove nothing. Verify these surfaces in a real browser.")
    for r in unrendered:
        first = r['collapsed'][0]
        print(f"    {r['mock']} [{r['theme']}]  {r['collapsedCount']} collapsed, e.g. "
              f"{first['tag']} {first['w']}x{first['h']} {first['text']!r}")
for e in errs:
    print(f"  PROBE ERROR  {e['mock']} [{e.get('theme','?')}]")
if not bad:
    print("no contrast, overflow or clipped-label findings across the mock set")
for r in bad:
    print(f"\n{r['mock']} [{r['theme']}]")
    for c in r.get('contrast', []):
        print(f"  contrast {c['ratio']}:1 (needs {c['need']}) {c['el']} {c['color']} on {c['bg']} — {c['text']!r}")
    for o in r.get('overflow', []):
        print(f"  overflow {o['el']} scroll {o['scrollW']} > client {o['clientW']}")
    for s in r.get('escape', []):
        print(f"  label escapes box by {s['overhang']}px {s['el']} — {s['text']!r} ({s['naturalW']} in {s['innerW']})")

sys.exit(1 if (bad or errs) else 0)
PY

# The tone rule, checked over every mock rather than the ones anybody happened to open.
# Separate from the probe run above because it is static: it reads the markup, needs no
# browser, and is therefore unaffected by the surfaces obscura cannot lay out.
python3 "$(dirname "$0")/mock-tone-check.py" "$(dirname "$0")/../design/mocks/html" || exit 1
