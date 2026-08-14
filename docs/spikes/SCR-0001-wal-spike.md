# SCR-0001 — shared-WAL spike

**Verdict: OPEN — not yet settled.** Neither `shared-WAL` nor `fallback-XPC` has been recorded,
because the run that would settle it cannot be performed in this repository yet. What that means for
the shipped code, and what it would take to close it, is below. This document is the artifact AC11
reviews; it is deliberately not written as though a verdict exists.

- **Date of the runs recorded here:** 2026-08-14 (UTC)
- **Reference machine:** Apple M4 Max, 128 GB RAM, macOS 26.6 (build 25G72)
- **Harness:** `apps/macos/scripts/run-wal-spike.sh`, driving `SyncStoreSpikeHelper` (three
  processes: one host-role, two extension-role on distinct domains)

## Why the verdict is open

R1 requires the spike to run across **three signed, sandboxed processes carrying
`com.apple.security.application-groups`**, against a real App Group container. The spec is explicit
about why an easier version does not count:

> an unsandboxed helper writing to a plain temp directory does not exercise the mechanic under test
> (`claude-local.md` §1.3 — sandbox-mediated directory write access for `-shm`) and cannot produce a
> verdict.

Building those bundles needs a Developer Team ID. This repository never commits one
(`apps/macos/project.yml` injects `DEVELOPMENT_TEAM` from the environment), and the File Provider
extension target does not exist yet (SCR-0004). So the entitled fixture bundles named in spec
Assumption 4 have **not** been built, and no entitled run has happened.

### Both of those blockers have since lifted (checked 2026-08-15)

Recorded here because a blocker that quietly stops being true is the kind of thing nobody re-checks,
and this document is the artifact AC11 reviews.

- **The extension target exists.** SCR-0004 merged and builds a real embedded `ScrimFileProvider.appex`.
- **A signing identity is available on the reference machine.** `security find-identity -v -p
  codesigning` returns a valid *Developer ID Application* and *Apple Distribution* pair, so the team
  identifier the bundles need is derivable from the keychain rather than absent. It is still not
  committed and still comes from the environment; nothing about the repository's secret discipline
  changes.

**The verdict is still OPEN, and deliberately so.** What remains is not a missing credential but
unbuilt work: three signed, sandboxed fixture bundles sharing a real App Group container, and a
harness pointed at that container with `--dir`. `run-wal-spike.sh --entitled` still refuses, which is
correct — the refusal is about the bundles, not the team id.

This was not started when it was found. SCR-0001 has already merged with the spike open and
documented, closing it moves no ledger row, and five implementation runners held the machine at the
time. It is a real piece of outstanding work with a known shape, not a blocked one.

`run-wal-spike.sh --entitled` refuses rather than running the unsandboxed helper under an entitled
label. AC4's tests exist in `Tests/SyncStoreTests/ConcurrencyTests.swift` and are explicitly skipped
with the same reason. Nothing in the suite reports an entitled result it did not measure.

## What the unentitled runs did establish

Three **unsandboxed** OS processes, one shared WAL database in one directory on APFS. This is
evidence about SQLite WAL across ordinary processes. It is **not** evidence about the sandbox
boundary, and no part of it may be cited as an AC4 result.

60 s run, target 120 write tx/s per extension-role process plus 50 tx/s host-role:

| Process | Writes committed | `SQLITE_BUSY` surfaced past the retry policy | Slowest single operation |
|---|---|---|---|
| extension-role A (`domain-a`) | 5,651 | 0 | 0.160 s |
| extension-role B (`domain-b`) | 5,620 | 0 | 0.157 s |
| host-role (commands + reads) | 2,456 | 0 | 0.158 s |
| **aggregate** | **13,727 (229 tx/s)** | **0** | **0.160 s** |

- `PRAGMA integrity_check` after the run: `ok`.
- The slowest operation was 0.160 s against a configured `busy_timeout` of 5 s — 0.03× the timeout,
  where AC4's operational definition of "no deadlock" allows 10×.
- `sync.sqlite-shm` was created by whichever process opened first and was read and written by the
  other two, which did not create it.
- Row counts matched what was written, and every write was visible to the other processes' reads.

Sustained aggregate write rate on this machine was **229 tx/s**, which is ~940 KB/s of WAL growth.
That is far above the ~24.86 KB/sec background-throttle figure `gemini.md` attributes to macOS —
but that figure has no Evidence Table row and its inline citation is an unattributed grounding
redirect, and these processes were foreground and unsandboxed, so this measurement neither confirms
nor refutes it. It is recorded, not designed to.

## Two defects the three-process run found

Both were live in the implementation and are fixed. Both are the shape of an ordinary two-account
install starting up, and **neither is sandbox-dependent**, so both are now guarded by
`ConcurrencyTests.testThreeProcessesOpeningOneFreshStoreAllSurvive`, which runs in the default gate.

1. **A racing open died outright.** `DatabasePool` runs `PRAGMA journal_mode = WAL` while opening.
   That statement takes an exclusive lock and does not go through SQLite's busy handler, so
   `busy_timeout` does not cover it. Both extension-role processes died at open with
   `SQLite error 5: database is locked - while executing PRAGMA journal_mode = WAL` while the host
   ran on. In the field: an extension that refuses to start whenever the host happens to be writing.
   Fixed by a bounded retry on the open itself (`SyncStore.openPool`, `StoreTuning.openRetryLimit`).

2. **Concurrent migrations raced.** `DatabaseMigrator` decides which migrations to run from a read
   taken *before* the write transaction that runs them, so two processes both read "v1 has not run"
   and both tried to create the schema; the loser died with
   `SQLite error 1: table "items" already exists`. `BEGIN IMMEDIATE` serialises the transactions but
   not that decision. Fixed with a cross-process advisory lock over a file in the store directory
   (`StoreFileLock`), so the second process re-reads `grdb_migrations` after the first has committed
   and finds nothing to do.

The second fix adds a dependency worth naming: `flock` on a file in the store directory. That is the
same sandbox-mediated capability the store already needs, so it does not widen the entitled surface —
but it is one more thing the entitled run has to confirm works, not just the `-shm`.

## Tuning values these runs support

Chosen per Assumption 6 from the measurements above, and all in `StoreTuning`:

| Constant | Value | Why |
|---|---|---|
| `busy_timeout` | 5 s | slowest observed operation was 0.160 s, ~30× headroom |
| `wal_autocheckpoint` | 1,000 pages | caps routine WAL growth near 4 MB; AC5 measured a 4.14 MB peak over 10,000 transactions against a 16 MB ceiling |
| quiescence interval | 0.5 s | short enough that a TRUNCATE checkpoint lands well inside AC5's 5 s, long enough not to fire mid-burst |
| lease timeout | 60 s (2 s in tests) | AC3 requires a test-configurable value of at most 2 s; the product value is separate |
| busy retry limit | 3, 50 ms base, doubling | zero busy errors reached this in any run |
| open retry limit | 8, 40 ms base, doubling | ~10 s worst case, longer than any write transaction this store performs |

## What would close this

1. Build the entitled fixture bundles from spec Assumption 4 — one host-shaped and two
   extension-shaped, signed, sandboxed, sharing `$(TeamIdentifierPrefix)app.scrim.shared`. This needs
   a Developer Team ID in the environment.
2. Point `run-wal-spike.sh --dir` at the App Group container path and run the AC4 scenario: 60 s at
   ≥200 aggregate write tx/s, each extension-role process also reading; then re-run with the
   host-role process `SIGKILL`ed at 30 s.
3. Confirm, from a process that did not create them, that `-wal`, `-shm` and the migration lock file
   are all visible and writable inside the sandbox.
4. Record the verdict — `shared-WAL` or `fallback-XPC` — here, with the machine, the macOS build,
   the measurements and the date, and un-skip `ConcurrencyTests`.

Until then the implementation ships on the **shared-WAL branch (R2–R19) unverified at the sandbox
boundary**. That is a deliberate, recorded position, not an oversight: the access-layer API is handle-first
precisely so that R20's per-process store plus XPC control plane changes only the implementation if
the entitled run comes back unsafe. A reviewer holding AC11 should read this section as the criterion
being **open**, and should not treat the unentitled table above as satisfying AC4.

## Which SQLite this actually runs on (measured 2026-08-15)

The spike's open question was to record `sqlite_version()` and decide whether to pin. Recorded, by
linkage rather than by asking a library that might not be the one in use:

| Source | Version |
|---|---|
| `/usr/bin/sqlite3` (system CLI) | **3.51.0** |
| Python 3's bundled `sqlite3` module | 3.53.3 — **irrelevant**, a separate copy |
| What the built test bundle links | `/usr/lib/libsqlite3.dylib`, per `otool -L` |

GRDB.swift declares SQLite as a `.systemLibrary`, and `otool -L` on
`ScrimPackagePackageTests.xctest` shows `/usr/lib/libsqlite3.dylib` — so the product runs on the
system copy, **3.51.0**, and is inside the WAL-reset window this spike was written about. The
Python figure is recorded only because it is the number a casual check returns, and it would suggest
the opposite conclusion.

**What is left is a decision, not a measurement.** The system library cannot be pinned; reaching
≥ 3.51.3 means building GRDB against a custom SQLite (its SQLCipher/custom-SQLite variants exist for
exactly this), which changes what ships and what has to be signed. That trade — a vendored SQLite in
an App Group database read by two processes, against a documented WAL-reset bug this architecture is
the trigger for — is owner's call, and the entitled spike run should measure whether the bug
actually bites here before it is made.

