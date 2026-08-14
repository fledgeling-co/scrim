import Foundation
import GRDB

/// The host-role surface.
///
/// **There is deliberately no write member for items, anchors, transfers, pins, conflicts or
/// errors here** (R4, AC9). The host writes durable user intent and nothing else; everything
/// else it reaches through `StoreReading`.
///
/// `purgeDomain(_:)` is the single documented exception (R4a), and it is a *deletion* of a whole
/// domain rather than a state transition on one — there is no way to express it as an extension
/// write, because the extension it would belong to has been deregistered. Adding any other
/// sync-state write member to this protocol is the change AC9's negative-compilation fixture and
/// protocol-surface test exist to catch.
public protocol HostStoring: StoreReading {
    @discardableResult
    func enqueue(_ command: Command) throws -> Command
    func purgeDomain(_ domainId: String) throws
}

/// The host's handle on the shared store. Opened with `StoreRole.host`, so even a caller that
/// reaches `store.writeSyncState` directly is rejected at runtime (AC9's positive half).
///
/// `AccountRecordWriting` (SCR-0020 R2) is declared here rather than on the extension in
/// `AccountRecordTable.swift` only because a `Sendable`-refining protocol has to be adopted in the
/// class's own file. What it means lives with the protocol.
public final class HostStore: HostStoring, AccountRecordWriting {
    public let store: SyncStore

    public init(store: SyncStore) {
        self.store = store
    }

    /// Opens the store in the host role.
    public static func open(
        locator: AppGroupLocating,
        clock: StoreClock = SystemClock(),
        notificationName: String = StoreTuning.changeNotificationName,
        quiescenceInterval: TimeInterval = StoreTuning.quiescenceInterval
    ) throws -> HostStore {
        HostStore(
            store: try SyncStore(
                locator: locator,
                role: .host,
                clock: clock,
                notificationName: notificationName,
                quiescenceInterval: quiescenceInterval
            )
        )
    }

    /// Records intent. Commands are not RPC — one enqueued while the extension is not running is
    /// executed when it next runs (R13). This spec owns the table and its transitions; the
    /// semantics of any command belong to the feature that executes it (SCR-0008, SCR-0015).
    @discardableResult
    public func enqueue(_ command: Command) throws -> Command {
        var record = command
        record.state = .pending
        record.enqueuedAt = store.clock.now()
        record.acknowledgedAt = nil
        record.acknowledgement = nil
        return try store.writeCommandQueue("enqueueCommand") { db in
            try record.insert(db)
            return record
        }
    }

    /// R4a — removes every row belonging to a domain that is being torn down, tombstone first.
    ///
    /// Called by SCR-0004 at **both** ends of its removal sequence: once before `removeDomain`,
    /// so the tombstone covers the whole teardown window, and once after it, to finish the
    /// deletes. Calling it twice is the intended usage and the second call is cheap; calling it
    /// on a domain with nothing left is a no-op beyond the tombstone insert. It is also the
    /// orphan path's purge (SCR-0004 clause 21a) — an orphan removed without it leaves the same
    /// corpse — and it is **never** called on sign-out (clause 16a), where the account keeps its
    /// rows and its domain.
    ///
    /// Two properties are load-bearing and neither is obvious:
    ///
    /// - **The tombstone is written first and outlives the deletes.** `removeDomain` returning
    ///   does not mean the extension process has exited (Apple calls `invalidate()` "just before
    ///   terminating your extension process"), so an in-flight `createItem` can commit *after*
    ///   the host's purge. Without the tombstone that commit resurrects the corpse — a bare
    ///   `DELETE` racing a dying writer either waits on `BEGIN IMMEDIATE` and is then followed by
    ///   the writer's inserts, or completes and is followed by them anyway.
    /// - **The deletes are chunked**, each its own short transaction (R15). One `DELETE` over a
    ///   100,000-row domain is exactly the very large write transaction that produces the
    ///   multi-GB `-wal` this store exists to prevent.
    ///
    /// Idempotent and restartable, which is what lets SCR-0004 clause 21c re-enter it after an
    /// interrupted removal.
    public func purgeDomain(_ domainId: String) throws {
        let now = store.clock.now()
        try store.writeDomainPurge("purgeDomain.tombstone") { db in
            try db.execute(
                sql: """
                    INSERT INTO domain_tombstones (domain_id, purged_at) VALUES (?, ?)
                    ON CONFLICT(domain_id) DO NOTHING
                    """,
                arguments: [domainId, now]
            )
        }

        for table in StoreLayout.domainScopedTables {
            while true {
                let deleted = try store.writeDomainPurge("purgeDomain.\(table)") { db -> Int in
                    try db.execute(
                        sql: """
                            DELETE FROM \(table) WHERE rowid IN (
                                SELECT rowid FROM \(table) WHERE domain_id = ?
                                LIMIT \(StoreLayout.purgeChunkSize)
                            )
                            """,
                        arguments: [domainId]
                    )
                    return db.changesCount
                }
                if deleted == 0 { break }
            }
        }

        // The chunks are short but there are many of them; a TRUNCATE checkpoint returns the
        // `-wal` to zero rather than leaving the purge's own pages behind (R15).
        try store.checkpointNow()
    }

    public func close() { store.close() }
}