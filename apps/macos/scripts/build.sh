#!/usr/bin/env bash
# Unsigned local/debug build. Requires: brew install xcodegen
set -euo pipefail
cd "$(dirname "$0")/.."
# SCR-0007 R26 — fails the build if a parallel file watcher appears in the extension target.
./scripts/check-no-file-watchers.sh
xcodegen generate --quiet
xcodebuild -project Scrim.xcodeproj -scheme Scrim -configuration Debug \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
