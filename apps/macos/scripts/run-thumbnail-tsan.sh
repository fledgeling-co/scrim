#!/usr/bin/env bash
# SCR-0012 R22 / AC11 — the thumbnail concurrency suite under the thread sanitizer.
#
# WHY THIS IS A SCRIPT AND NOT PART OF THE GATE
#
#   `swift test --sanitize=thread` rebuilds the whole package instrumented, which takes minutes and
#   roughly triples the runtime of every other suite in the repo. Running it on every `swift test`
#   would make the ordinary gate slow enough that people stop running it, which costs more than this
#   check buys. So it is on demand, and this file is where the invocation lives so nobody has to
#   remember the flags.
#
# WHAT IT ASSERTS
#
#   R22 — the cache, the in-flight registry and the progress counter are synchronised. AC11's
#   200-item batch driven from eight readers, with a transport that completes out of order, reports
#   no data race, and its per-item callback count and `completedUnitCount` are exact.
#
# WHAT IT CANNOT SETTLE
#
#   TSan reports races it *observes*. A clean run over one interleaving is evidence, not a proof of
#   freedom — which is why the counters are asserted exactly on every ordinary run too, and why the
#   batch is 200 items rather than a handful.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

echo "==> swift test --sanitize=thread --filter ThumbnailProtocolMechanicsTests"
echo "    (a full instrumented rebuild; several minutes is normal)"

TSAN_OPTIONS="halt_on_error=1" \
  swift test --sanitize=thread --filter ThumbnailProtocolMechanicsTests

echo
echo "==> clean: no data race reported over this run's interleaving."
