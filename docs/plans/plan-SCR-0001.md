# plan-SCR-0001 — The durable store both processes share

Spec: `docs/specs/spec-SCR-0001.md` · Surface: macos · No UI, no mock.
Layer: **GRDB.swift 7.11.x** (spec Assumption 1) as a new SPM target `SyncStore`, sibling to
`AppCore` — keeps GRDB out of `AppCore` and lets the extension link the store alone at SCR-0004.

## Order of work

**A. Spike first, gate on it (R1, AC11).** Nothing else is built until the verdict is written.
`Sources/SyncStoreSpikeHelper` (executable) + `Tests/SyncStoreTests/SharedWALSpikeTests.swift`
drive two OS processes over one WAL database in a container directory: concurrent reads during a
write, writer serialization under `BEGIN IMMEDIATE`, `-shm` creation, `SIGKILL` on the writer
mid-transaction, `PRAGMA integrity_check` after. Measurements land in
`docs/spikes/spike-SCR-0001-shared-wal.md` with a one-line verdict (shared WAL viable → R2–R19;
unsafe → R20 fallback). Lease timeout, `busy_timeout`, `wal_autocheckpoint` and backoff are chosen
from these numbers (Assumption 6), not pre-set.

**B. Location and configuration (R2, R3).** `AppGroupContainer.swift` — `AppGroupLocating`
protocol, real impl over `containerURL(forSecurityApplicationGroupIdentifier:)`, temp-dir double
for tests; the store directory holds db + `-wal` + `-shm`, nothing in a private container.
`StoreConfiguration.swift` is the single home for `journal_mode=WAL`, `synchronous=NORMAL`,
`foreign_keys=ON`, `busy_timeout`, `wal_autocheckpoint`, and
`Configuration.defaultTransactionKind = .immediate` (that one line is R3's `BEGIN IMMEDIATE` for
every write, migrations included). Entitlement `com.apple.security.application-groups` added to
`Signing/App.entitlements` using `$(TeamIdentifierPrefix)` — no Team ID committed.

**C. Schema and migrations (R5–R14).** `Migrations/Migrations.swift` registers forward-only ordered
migrations on GRDB `DatabaseMigrator` (`eraseDatabaseOnSchemaChange` off); a failed migration rolls
back to the prior version. `SchemaVersion.head` + `recordedSchemaVersion()` satisfy "version
tracked in the database". `Migrations/V1_InitialSchema.swift` creates:

| Table | Notes |
|---|---|
| `items` | PK Drive `fileId`; parent, name, mime, remote mtime/size, Drive `version`, content-version token, trashed/shortcut/`is_workspace_doc` flags, `is_materialized` + `local_bytes` **commented as a cache macOS owns** (R5). `md5_checksum`/`sha256_checksum` nullable, null for Workspace docs (R6). |
| `sync_anchors` | one row per (domain, scope): serialised `startPageToken`, obtained-at, `is_valid` (R7). |
| `transfers` | direction, fileId, requested version, byte progress, resumable session URI + expiry, attempts, next-attempt-at, state, `lease_owner` + `lease_heartbeat_at`. Partial unique index on `(file_id, direction, requested_version) WHERE state NOT IN (terminal)` (R8). |
| `pins` | pin root fileId, pinned-at, account; `pin_membership(pin_root_id, file_id)` attributes a descendant to its root (R10). |
| `conflicts` | local + remote item refs, discovered-at, resolution state — **no discard-a-side value** (R11). |
| `errors` | `class` (fault vs non-fault: rateLimited / autoEvicted / offline are non-faults), optional fileId, first/last seen, occurrence count (R12). |
| `commands` | name, JSON payload, enqueued-at, state, ack — `pauseDomain`/`pinRoot`/`unpinRoot`/`retryTransfer` (R13). |

Every domain-scoped row carries a `domain_id` column; one file for all accounts (Assumption 3).
Indices sized for 100k items with an ordering key on every enumeration read (R19).

**D. Role handles (R4, AC9).** `SyncStore` opens a `DatabasePool` and vends exactly two handles.
`ExtensionStore` is the sole writer of sync state. `HostStore` exposes reads plus
`enqueue(_: Command)` and nothing else — no write method for items/anchors/transfers/pins/
conflicts/errors exists on it. All transitions route through one `TransactionCoordinator` in
`SyncStore`; short transactions only, never held across a callback (R15).

**E. Queries.** `TransferQueue` — claim with lease, heartbeat, and a reclaim scan returning
expired-lease rows to `pending` (R9). `PinQueries.occupancy()` — one query, each pin root with item
count and summed resident `local_bytes` (R17). `ItemQueries.page(after:limit:)` — every
enumeration-facing read bounded, no unbounded API anywhere (R19). `ErrorQueries.record()` — upsert
by (class, fileId), incrementing count and bumping last-seen (R12). `ContentComparison` — the one
checksum-consuming helper; a null checksum means "compare by content-version token", never
corruption (R6, AC12).

**F. Change notification (R18).** `StoreChangeNotifier` — coalesced Darwin notification via
`CFNotificationCenterGetDarwinNotifyCenter` plus a polling fallback; it returns "refresh now",
never a correctness decision. GRDB `ValueObservation` does not observe other processes, so the
notification + poll pair is the mechanism, not a nicety.

**G. WAL bound (R15, AC5).** `checkpointOnQuiescence()` runs `wal_checkpoint(TRUNCATE)` after an
idle interval; `wal_autocheckpoint` set from the spike. Peak `-wal` size is exposed as a readable
field so it can become telemetry later (spec risk 3).

## Test strategy — `Tests/SyncStoreTests`, XCTest, matching the existing `AppCoreTests` style

Every test builds its store through the temp-dir `AppGroupLocating` double, so `swift test` needs
no signing. Two-process tests spawn `SyncStoreSpikeHelper` from the SPM build-products directory.

| AC | Test |
|---|---|
| AC1 | migrate empty → head; `recordedSchemaVersion() == SchemaVersion.head` |
| AC2 | fixture generator materialises each released version + rows; migrate to head preserves rows. **Only v1 is released**, so this proves the harness rather than a real upgrade — stated, not dressed up |
| AC3 | populate queue → `SIGKILL` helper mid-transfer → restart → rows claimable after lease timeout; second in-flight insert for the same `(fileId, direction, version)` rejected |
| AC4 | two processes writing a fixed duration; zero corruption, zero `SQLITE_BUSY` past the retry policy, `PRAGMA integrity_check` clean |
| AC5 | 10,000 single-row write transactions; `-wal` ≤ 16 MB peak, ≤ 4 MB within 5 s of the last write |
| AC6 | write a refresh-token sentinel through every write API, then byte-scan db + `-wal` + `-shm`; plus assert no head-schema column name matches a token/secret vocabulary |
| AC7 | one `occupancy()` query returns every pin root with count and summed bytes |
| AC8 | 100k rows loaded; 1,000-row page < 50 ms, peak RSS < 100 MB via `mach_task_basic_info` |
| AC9 | host handle enqueues a command and cannot mutate sync state; a surface test asserts `HostStore`'s public API contains no sync-state write verb |
| AC10 | non-fault classes for rate limiting / auto-eviction / offline and a fault class round-trip; repeats coalesce into one row with an incremented count |
| AC12 | every checksum path exercised with a Workspace-doc row whose checksum columns are null; no corruption or mismatch reported |

AC8 is timing-sensitive; measured numbers get reported as measured. If it only fails under
concurrent fleet load I will say so rather than loosen the assertion.

## Boundaries stubbed, and why

1. **App Group container URL** — `containerURL(forSecurityApplicationGroupIdentifier:)` returns nil
   without a signed build carrying the entitlement and a real Team ID, which is never committed.
   Behind `AppGroupLocating`; tests use a temp directory. **Unverified: the real container path.**
2. **The sandbox boundary itself** — SPM test processes are not sandboxed and not App-Group-scoped.
   The spike measures SQLite WAL across two OS *processes*, which is not the same claim as across
   the extension/host sandbox boundary. The verdict doc says so in its own words, and the spike is
   re-pointed at the real extension when SCR-0004 lands (Assumption 4).
3. **The File Provider extension as the second process** — out of scope here; the helper executable
   stands in.
4. **OAuth / Keychain** (SCR-0002) — AC6 uses a sentinel string driven through the store's own
   write APIs, not a real auth round trip. What is proven is that the store never persists it.
5. **Cross-process Darwin notification delivery** — verified via the helper if it lands cheaply;
   otherwise coalescing and the polling fallback are tested in-process and the cross-process leg is
   declared unverified. The polling fallback is what makes that acceptable (R18).

## Files

Add: `Sources/SyncStore/**`, `Sources/SyncStoreSpikeHelper/main.swift`,
`Tests/SyncStoreTests/**`, `docs/spikes/spike-SCR-0001-shared-wal.md`.
Change: `apps/macos/Package.swift` (GRDB dependency, two targets, test target),
`apps/macos/Signing/App.entitlements` (app group), `apps/macos/project.yml` (app links
`SyncStore`), `docs/ARCHITECTURE.md` (store + ownership boundary row, same-change doc rule),
`docs/features-to-triage/LEDGER.md` / spec status on completion.

## Gate and carried risk

`pnpm typecheck && pnpm build` at the repo root (Swift is outside turbo, so these cover the JS
workspaces only) plus `cd apps/macos && swift test`. Actual output reported, not claimed.

If the spike returns "unsafe", R20's per-process store + XPC control plane is a materially larger
build than this schedule assumes. The API is designed handle-first so only the implementation
moves — but that branch gets flagged to the orchestrator before it is built, not absorbed silently.
