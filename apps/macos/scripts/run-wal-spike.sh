#!/usr/bin/env bash
# R1 / AC4 — the three-process shared-WAL spike.
#
# Drives one host-role and two extension-role `SyncStoreSpikeHelper` processes against ONE database
# for a fixed duration, then runs `PRAGMA integrity_check`. Three processes, not two: a File Provider
# extension instance is created per domain, so a two-account install is one host plus N extension
# writers (spec Context & evidence).
#
# WHAT THIS SCRIPT CAN AND CANNOT SETTLE
#
#   Run against a plain directory with the SPM-built helper, every process is UNSANDBOXED and
#   carries no `com.apple.security.application-groups`. That measures SQLite WAL across three
#   ordinary OS processes on an ordinary filesystem. It does NOT measure the mechanic the spike
#   exists for: WAL across sandboxed processes needs write access to the *directory*, not just the
#   file, and that is sandbox-mediated (claude-local.md §1.3).
#
#   AC4 and the R1 verdict require the helper to be repackaged as SIGNED, SANDBOXED bundles carrying
#   the App Group entitlement, run against a real App Group container. That needs a Developer Team ID,
#   which this repository never commits. Until those bundles exist, this script's output is evidence,
#   not a verdict — and `--entitled` refuses to pretend otherwise.
#
# Usage:
#   scripts/run-wal-spike.sh [--seconds N] [--tps N] [--dir PATH] [--entitled]
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
package_dir="$(cd "$script_dir/.." && pwd)"

seconds=60
tps=100          # per extension process; two of them plus the host clears AC4's ≥200/sec aggregate
host_tps=50
store_dir=""
entitled=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --seconds) seconds="$2"; shift 2 ;;
    --tps) tps="$2"; shift 2 ;;
    --dir) store_dir="$2"; shift 2 ;;
    --entitled) entitled=1; shift ;;
    -h|--help) sed -n '2,30p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

helper="$package_dir/.build/debug/SyncStoreSpikeHelper"
if [[ ! -x "$helper" ]]; then
  echo "building the spike helper..."
  (cd "$package_dir" && swift build --product SyncStoreSpikeHelper >/dev/null)
fi

if [[ $entitled -eq 1 ]]; then
  cat >&2 <<'MSG'
--entitled refused.

AC4 and the R1 verdict need three SIGNED, SANDBOXED bundles carrying
com.apple.security.application-groups, sharing a real App Group container. Those bundles do not
exist in this repository: building them requires a Developer Team ID, which is never committed
(see apps/macos/project.yml). Running the unsandboxed helper and labelling the result "entitled"
would satisfy the criterion while proving nothing — which the spec names as the single most likely
way this feature ships broken.

Build the fixture bundles first, then point this script at the App Group container path with --dir.
MSG
  exit 3
fi

if [[ -z "$store_dir" ]]; then
  store_dir="$(mktemp -d)"
  cleanup() { rm -rf "$store_dir"; }
  trap cleanup EXIT
fi

echo "=== SCR-0001 shared-WAL spike (UNENTITLED — evidence, not a verdict) ==="
echo "macOS:      $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
echo "hardware:   $(sysctl -n machdep.cpu.brand_string), $(( $(sysctl -n hw.memsize) / 1073741824 )) GB"
echo "date:       $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "duration:   ${seconds}s, target ${tps} tx/s per extension + ${host_tps} tx/s host"
echo "store dir:  $store_dir"
echo

log_dir="$(mktemp -d)"
"$helper" write-load       "$store_dir" domain-a ext-a "$seconds" "$tps" --read >"$log_dir/ext-a.txt" 2>&1 &
pid_a=$!
"$helper" write-load       "$store_dir" domain-b ext-b "$seconds" "$tps" --read >"$log_dir/ext-b.txt" 2>&1 &
pid_b=$!
"$helper" host-command-load "$store_dir" domain-a "$seconds" "$host_tps"        >"$log_dir/host.txt"  2>&1 &
pid_host=$!

status=0
for pid in $pid_a $pid_b $pid_host; do
  wait "$pid" || status=1
done

echo "--- extension-role A ---"; cat "$log_dir/ext-a.txt"
echo "--- extension-role B ---"; cat "$log_dir/ext-b.txt"
echo "--- host-role       ---"; cat "$log_dir/host.txt"
echo
echo "--- integrity_check ---"
"$helper" integrity "$store_dir"
echo
echo "--- -shm / -wal presence (a process that did not create them must see them) ---"
ls -l "$store_dir" | sed 's/^/  /'
rm -rf "$log_dir"

if [[ $status -ne 0 ]]; then
  echo "one or more processes exited non-zero" >&2
  exit 1
fi

cat <<'MSG'

REMINDER: every process above was unsandboxed and unentitled. Record these numbers in
docs/spikes/SCR-0001-wal-spike.md as unentitled evidence. The R1 verdict (AC11) stays open until the
same run happens across signed, sandboxed, App-Group-entitled processes.
MSG
