#!/usr/bin/env bash
# AC9, negative-compilation half.
#
# Swift has no built-in negative-compilation test, so this script is it: it type-checks a committed
# fixture that attempts a sync-state write through the host-role handle and REQUIRES the compiler to
# reject it. If the fixture compiles, the host role has acquired a write member it must not have and
# this script fails.
#
# Run from anywhere; paths are resolved relative to this script.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
package_dir="$(cd "$script_dir/.." && pwd)"
products_dir="${1:-$package_dir/.build/debug}"
fixture="$package_dir/Tests/SyncStoreTests/Fixtures/HostRoleWriteMustNotCompile.swift.fixture"

if [[ ! -f "$fixture" ]]; then
  echo "AC9: fixture missing at $fixture" >&2
  exit 1
fi

if [[ ! -f "$products_dir/Modules/SyncStore.swiftmodule" ]]; then
  echo "AC9: SyncStore.swiftmodule not found under $products_dir/Modules — build the package first" >&2
  exit 1
fi

# swiftc will not read a file whose extension is not .swift, and the fixture must not carry that
# extension or SPM would compile it as part of the test target.
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
cp "$fixture" "$staging/HostRoleWriteMustNotCompile.swift"

compiler_output="$staging/output.txt"

# SyncStore.swiftmodule transitively needs GRDB, and GRDB needs its GRDBSQLite clang module. The
# checkout path is where SPM leaves that modulemap.
grdb_sqlite_include="$package_dir/.build/checkouts/GRDB.swift/Sources/GRDBSQLite"
extra_includes=()
if [[ -d "$grdb_sqlite_include" ]]; then
  extra_includes+=(-Xcc -fmodule-map-file="$grdb_sqlite_include/module.modulemap" -I "$grdb_sqlite_include")
fi

set +e
xcrun swiftc -typecheck \
  -I "$products_dir/Modules" \
  "${extra_includes[@]}" \
  -target "$(uname -m)-apple-macosx14.0" \
  "$staging/HostRoleWriteMustNotCompile.swift" >"$compiler_output" 2>&1
status=$?
set -e

if [[ $status -eq 0 ]]; then
  echo "AC9 FAILED: the host-role write fixture compiled. The host role must have no write member" >&2
  echo "for items, anchors, transfers, pins, conflicts or errors (spec R4/AC9)." >&2
  exit 1
fi

# A compile failure for the wrong reason (a missing module, a typo) would pass a check that only
# looked at the exit code, so the diagnostic has to be about the member itself.
if ! grep -qiE "value of type '.*HostStor(e|ing)'|has no member|cannot find" "$compiler_output"; then
  echo "AC9 INCONCLUSIVE: the fixture failed to compile, but not because the write member is absent." >&2
  echo "--- compiler output ---" >&2
  cat "$compiler_output" >&2
  exit 1
fi

echo "AC9 ok: the host-role write fixture does not compile, as required."
exit 0
