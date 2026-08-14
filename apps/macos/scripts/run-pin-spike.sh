#!/usr/bin/env bash
# SCR-0015 — the recursive-offline measurement run.
#
# Drives one run of one arm end to end: reset → skeleton → start-state assertion → arm → optional
# SIGKILL → collect. Mirrors `run-wal-spike.sh`, including its posture about what it can settle.
#
# WHAT THIS SCRIPT CAN AND CANNOT SETTLE
#
#   Every measurement this spike exists for is device work. It needs, all at once:
#
#     - a signed build with a real Developer Team ID (never committed — see project.yml),
#     - the `com.apple.developer.fileprovider.testing-mode` entitlement, which is fixed at add()
#       time, so the harness registers and removes its OWN domain rather than reusing a user's,
#     - a registered File Provider domain the system will actually mount,
#     - a dedicated throwaway Google account holding the corpus,
#     - and roughly three hours of wall clock for six runs, with a ~6.2-minute quota floor per run
#       before transfer time.
#
#   None of that exists in a checkout. Run without them, this script refuses rather than emitting a
#   record that looks like a measurement. A JSON file under docs/deep-research/measurements/ is
#   read later as evidence; one produced by a harness that measured nothing is worse than no file.
#
#   `swift test` covers the verdict function, the witness, the queues, the durability of the
#   transfer log and the memory bound. It cannot cover extension RSS, SIGKILL-and-relaunch,
#   evictItem, or system-driven materialization. See docs/TESTING.md.
#
# Usage:
#   scripts/run-pin-spike.sh --arm A|B --run N --manifest <path> [--kill] [--out <dir>]
#   scripts/run-pin-spike.sh --preflight --manifest <path>
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
package_dir="$(cd "$script_dir/.." && pwd)"
repo_root="$(cd "$package_dir/../.." && pwd)"

arm=""
run_index=""
manifest=""
kill_run=0
preflight=0
out_dir="$repo_root/docs/deep-research/measurements/SCR-0015"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arm) arm="$2"; shift 2 ;;
    --run) run_index="$2"; shift 2 ;;
    --manifest) manifest="$2"; shift 2 ;;
    --kill) kill_run=1; shift ;;
    --preflight) preflight=1; shift ;;
    --out) out_dir="$2"; shift 2 ;;
    -h|--help) sed -n '2,32p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ -z "$manifest" ]]; then
  echo "error: --manifest is required. It is the ONLY source of B (R3/AC6)." >&2
  exit 2
fi

# ---------------------------------------------------------------------------
# Preflight — the parts that CAN run in a checkout, and do run before any spend.
# ---------------------------------------------------------------------------

echo "== preflight =="

if [[ ! -f "$manifest" ]]; then
  echo "FAIL: no manifest at $manifest" >&2
  echo "      Generate the corpus ONCE with ScrimPinCorpus and commit its manifest. Building it" >&2
  echo "      immediately before a run pollutes that run's 403/429 count (spec Risks)." >&2
  exit 1
fi

# AC1's floors, from the committed file and from nothing a run computed.
if [[ ! -x "$package_dir/.build/debug/ScrimPinCorpus" ]]; then
  echo "building ScrimPinCorpus..."
  (cd "$package_dir" && swift build --product ScrimPinCorpus >/dev/null)
fi
"$package_dir/.build/debug/ScrimPinCorpus" verify --manifest "$manifest"

manifest_digest="$(shasum -a 256 "$manifest" | awk '{print $1}')"
echo "manifest digest: $manifest_digest"

# The measurement lane depends on assertions `swift test` owns; a broken verdict function makes
# every number downstream meaningless, so it runs before anything is spent.
echo "== verdict-function gate =="
(cd "$package_dir" && swift test --filter PinSpikeTests 2>&1 | tail -3)

if [[ $preflight -eq 1 ]]; then
  echo
  echo "preflight only — nothing measured, nothing written."
  exit 0
fi

# ---------------------------------------------------------------------------
# The measurement lane. Refused unless every precondition is genuinely present.
# ---------------------------------------------------------------------------

if [[ -z "$arm" || -z "$run_index" ]]; then
  echo "error: --arm and --run are required for a measurement run" >&2
  exit 2
fi

missing=()
[[ -n "${DEVELOPMENT_TEAM:-}" ]] || missing+=("DEVELOPMENT_TEAM (a signed build needs a real team prefix)")
[[ -n "${SCRIM_DRIVE_ACCESS_TOKEN:-}" ]] || missing+=("SCRIM_DRIVE_ACCESS_TOKEN (the throwaway corpus account)")
[[ -n "${SCRIM_SPIKE_DOMAIN_ID:-}" ]] || missing+=("SCRIM_SPIKE_DOMAIN_ID (the harness's own registered domain)")

if [[ ${#missing[@]} -gt 0 ]]; then
  cat >&2 <<MSG

Measurement refused.

This run would produce a record under $out_dir, and that file is read later as
evidence. Emitting one from a harness that could not register a domain, could not reach the
corpus, or could not sign the extension would satisfy the criterion while proving nothing — which
the spec names as its own most likely failure.

Missing:
MSG
  for item in "${missing[@]}"; do echo "  - $item" >&2; done
  cat >&2 <<'MSG'

What a real run needs, in order:

  1. A signed Debug build of Scrim.app with the testing-mode entitlement
     (Signing/Extension-Debug.entitlements), installed so the system can find the extension.
  2. The harness's OWN domain added and removed around the run — testing mode is fixed at add()
     and changing it requires removing the domain (R2).
  3. The corpus in place from a PREVIOUS session (R3).
  4. Host awake, on AC power, and the Finder window for the pinned root closed (A3). Opening
     Finder is user access and cannot be told apart from policy (Q6).
  5. No other Scrim domain registered (R4).

Then: reset (clear contentPolicy → evictItem on the root → requestDownloadForItem per folder),
assert the start state (materialized folders == manifest folder count, materialized blobs == 0,
evict returned no error), start the clock, run the arm.

Nothing is written until a run completes or is recorded incomplete. A reset that reports a
non-zero materialized blob count, a short folder count, or an evictItem failure of any kind aborts
the run rather than starting it (R5).
MSG
  exit 1
fi

echo "== run: arm $arm, index $run_index, kill=$kill_run =="
echo "This lane is not implemented in the checkout: it requires the signed, entitled, domain-"
echo "registered build described above. See docs/decisions/recursive-offline.md for what has and"
echo "has not been measured."
exit 1
