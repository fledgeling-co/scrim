#!/usr/bin/env bash
# SCR-0007 R26 — the File Provider callbacks are the sole local-change input.
#
# A parallel FSEvents/kqueue watcher over the domain root produces duplicate and contradictory
# change detection, and it is also what a rename heuristic would be built on — the thing both the
# brief and Apple's own guidance forbid. This is scoped to file watchers, not to the bare word
# `DispatchSource`: a blanket grep would ban the GCD timer the upload backoff is entitled to use.
#
# `UploadSourceScanTests` asserts the same rule inside `swift test`, with a positive control. This
# script is the build-time half, so a build that never runs the suite still fails.
set -euo pipefail
cd "$(dirname "$0")/.."

targets=(Sources/FileProviderExtension Sources/AppCore/Upload)
patterns='FSEventStreamCreate|FSEventStreamStart|makeFileSystemObjectSource|EVFILT_VNODE|kqueue\('

# Prove the scan reached the tree before trusting an empty result.
file_count=$(find "${targets[@]}" -name '*.swift' | wc -l | tr -d ' ')
if [ "$file_count" -lt 5 ]; then
  echo "R26 scan found only $file_count Swift files under ${targets[*]} — the scan is broken, not the tree." >&2
  exit 1
fi

if grep -REn "$patterns" "${targets[@]}" --include='*.swift'; then
  echo "R26: a file watcher exists in the extension target or the upload engine." >&2
  echo "File Provider callbacks are the sole local-change input (spec-SCR-0007 R2, R26)." >&2
  exit 1
fi

echo "R26: no file watcher in ${targets[*]} ($file_count files scanned)."
