import Foundation
import GRDB

/// Which role a process opened the store in.
///
/// This is a discipline over *roles*, not over processes. A File Provider extension instance is
/// created per domain (`openai-gpt56.md` §1.2, High Confidence), so several `.fileProviderExtension`
/// writers run at once on a multi-account install; every sync-state write is domain-scoped for
/// that reason (R4).
public enum StoreRole: String, Sendable {
    case host
    case fileProviderExtension
}

public enum StoreError: Error, CustomStringConvertible, Equatable {
    /// A sync-state mutation was attempted through the coordinator with a host role. The type
    /// system stops this at compile time on `HostStore`; this is the runtime backstop for a
    /// caller that reached the coordinator directly (AC9).
    case roleNotPermitted(role: StoreRole, operation: String)
    /// `SQLITE_BUSY` survived the retry policy and is being surfaced to the caller (AC4).
    case busyRetryExhausted(operation: String, attempts: Int)
    case pageSizeOutOfRange(requested: Int, maximum: Int)
    case transferNotFound(id: Int64)
    case leaseNotHeld(id: Int64, owner: String)
    /// A sync-state write landed on a domain that `purgeDomain(_:)` has tombstoned (R4a). Raised
    /// by the schema trigger and translated here, so a late write from a dying extension instance
    /// is rejected rather than resurrecting rows the purge deleted.
    case domainTombstoned(operation: String)
    /// SCR-0019 R13 — a `pin_membership` transition the origin is not allowed to make.
    ///
    /// The one that matters is `fill → materialized`: what the system holds is the authority for
    /// what is kept offline, and a transfer we believe succeeded is a belief. A caller attempting
    /// it has a bug, so it raises rather than silently leaving the row where it was.
    case illegalPinTransition(from: String, to: String, origin: String)

    public var description: String {
        switch self {
        case let .roleNotPermitted(role, operation):
            return "role \(role.rawValue) may not perform \(operation)"
        case let .busyRetryExhausted(operation, attempts):
            return "SQLITE_BUSY survived \(attempts) attempts during \(operation)"
        case let .pageSizeOutOfRange(requested, maximum):
            return "page size \(requested) outside 1...\(maximum)"
        case let .transferNotFound(id):
            return "no transfer with id \(id)"
        case let .leaseNotHeld(id, owner):
            return "transfer \(id) is not leased by \(owner)"
        case let .domainTombstoned(operation):
            return "\(operation) targets a domain that has been purged"
        case let .illegalPinTransition(from, to, origin):
            return "\(origin) may not move a pin member from \(from) to \(to)"
        }
    }
}

/// The shared machinery behind both role handles: one `DatabasePool`, one transaction
/// coordinator, the WAL bound and the change notification.
///
/// Callers do not build this directly — `HostStore.open` and `ExtensionStore.open` do, so a
/// process cannot accidentally acquire a writer handle it has no role for.
public final class SyncStore: @unchecked Sendable {
    public let role: StoreRole
    public let directory: URL
    public let databaseURL: URL
    public let clock: StoreClock

    let pool: DatabasePool
    private let notifier: StoreChangeNotifier
    private let walMaintainer: WALMaintainer
    private let lock = NSLock()
    private var isClosed = false

    /// Opens (creating if needed) the store directory, the database, and runs migrations.
    ///
    /// The directory is created before the database because WAL across sandboxed processes needs
    /// write access to the directory, not just the file (`claude-local.md` §1.3, R2).
    public init(
        locator: AppGroupLocating,
        role: StoreRole,
        clock: StoreClock = SystemClock(),
        notificationName: String = StoreTuning.changeNotificationName,
        quiescenceInterval: TimeInterval = StoreTuning.quiescenceInterval
    ) throws {
        self.role = role
        self.clock = clock
        let directory = try locator.storeDirectory()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        self.directory = directory
        self.databaseURL = StoreLayout.databaseURL(in: directory)

        let config = StoreConfiguration.makeConfiguration(label: "SyncStore.\(role.rawValue)")
        self.pool = try SyncStore.openPool(at: databaseURL, configuration: config)
        self.notifier = StoreChangeNotifier(
            name: notificationName,
            coalescingInterval: StoreTuning.notificationCoalescingInterval
        )
        self.walMaintainer = WALMaintainer(
            pool: pool,
            walURL: StoreLayout.walURL(in: directory),
            quiescenceInterval: quiescenceInterval
        )
        // Migrations are serialised across processes. `DatabaseMigrator` decides which migrations
        // to run from a read taken *before* the write transaction that runs them, so two processes
        // opening a fresh store can both decide to create the schema and the loser dies with
        // "table already exists" — measured, not theoretical (see StoreFileLock). Holding the lock
        // makes the second process re-read `grdb_migrations` after the first has committed, and
        // find nothing left to do.
        try StoreFileLock.withLock(at: StoreLayout.migrationLockURL(in: directory)) {
            try Migrations.migrator().migrate(pool)
        }
    }

    deinit { close() }

    /// Opens the pool, retrying a busy open.
    ///
    /// `DatabasePool` runs `PRAGMA journal_mode = WAL` while opening, and that statement takes an
    /// exclusive lock and does **not** go through SQLite's busy handler — so `busy_timeout` does
    /// not cover it. With one host and an extension instance per domain all opening the same file
    /// (Assumption 3), an open that raced a writer failed outright: measured in the three-process
    /// spike run, both extension-role processes died at open with
    /// `SQLite error 5: database is locked - while executing PRAGMA journal_mode = WAL` while the
    /// host ran on. In the field that is an extension that refuses to start whenever the host
    /// happens to be writing, so the open retries rather than propagating.
    ///
    /// The retry is bounded: past the budget the error surfaces, because an open that can never
    /// succeed must not become a hang.
    private static func openPool(at url: URL, configuration: Configuration) throws -> DatabasePool {
        var attempt = 0
        while true {
            do {
                return try DatabasePool(path: url.path, configuration: configuration)
            } catch let error as DatabaseError
                where error.resultCode == .SQLITE_BUSY || error.resultCode == .SQLITE_LOCKED
            {
                attempt += 1
                guard attempt < StoreTuning.openRetryLimit else { throw error }
                Thread.sleep(
                    forTimeInterval: StoreTuning.openRetryBaseDelay * pow(2, Double(attempt - 1))
                )
            }
        }
    }

    public func close() {
        lock.lock()
        let alreadyClosed = isClosed
        isClosed = true
        lock.unlock()
        guard !alreadyClosed else { return }
        walMaintainer.cancel()
        notifier.cancel()
        try? pool.close()
    }

    // MARK: - Access

    public func read<T>(_ body: (Database) throws -> T) throws -> T {
        try pool.read(body)
    }

    /// Every sync-state transition goes through here (R4). Rejects a host role at runtime.
    ///
    /// Writes are short and committed — never held open across a File Provider callback (R15).
    /// GRDB 7 performs all writes with `BEGIN IMMEDIATE` (its v7.0.0 breaking change), which is
    /// R3's requirement; `StoreConfigurationTests` asserts it rather than trusting the default.
    @discardableResult
    public func writeSyncState<T>(
        _ operation: String,
        _ body: (Database) throws -> T
    ) throws -> T {
        guard role == .fileProviderExtension else {
            throw StoreError.roleNotPermitted(role: role, operation: operation)
        }
        return try performWrite(operation, body)
    }

    /// The command queue is the one table both roles touch: the host enqueues intent, the
    /// extension acknowledges it (R13).
    @discardableResult
    func writeCommandQueue<T>(
        _ operation: String,
        _ body: (Database) throws -> T
    ) throws -> T {
        try performWrite(operation, body)
    }

    /// R4a — the documented host-role exception to R4, and the only one.
    ///
    /// `purgeDomain(_:)` is the one host write that reaches the sync-state tables, because after
    /// `removeDomain` there is no extension instance left to delete that domain's rows and
    /// SCR-0004 clause 2 mints a fresh UUID at the next sign-in — so without it a
    /// removed-and-re-added 100,000-item account leaves a permanent 100,000-row corpse.
    ///
    /// It is confined to the host role rather than merely permitted there: an extension instance
    /// has `writeSyncState` for its own domain and has no business purging one.
    @discardableResult
    func writeDomainPurge<T>(
        _ operation: String,
        _ body: (Database) throws -> T
    ) throws -> T {
        guard role == .host else {
            throw StoreError.roleNotPermitted(role: role, operation: operation)
        }
        return try performWrite(operation, body)
    }

    /// SCR-0020 R2 — the `accounts` table, host role only.
    ///
    /// A second host-confined writer beside `writeDomainPurge` rather than a reuse of it: the
    /// purge gate names an operation the extension "has no business" performing on another
    /// domain, and an account write is a different claim — the host owns account identity because
    /// it owns sign-in, and the extension reads the record to find out which account its domain
    /// belongs to. Confined rather than merely permitted, so a future extension-side write fails
    /// at runtime here as well as failing to find a writer to call.
    @discardableResult
    func writeAccountRecords<T>(
        _ operation: String,
        _ body: (Database) throws -> T
    ) throws -> T {
        guard role == .host || operation == Self.extensionPermittedAccountWrite else {
            throw StoreError.roleNotPermitted(role: role, operation: operation)
        }
        return try performWrite(operation, body)
    }

    /// The one account write the extension role may perform.
    ///
    /// **An exemption by name, not a role widening**, and the distinction is the whole design.
    /// SCR-0002 R22's reauthorization latch is the single fact about an account that only the
    /// extension can learn, and it can learn it while the host is not running at all, since the
    /// extension is specified to keep syncing without the app. Host-only meant the extension
    /// broadcast "sign in again" and wrote nothing, so the record still said connected and a
    /// relaunch showed a healthy account whose refresh token was dead.
    ///
    /// One greppable string buys exactly one three-column UPDATE that can only move an account
    /// *into* the latched state. Clearing stays host-only, which is what stops this becoming a
    /// general second writer on account identity.
    static let extensionPermittedAccountWrite = "latchAccountNeedsReauthorization"

    private func performWrite<T>(
        _ operation: String,
        _ body: (Database) throws -> T
    ) throws -> T {
        var attempt = 0
        while true {
            do {
                let result = try pool.write(body)
                walMaintainer.didCommitWrite()
                notifier.postCoalesced()
                return result
            } catch let error as DatabaseError
                where error.message?.contains(StoreLayout.tombstoneRejectionMessage) == true
            {
                // R4a — the schema trigger fired. Surfaced as a typed store error rather than a
                // raw SQLite constraint failure, because a late write from a dying extension
                // instance is a known, expected state and not a corruption signal.
                throw StoreError.domainTombstoned(operation: operation)
            } catch let error as DatabaseError where error.resultCode == .SQLITE_BUSY {
                attempt += 1
                guard attempt < StoreTuning.busyRetryLimit else {
                    throw StoreError.busyRetryExhausted(
                        operation: operation,
                        attempts: attempt
                    )
                }
                // Exponential backoff on top of busy_timeout: the timeout handles an overlapping
                // writer, this handles the case where it expired anyway.
                Thread.sleep(
                    forTimeInterval: StoreTuning.busyRetryBaseDelay * pow(2, Double(attempt - 1))
                )
            }
        }
    }

    // MARK: - WAL bound (R15, AC5)

    /// Current `-wal` size in bytes, and the largest ever observed by this process.
    public var walSizeBytes: Int64 { walMaintainer.currentWALSize() }
    public var peakWALSizeBytes: Int64 { walMaintainer.peakWALSize }

    /// Runs a TRUNCATE checkpoint now, without waiting for quiescence.
    public func checkpointNow() throws {
        try walMaintainer.checkpoint(.truncate)
    }

    // MARK: - Observation (R18)

    /// Observe committed writes. A missed notification is **expected**: this is a "refresh now"
    /// hint and never a correctness signal. Consumers must be correct under a polling fallback
    /// and may make no correctness decision on a notification alone (R18,
    /// `openai-gpt56.md` §1.2 IPC table). Which consumer polls and how often belongs to SCR-0008.
    ///
    /// Delivery is on the **main runloop**: `CFNotificationCenterGetDarwinNotifyCenter` schedules
    /// its callbacks there, so a consumer that blocks its main thread receives nothing until it
    /// stops (measured — 200 committed writes produced zero wakes across a blocked main thread and
    /// two across a running one). That is another reason the notification is a hint: a busy
    /// consumer silently misses wakes, and only the polling fallback closes the gap.
    public func observeChanges(_ handler: @escaping @Sendable () -> Void) -> StoreChangeObservation {
        notifier.observe(handler)
    }

    /// Emits the notification without a write, for a consumer that needs to prime its observers.
    public func postChangeNotification() {
        notifier.postCoalesced()
    }
}
