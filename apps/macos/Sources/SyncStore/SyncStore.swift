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
        self.pool = try DatabasePool(path: databaseURL.path, configuration: config)
        self.notifier = StoreChangeNotifier(
            name: notificationName,
            coalescingInterval: StoreTuning.notificationCoalescingInterval
        )
        self.walMaintainer = WALMaintainer(
            pool: pool,
            walURL: StoreLayout.walURL(in: directory),
            quiescenceInterval: quiescenceInterval
        )
        try Migrations.migrator().migrate(pool)
    }

    deinit { close() }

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
    public func observeChanges(_ handler: @escaping @Sendable () -> Void) -> StoreChangeObservation {
        notifier.observe(handler)
    }

    /// Emits the notification without a write, for a consumer that needs to prime its observers.
    public func postChangeNotification() {
        notifier.postCoalesced()
    }
}
