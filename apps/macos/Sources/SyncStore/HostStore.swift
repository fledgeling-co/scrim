import Foundation
import GRDB

/// The host-role surface.
///
/// **There is deliberately no write member for items, anchors, transfers, pins, conflicts or
/// errors here** (R4, AC9). The host writes durable user intent and nothing else; everything
/// else it reaches through `StoreReading`. Adding a sync-state write member to this protocol is
/// the change AC9's negative-compilation fixture and protocol-surface test exist to catch.
public protocol HostStoring: StoreReading {
    @discardableResult
    func enqueue(_ command: Command) throws -> Command
}

/// The host's handle on the shared store. Opened with `StoreRole.host`, so even a caller that
/// reaches `store.writeSyncState` directly is rejected at runtime (AC9's positive half).
public final class HostStore: HostStoring {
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

    public func close() { store.close() }
}
