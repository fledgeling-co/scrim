#!/usr/bin/env bash
# SCR-0015 AC14 (built-product half) — the Release build carries no spike and no testing mode.
#
# `PinSpikeTests` asserts the FILE half: every spike source is `#if SCRIM_PIN_SPIKE`-gated, no
# shipping target depends on `PinSpike`, `project.yml` defines the condition under Debug only, and
# the Release entitlement files carry no testing-mode key. That is a claim about the tree.
#
# This is the claim about the artefact, which is the one that ships: the signed Release binaries
# carry no `com.apple.developer.fileprovider.testing-mode` entitlement and no `PinSpike` symbol.
# Apple requires the entitlement removed before submission, and a build setting that says so is not
# the same as a binary that proves it.
#
# Runs in the signing lane rather than in the gate, because it needs a built, signed Release
# product — which needs a Developer Team ID this repository never commits.
#
# Usage: scripts/check-release-excludes-spike.sh <path/to/Scrim.app>
set -euo pipefail

app="${1:-}"
if [[ -z "$app" || ! -d "$app" ]]; then
  echo "usage: check-release-excludes-spike.sh <path/to/Scrim.app>" >&2
  exit 2
fi

extension_bundle="$app/Contents/PlugIns/ScrimFileProvider.appex"
if [[ ! -d "$extension_bundle" ]]; then
  echo "FAIL: no ScrimFileProvider.appex inside $app" >&2
  echo "      The extension is what makes the domain mountable at all; an app without it is not" >&2
  echo "      the product this check is about." >&2
  exit 1
fi

status=0

check_entitlements() {
  local bundle="$1" label="$2" entitlements
  # `set -o pipefail` is on, and `grep -q` closes the pipe early — which has silently turned this
  # exact shape of check into a pass elsewhere in this project. Capture first, match after.
  entitlements="$(codesign -d --entitlements :- "$bundle" 2>/dev/null || true)"
  if [[ -z "$entitlements" ]]; then
    echo "FAIL: $label is unsigned or carries no entitlements — nothing to check" >&2
    status=1
    return
  fi
  if printf '%s' "$entitlements" | grep -F "com.apple.developer.fileprovider.testing-mode" >/dev/null; then
    echo "FAIL: $label carries com.apple.developer.fileprovider.testing-mode" >&2
    status=1
  else
    echo "ok: $label carries no testing-mode entitlement"
  fi
  # Positive control: the read produced a real entitlement blob, so an empty answer above cannot
  # pass as a clean one.
  if ! printf '%s' "$entitlements" | grep -F "com.apple.security" >/dev/null; then
    echo "FAIL: $label entitlements do not mention com.apple.security — the read is not working" >&2
    status=1
  fi
}

check_symbols() {
  local binary="$1" label="$2" symbols
  symbols="$(nm -gU "$binary" 2>/dev/null || true)"
  if [[ -z "$symbols" ]]; then
    echo "FAIL: could not read symbols from $label" >&2
    status=1
    return
  fi
  if printf '%s' "$symbols" | grep -F "PinSpike" >/dev/null; then
    echo "FAIL: $label exports a PinSpike symbol" >&2
    printf '%s' "$symbols" | grep -F "PinSpike" | head -5 >&2
    status=1
  else
    echo "ok: $label exports no PinSpike symbol"
  fi
  if printf '%s' "$symbols" | grep -F "Spike" >/dev/null; then
    echo "FAIL: $label exports a Spike-prefixed symbol" >&2
    printf '%s' "$symbols" | grep -F "Spike" | head -5 >&2
    status=1
  fi
}

check_entitlements "$app" "Scrim.app"
check_entitlements "$extension_bundle" "ScrimFileProvider.appex"
check_symbols "$app/Contents/MacOS/Scrim" "Scrim.app"
check_symbols "$extension_bundle/Contents/MacOS/ScrimFileProvider" "ScrimFileProvider.appex"

if [[ $status -eq 0 ]]; then
  echo "PASS: the Release product carries no spike and no testing mode"
fi
exit $status
