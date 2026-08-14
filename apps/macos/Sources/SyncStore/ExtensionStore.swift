import Foundation
import GRDB

/// The extension-role surface: the sole writer of sync state (R4).
///
/// Several instances of this run at once — a File Provider extension instance is created per
/// domain — so every write here is domain-scoped, and every state transition goes through the
/// one coordinator on `SyncStore`.
public protocol ExtensionStoring: StoreReading {
    func upsertItems(_ items: [Item]) throws
    func deleteItems(fileIds: [String]) throws
    func setLocalState(fileId: String, isMaterialized: Bool, localBytes: Int64) throws
    func upsertAnchor(_ anchor: SyncAnchor) throws
    func invalidateAnchor(domainId: String, scope: String) throws
    @discardableResult func enqueueTransfer(_ transfer: Transfer) throws -> Transfer
    func claimNextTransfer(domainId: String, owner: String) throws -> Transfer?
    func heartbeatTransfer(id: Int64, owner: String) throws
    func recordTransferProgress(
        id: Int64,
        owner: String,
        bytesTransferred: Int64,
        sessionUri: String?,
        sessionUriExpiresAt: Date?
    ) throws
    func finishTransfer(id: Int64, state: TransferState) throws
    @discardableResult func reclaimExpiredLeases(leaseTimeout: TimeInterval) throws -> Int
    func addPin(_ pin: Pin, members: [String]) throws
    func removePin(domainId: String, fileId: String) throws
    @discardableResult func recordConflict(_ conflict: Conflict) throws -> Conflict
    func resolveConflict(id: Int64, resolution: ConflictResolution) throws
    @discardableResult func recordError(
        domainId: String,
        errorClass: ErrorClass,
        fileId: String?,
        message: String
    ) throws -> ErrorRecord
    func clearError(domainId: String, errorClass: ErrorClass, fileId: String?) throws
    func acknowledgeCommand(id: Int64, state: CommandState, acknowledgement: String?) throws
}

public final class ExtensionStore: ExtensionStoring {
    public let store: SyncStore

    public init(store: SyncStore) {
        self.store = store
    }

    public static func open(
        locator: AppGroupLocating,
        clock: StoreClock = SystemClock(),
        notificationName: String = StoreTuning.changeNotificationName,
        quiescenceInterval: TimeInterval = StoreTuning.quiescenceInterval
    ) throws -> ExtensionStore {
        ExtensionStore(
            store: try SyncStore(
                locator: locator,
                role: .fileProviderExtension,
                clock: clock,
                notificationName: notificationName,
                quiescenceInterval: quiescenceInterval
            )
        )
    }

    public func close() { store.close() }

    // MARK: - Items (R5)

    public func upsertItems(_ items: [Item]) throws {
        guard !items.isEmpty else { return }
        try store.writeSyncState("upsertItems") { db in
            for item in items {
                var record = item
                record.updatedAt = store.clock.now()
                try record.upsert(db)
            }
        }
    }

    public func deleteItems(fileIds: [String]) throws {
        guard !fileIds.isEmpty else { return }
        try store.writeSyncState("deleteItems") { db in
            _ = try Item.deleteAll(db, keys: fileIds)
        }
    }

    /// Updates the columns that cache what macOS owns (R5). Reconciliation, not truth.
    public func setLocalState(fileId: String, isMaterialized: Bool, localBytes: Int64) throws {
        try store.writeSyncState("setLocalState") { db in
            try db.execute(
                sql: """
                    UPDATE items
                    SET is_materialized = ?, local_bytes = ?, updated_at = ?
                    WHERE file_id = ?
                    """,
                arguments: [isMaterialized, localBytes, store.clock.now(), fileId]
            )
        }
    }

    // MARK: - Anchors (R7)

    public func upsertAnchor(_ anchor: SyncAnchor) throws {
        try store.writeSyncState("upsertAnchor") { db in
            try anchor.upsert(db)
        }
    }

    public func invalidateAnchor(domainId: String, scope: String) throws {
        try store.writeSyncState("invalidateAnchor") { db in
            try db.execute(
                sql: "UPDATE sync_anchors SET is_valid = 0 WHERE domain_id = ? AND scope = ?",
                arguments: [domainId, scope]
            )
        }
    }

    // MARK: - Transfers (R8, R9)

    /// The partial unique index rejects a second in-flight row for the same
    /// `(file_id, direction, requested_version)`; this surfaces that as a `DatabaseError` rather
    /// than silently de-duplicating, so a caller learns the work is already queued.
    @discardableResult
    public func enqueueTransfer(_ transfer: Transfer) throws -> Transfer {
        var record = transfer
        record.createdAt = store.clock.now()
        return try store.writeSyncState("enqueueTransfer") { db in
            try record.insert(db)
            return record
        }
    }

    /// Claims the oldest eligible pending row with a lease. One transaction, so two extension
    /// instances cannot claim the same row.
    public func claimNextTransfer(domainId: String, owner: String) throws -> Transfer? {
        let now = store.clock.now()
        return try store.writeSyncState("claimNextTransfer") { db in
            guard
                var transfer = try Transfer.fetchOne(
                    db,
                    sql: """
                        SELECT * FROM transfers
                        WHERE domain_id = ? AND state = ?
                          AND (next_attempt_at IS NULL OR next_attempt_at <= ?)
                        ORDER BY id
                        LIMIT 1
                        """,
                    arguments: [domainId, TransferState.pending.rawValue, now]
                )
            else { return nil }
            transfer.state = .inFlight
            transfer.leaseOwner = owner
            transfer.leaseHeartbeatAt = now
            transfer.attemptCount += 1
            try transfer.update(db)
            return transfer
        }
    }

    public func heartbeatTransfer(id: Int64, owner: String) throws {
        try store.writeSyncState("heartbeatTransfer") { db in
            let changes = try updateLeased(db, id: id, owner: owner) { transfer in
                transfer.leaseHeartbeatAt = store.clock.now()
            }
            guard changes else { throw StoreError.leaseNotHeld(id: id, owner: owner) }
        }
    }

    public func recordTransferProgress(
        id: Int64,
        owner: String,
        bytesTransferred: Int64,
        sessionUri: String? = nil,
        sessionUriExpiresAt: Date? = nil
    ) throws {
        try store.writeSyncState("recordTransferProgress") { db in
            let changes = try updateLeased(db, id: id, owner: owner) { transfer in
                transfer.bytesTransferred = bytesTransferred
                transfer.leaseHeartbeatAt = store.clock.now()
                if let sessionUri { transfer.sessionUri = sessionUri }
                if let sessionUriExpiresAt {
                    transfer.sessionUriExpiresAt = sessionUriExpiresAt
                }
            }
            guard changes else { throw StoreError.leaseNotHeld(id: id, owner: owner) }
        }
    }

    public func finishTransfer(id: Int64, state: TransferState) throws {
        try store.writeSyncState("finishTransfer") { db in
            guard var transfer = try Transfer.fetchOne(db, key: id) else {
                throw StoreError.transferNotFound(id: id)
            }
            transfer.state = state
            transfer.leaseOwner = nil
            transfer.leaseHeartbeatAt = nil
            try transfer.update(db)
        }
    }

    /// A row whose lease heartbeat is older than the timeout returns to `pending`, so an
    /// extension killed mid-transfer resumes rather than stranding work (R9, AC3).
    @discardableResult
    public func reclaimExpiredLeases(
        leaseTimeout: TimeInterval = StoreTuning.leaseTimeout
    ) throws -> Int {
        let cutoff = store.clock.now().addingTimeInterval(-leaseTimeout)
        return try store.writeSyncState("reclaimExpiredLeases") { db in
            try db.execute(
                sql: """
                    UPDATE transfers
                    SET state = ?, lease_owner = NULL, lease_heartbeat_at = NULL
                    WHERE state = ? AND (lease_heartbeat_at IS NULL OR lease_heartbeat_at < ?)
                    """,
                arguments: [
                    TransferState.pending.rawValue,
                    TransferState.inFlight.rawValue,
                    cutoff,
                ]
            )
            return db.changesCount
        }
    }

    private func updateLeased(
        _ db: Database,
        id: Int64,
        owner: String,
        _ mutate: (inout Transfer) -> Void
    ) throws -> Bool {
        guard var transfer = try Transfer.fetchOne(db, key: id) else {
            throw StoreError.transferNotFound(id: id)
        }
        guard transfer.leaseOwner == owner, transfer.state == .inFlight else { return false }
        mutate(&transfer)
        try transfer.update(db)
        return true
    }

    // MARK: - Pins (R10)

    /// `members` attributes descendants to this root. The root is added as a member of itself so
    /// occupancy counts it.
    public func addPin(_ pin: Pin, members: [String] = []) throws {
        try store.writeSyncState("addPin") { db in
            try pin.upsert(db)
            var all = Set(members)
            all.insert(pin.fileId)
            for fileId in all.sorted() {
                try PinMembership(
                    pinRootId: pin.fileId,
                    fileId: fileId,
                    domainId: pin.domainId
                ).upsert(db)
            }
        }
    }

    /// Identity is (domain, fileId) — see `StoreReading.item(domainId:fileId:)`. Deleting by
    /// `fileId` alone would unpin a different account's copy of a shared-drive file.
    public func removePin(domainId: String, fileId: String) throws {
        try store.writeSyncState("removePin") { db in
            // pin_membership cascades on delete via the composite foreign key.
            _ = try Pin.deleteOne(db, key: ["domain_id": domainId, "file_id": fileId])
        }
    }

    // MARK: - Conflicts (R11)

    @discardableResult
    public func recordConflict(_ conflict: Conflict) throws -> Conflict {
        var record = conflict
        record.discoveredAt = store.clock.now()
        return try store.writeSyncState("recordConflict") { db in
            try record.insert(db)
            return record
        }
    }

    public func resolveConflict(id: Int64, resolution: ConflictResolution) throws {
        try store.writeSyncState("resolveConflict") { db in
            try db.execute(
                sql: "UPDATE conflicts SET resolution = ? WHERE id = ?",
                arguments: [resolution.rawValue, id]
            )
        }
    }

    // MARK: - Errors (R12)

    /// Repeated occurrences of one condition produce a single row with an incremented count and
    /// a moved last-seen time (AC10). Read-then-write inside one IMMEDIATE transaction, which is
    /// atomic without needing the `IFNULL` expression index as a conflict target.
    @discardableResult
    public func recordError(
        domainId: String,
        errorClass: ErrorClass,
        fileId: String? = nil,
        message: String
    ) throws -> ErrorRecord {
        let now = store.clock.now()
        return try store.writeSyncState("recordError") { db in
            let existing = try ErrorRecord.fetchOne(
                db,
                sql: """
                    SELECT * FROM errors
                    WHERE domain_id = ? AND error_class = ? AND IFNULL(file_id, '') = ?
                    """,
                arguments: [domainId, errorClass.rawValue, fileId ?? ""]
            )
            if var record = existing {
                record.occurrenceCount += 1
                record.lastSeenAt = now
                record.message = message
                try record.update(db)
                return record
            }
            var record = ErrorRecord(
                domainId: domainId,
                errorClass: errorClass,
                fileId: fileId,
                message: message,
                firstSeenAt: now,
                lastSeenAt: now
            )
            try record.insert(db)
            return record
        }
    }

    public func clearError(
        domainId: String,
        errorClass: ErrorClass,
        fileId: String? = nil
    ) throws {
        try store.writeSyncState("clearError") { db in
            try db.execute(
                sql: """
                    DELETE FROM errors
                    WHERE domain_id = ? AND error_class = ? AND IFNULL(file_id, '') = ?
                    """,
                arguments: [domainId, errorClass.rawValue, fileId ?? ""]
            )
        }
    }

    // MARK: - Commands (R13)

    public func acknowledgeCommand(
        id: Int64,
        state: CommandState = .acknowledged,
        acknowledgement: String? = nil
    ) throws {
        try store.writeCommandQueue("acknowledgeCommand") { db in
            try db.execute(
                sql: """
                    UPDATE commands
                    SET state = ?, acknowledged_at = ?, acknowledgement = ?
                    WHERE id = ?
                    """,
                arguments: [state.rawValue, store.clock.now(), acknowledgement, id]
            )
        }
    }
}
