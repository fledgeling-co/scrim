import Foundation
import GRDB

/// The extension-role surface: the sole writer of sync state (R4).
///
/// Several instances of this run at once — a File Provider extension instance is created per
/// domain — so every write here is domain-scoped, and every state transition goes through the
/// one coordinator on `SyncStore`.
public protocol ExtensionStoring: StoreReading {
    func upsertItems(_ items: [Item]) throws
    func deleteItems(domainId: String, fileIds: [String]) throws
    func setLocalState(domainId: String, fileId: String, isMaterialized: Bool, localBytes: Int64) throws
    func upsertAnchor(_ anchor: SyncAnchor) throws
    func invalidateAnchor(domainId: String, scope: String) throws
    @discardableResult func enqueueTransfer(_ transfer: Transfer) throws -> Transfer
    func claimNextTransfer(domainId: String, owner: String) throws -> Transfer?
    /// Claims the non-terminal row belonging to one File Provider item identifier.
    ///
    /// Deliberately **not** `claimNextTransfer` with a filter. The two answer different questions:
    /// that one asks "what work is there", which is the right shape for a drainer, and this one
    /// asks "is there already a row for the callback I am now serving", which is the only shape
    /// that is safe here — the system is the retry engine for `createItem` / `modifyItem`, so a
    /// scanner that started every non-terminal row would be a second driver for a file the
    /// replayed callback is already driving (SCR-0007 clause 22a).
    func claimTransfer(domainId: String, itemIdentifier: String, owner: String) throws -> Transfer?
    func heartbeatTransfer(id: Int64, owner: String) throws
    /// Advances the **server-confirmed** offset, and only that.
    ///
    /// Separate from `recordTransferProgress` because the two figures have different provenance:
    /// progress may count bytes we believe we wrote, while this one may move only from a `Range`
    /// header Drive sent back. Folding them together is how a resume comes to start after bytes
    /// the server never received, which Drive then answers `200` over.
    func advanceConfirmedOffset(
        id: Int64,
        owner: String,
        confirmedOffset: Int64,
        sessionUri: String?,
        sessionUriExpiresAt: Date?
    ) throws
    /// Drops a session URI that has expired (7 days) so the next attempt opens a fresh one.
    func discardSessionUri(id: Int64, owner: String) throws
    @discardableResult
    func pruneCompletedTransfers(domainId: String, completedBefore: Date, cap: Int) throws -> Int
    func recordTransferProgress(
        id: Int64,
        owner: String,
        bytesTransferred: Int64,
        sessionUri: String?,
        sessionUriExpiresAt: Date?
    ) throws
    func finishTransfer(id: Int64, state: TransferState) throws
    /// The terminal write, with the raw Drive rejection where there was one.
    func finishTransfer(
        id: Int64,
        state: TransferState,
        failureStatus: Int?,
        failureReason: String?,
        failureBody: String?
    ) throws
    @discardableResult func reclaimExpiredLeases(leaseTimeout: TimeInterval) throws -> Int
    func addPin(_ pin: Pin, members: [String]) throws
    func removePin(domainId: String, fileId: String) throws
    /// SCR-0019 R6 — the pin, its root membership row and the `pinned` working-set reason, in one
    /// transaction. The signal that publishes the policy change is the engine's, not the store's.
    func applyPinRoot(_ pin: Pin, rootState: PinMembershipState, rootByteSize: Int64?) throws
    /// SCR-0019 R29 — the commitment ends. Local bytes are not touched (D8).
    @discardableResult
    func clearPinRoot(domainId: String, pinRootId: String) throws -> PinClearOutcome
    /// SCR-0019 R15 — members discovered under a root, with their `pinned` reason.
    @discardableResult func addPinMembers(_ members: [PinMembership]) throws -> Int
    /// SCR-0019 R12/R13 — one transition, legality enforced by origin.
    @discardableResult
    func advancePinMembership(
        domainId: String,
        pinRootId: String,
        fileId: String,
        to state: PinMembershipState,
        origin: PinTransitionOrigin,
        byteSize: Int64?
    ) throws -> Bool
    @discardableResult func recordConflict(_ conflict: Conflict) throws -> Conflict
    func resolveConflict(id: Int64, resolution: ConflictResolution) throws
    /// SCR-0017 clauses 17, 18 and 20 — close a record, stamping when.
    ///
    /// Closing removes only the record and the needs-attention state. **No resolution action ever
    /// deletes, trashes or overwrites either file** (clause 18), which is why there is no member
    /// here that takes a "winning side": the store cannot express discarding one.
    func closeConflict(id: Int64, resolution: ConflictResolution, at closedAt: Date) throws
    /// Clause 20 — a **trashed** side marks the record; it never closes it. A trashed file is still
    /// restorable, and a record closed on a trash silently clears the needs-attention state on the
    /// surviving side for a file the user can still bring back.
    func markConflictTrashed(id: Int64, side: ConflictSide, isTrashed: Bool) throws
    /// Clause 17a — the swap step reached, journalled **before** the first rename so a crash
    /// mid-swap is describable rather than merely broken.
    func recordConflictSwapStep(id: Int64, step: ConflictSwapStep?) throws
    /// Clause 20a — the host stamps this when it first renders a closed row, so the row drops on
    /// the next launch after it has been seen at least once.
    func acknowledgeConflictClosure(id: Int64, at acknowledgedAt: Date) throws
    @discardableResult func recordError(
        domainId: String,
        errorClass: ErrorClass,
        fileId: String?,
        message: String
    ) throws -> ErrorRecord
    func clearError(domainId: String, errorClass: ErrorClass, fileId: String?) throws
    @discardableResult func recordRateLimited(
        domainId: String,
        message: String,
        nextAttemptAt: Date
    ) throws -> ErrorRecord
    func acknowledgeCommand(id: Int64, state: CommandState, acknowledgement: String?) throws
    /// The command queue is the one table both roles touch (R13), and this is the extension's
    /// half of writing to it. Added for SCR-0010 R13: Retry Failed Items is invoked in the
    /// extension's own process and must reach the executor SCR-0007 owns, which reads this queue.
    /// Without it a menu handler would have to grow a second retry implementation, and the two
    /// would drift.
    ///
    /// It is *not* a sync-state write and does not weaken R4: `writeCommandQueue` is deliberately
    /// un-role-gated where `writeSyncState` rejects the host, so this adds a caller to an
    /// already-shared table rather than a new capability.
    @discardableResult func enqueue(_ command: Command) throws -> Command
    /// SCR-0002 R22 — the extension's one write to the account table, and it is deliberately not
    /// an upsert.
    ///
    /// The extension is the only process that can learn a refresh token is terminally dead while
    /// the host is not running, and R2 otherwise makes its account store read-only. This is that
    /// one transition and nothing else: three columns, set only in the latching direction, so it
    /// cannot touch identity and cannot un-latch. Clearing is the host's, through
    /// `clearNeedsReauthorization`.
    func latchAccountNeedsReauthorization(accountId: String, at: Date) throws
    @discardableResult func applyEnumerationDelta(_ delta: EnumerationDelta) throws -> Int64
    func addWorkingSetReason(domainId: String, fileId: String, reason: WorkingSetReason) throws
    func removeWorkingSetReason(domainId: String, fileId: String, reason: WorkingSetReason) throws
    func setPollInterval(domainId: String, seconds: Int) throws
    func recordEnumerationProgress(
        domainId: String,
        addingRecords: Int64,
        addingContainersKnown: Int64,
        addingContainersEnumerated: Int64,
        lastPageSize: Int?
    ) throws
    func persistChangeLogToken(domainId: String, scope: String, cursor: String) throws
    @discardableResult func discardChangeLogToken(domainId: String, scope: String) throws -> Int64
    func upsertPageCursor(_ cursor: PageCursorRecord) throws
    /// R23 — extended attributes and Finder tags, keyed by Drive `fileId`. An empty value is a
    /// legal attribute; a *removed* attribute is one absent from `attributes` for a key that was
    /// written before, which this replaces wholesale rather than merging.
    func setItemAttributes(domainId: String, fileId: String, attributes: [String: Data]) throws
    func incrementCounter(domainId: String, key: CounterKey, by amount: Int64) throws
    @discardableResult func insertItemsIfAbsent(_ items: [Item]) throws -> Int
    /// SCR-0011 clause 16 — replaces the domain's whole export matrix in one transaction.
    ///
    /// **A replace, not a merge.** `about.get` answers with the complete matrix, so a target
    /// Google has withdrawn has to disappear; merging would leave Export Copy offering a format
    /// that now fails at the end of the operation, after the export has been paid for.
    ///
    /// It is an extension-role write even though clause 16 says the host makes the call. The role
    /// discipline (SCR-0001 R4) is the shipped invariant and it wins: sync state is written by the
    /// extension, `writeSyncState` enforces it at runtime, and nothing observable in the clause
    /// depends on which process issued the HTTP request.
    func replaceExportFormats(domainId: String, formats: [String: [String]]) throws
    /// SCR-0011 clause 22 — one resolution, written after a `files.get`.
    func upsertShortcutResolution(_ resolution: ShortcutResolution) throws
    /// Clause 22's first two invalidation triggers: a `changes.list` delta naming the shortcut, or
    /// naming its target. Both are expressed as a delete, so the next enumeration re-resolves.
    @discardableResult
    func invalidateShortcutResolutions(domainId: String, fileIds: [String]) throws -> Int
}

/// One committed delta batch, in the shape the store can apply in a single transaction.
///
/// It exists so that the token advance, the row changes, the working-set changes and the journal
/// entry all land together or not at all. Splitting them is the bug this type prevents: a token
/// persisted without its rows re-reads as "already applied" and loses the changes permanently.
public struct EnumerationDelta: Sendable, Equatable {
    public var domainId: String
    /// Items to insert or update. A trashed item is here, not in `deletions`: trashing is a
    /// re-parent to the trash container, not a removal (`NSFileProviderItem.h`).
    public var upserts: [Item]
    /// `fileId`s Drive reports as permanently removed or no longer accessible.
    public var deletions: [String]
    /// Working-set reasons this batch grants and clears. SCR-0005 writes only `materialized`;
    /// the removal is of one reason, never of the membership row set, so an item that is also
    /// pinned stays in the set.
    public var workingSetAdditions: [String]
    public var workingSetRemovals: [String]
    /// The change log this batch read, and the token to persist for it. Both nil for a batch that
    /// came from somewhere other than `changes.list` (initial enumeration, say).
    public var anchorScope: String?
    public var anchorCursor: String?
    /// Whether this batch belongs in the change journal and advances the anchor generation.
    ///
    /// **False for rows an enumeration discovered**, which is not a change anybody is behind on:
    /// the enumerator handed those items to the system itself, through `didEnumerate`. Journaling
    /// them would double the write volume of a first sync — 100,000 extra rows and the WAL growth
    /// that comes with them — and would hand the system a fresh sync anchor for every page of a
    /// crawl it was already watching.
    public var recordsJournalEntries: Bool

    public init(
        domainId: String,
        upserts: [Item] = [],
        deletions: [String] = [],
        workingSetAdditions: [String] = [],
        workingSetRemovals: [String] = [],
        anchorScope: String? = nil,
        anchorCursor: String? = nil,
        recordsJournalEntries: Bool = true
    ) {
        self.domainId = domainId
        self.upserts = upserts
        self.deletions = deletions
        self.workingSetAdditions = workingSetAdditions
        self.workingSetRemovals = workingSetRemovals
        self.anchorScope = anchorScope
        self.anchorCursor = anchorCursor
        self.recordsJournalEntries = recordsJournalEntries
    }

    public var isEmpty: Bool {
        upserts.isEmpty && deletions.isEmpty && workingSetAdditions.isEmpty
            && workingSetRemovals.isEmpty
    }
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

    /// Drive's `fileId` is unique per *resource*, not per account, so two accounts that both see one
    /// Shared Drive hold rows with the same `file_id` under different `domain_id`s. Every write here
    /// is therefore keyed on the composite primary key. An earlier form took `fileIds` alone and
    /// passed them to `Item.deleteAll(db, keys:)` as single-column keys against a composite key —
    /// which is a cross-domain delete, and the shape the `(domain_id, file_id)` migration exists to
    /// make unrepresentable.
    public func deleteItems(domainId: String, fileIds: [String]) throws {
        guard !fileIds.isEmpty else { return }
        try store.writeSyncState("deleteItems") { db in
            _ = try Item.deleteAll(
                db,
                keys: fileIds.map { ["domain_id": domainId, "file_id": $0] }
            )
        }
    }

    /// Updates the columns that cache what macOS owns (R5). Reconciliation, not truth.
    ///
    /// SCR-0016 v8 — `last_materialized_at` is stamped on the transition *into* materialized and
    /// left alone otherwise, so it records when the bytes arrived rather than when we last looked.
    /// It is the fallback the LRU order falls through to for an item nobody has opened since.
    public func setLocalState(
        domainId: String,
        fileId: String,
        isMaterialized: Bool,
        localBytes: Int64
    ) throws {
        try store.writeSyncState("setLocalState") { db in
            let now = store.clock.now()
            try db.execute(
                sql: """
                    UPDATE items
                    SET is_materialized = ?, local_bytes = ?, updated_at = ?,
                        last_materialized_at = CASE
                            WHEN ? = 1 AND is_materialized = 0 THEN ?
                            ELSE last_materialized_at
                        END
                    WHERE domain_id = ? AND file_id = ?
                    """,
                arguments: [isMaterialized, localBytes, now, isMaterialized, now, domainId, fileId]
            )
        }
    }

    /// SCR-0012 R3 — the three thumbnail columns, written on their own.
    ///
    /// Narrow rather than a read-modify-write through `upsertItems` for the reason `setLocalState`
    /// is: the host and the extension are separate processes, and a full-row round trip here would
    /// carry whatever `is_materialized` and `local_bytes` were when the row was read back over
    /// whatever they became meanwhile.
    public func setThumbnailMetadata(
        domainId: String,
        fileId: String,
        thumbnailLink: String?,
        thumbnailVersion: String?,
        hasThumbnail: Bool
    ) throws {
        try store.writeSyncState("setThumbnailMetadata") { db in
            try db.execute(
                sql: """
                    UPDATE items
                    SET thumbnail_link = ?, thumbnail_version = ?, has_thumbnail = ?, updated_at = ?
                    WHERE domain_id = ? AND file_id = ?
                    """,
                arguments: [
                    thumbnailLink, thumbnailVersion, hasThumbnail, store.clock.now(),
                    domainId, fileId,
                ]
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

    /// Clause 22a's claim: attach to the row this item already has, or find none.
    ///
    /// Non-terminal rows only, and the empty identifier is never a match — a legacy row carried
    /// forward by the v2 migration has no identity and must not be claimable by a callback.
    public func claimTransfer(
        domainId: String,
        itemIdentifier: String,
        owner: String
    ) throws -> Transfer? {
        guard !itemIdentifier.isEmpty else { return nil }
        let now = store.clock.now()
        // A literal list of module constants, exactly as the partial index in `Migrations` builds
        // it — the values are this enum's own raw strings and never caller input.
        let states = TransferState.nonTerminal
            .map { "'\($0.rawValue)'" }
            .joined(separator: ", ")
        return try store.writeSyncState("claimTransfer") { db in
            guard
                var transfer = try Transfer.fetchOne(
                    db,
                    sql: """
                        SELECT * FROM transfers
                        WHERE domain_id = ? AND item_identifier = ?
                          AND state IN (\(states))
                        ORDER BY id
                        LIMIT 1
                        """,
                    arguments: [domainId, itemIdentifier]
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

    public func advanceConfirmedOffset(
        id: Int64,
        owner: String,
        confirmedOffset: Int64,
        sessionUri: String? = nil,
        sessionUriExpiresAt: Date? = nil
    ) throws {
        try store.writeSyncState("advanceConfirmedOffset") { db in
            let changes = try updateLeased(db, id: id, owner: owner) { transfer in
                // Monotone. A server that answers with a *shorter* range than one already
                // confirmed is reporting less than it previously did, and rewinding on it would
                // re-send bytes Drive has; the resume probe's own answer decides restarts, not
                // this write.
                transfer.confirmedOffset = max(transfer.confirmedOffset, confirmedOffset)
                transfer.bytesTransferred = transfer.confirmedOffset
                transfer.leaseHeartbeatAt = store.clock.now()
                if let sessionUri { transfer.sessionUri = sessionUri }
                if let sessionUriExpiresAt { transfer.sessionUriExpiresAt = sessionUriExpiresAt }
            }
            guard changes else { throw StoreError.leaseNotHeld(id: id, owner: owner) }
        }
    }

    public func discardSessionUri(id: Int64, owner: String) throws {
        try store.writeSyncState("discardSessionUri") { db in
            let changes = try updateLeased(db, id: id, owner: owner) { transfer in
                transfer.sessionUri = nil
                transfer.sessionUriExpiresAt = nil
                // The session is gone, so nothing the server confirmed against it survives.
                transfer.confirmedOffset = 0
                transfer.bytesTransferred = 0
                transfer.leaseHeartbeatAt = store.clock.now()
            }
            guard changes else { throw StoreError.leaseNotHeld(id: id, owner: owner) }
        }
    }

    /// Retention (SCR-0007's Decisions): `completed` rows go at local midnight, with a hard cap so
    /// a busy day cannot grow the table without bound. `failed` and `cancelled` rows stay until
    /// the user acts on them — those are the ones carrying information.
    @discardableResult
    public func pruneCompletedTransfers(
        domainId: String,
        completedBefore: Date,
        cap: Int
    ) throws -> Int {
        try store.writeSyncState("pruneCompletedTransfers") { db in
            try db.execute(
                sql: """
                    DELETE FROM transfers
                    WHERE domain_id = ? AND state = ?
                      AND completed_at IS NOT NULL AND completed_at < ?
                    """,
                arguments: [domainId, TransferState.completed.rawValue, completedBefore]
            )
            var removed = db.changesCount
            try db.execute(
                sql: """
                    DELETE FROM transfers
                    WHERE id IN (
                        SELECT id FROM transfers
                        WHERE domain_id = ? AND state = ?
                        ORDER BY completed_at DESC, id DESC
                        LIMIT -1 OFFSET ?
                    )
                    """,
                arguments: [domainId, TransferState.completed.rawValue, max(0, cap)]
            )
            removed += db.changesCount
            return removed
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
        try finishTransfer(
            id: id,
            state: state,
            failureStatus: nil,
            failureReason: nil,
            failureBody: nil
        )
    }

    public func finishTransfer(
        id: Int64,
        state: TransferState,
        failureStatus: Int?,
        failureReason: String?,
        failureBody: String?
    ) throws {
        try store.writeSyncState("finishTransfer") { db in
            guard var transfer = try Transfer.fetchOne(db, key: id) else {
                throw StoreError.transferNotFound(id: id)
            }
            // `cancelled` is absorbing: once a person has cancelled a transfer, no later terminal
            // write moves the row off it. Two writers race for every cancellation and the losing
            // one is not an error — cancelling the task makes its own `work()` return, and that
            // return is a *failure* as far as the upload path can tell, so without this guard a
            // user's cancel is recorded as "Upload failed". The row is the only place the
            // distinction survives; `OnceCompletion` already makes the completion exactly-once,
            // but nothing gave the row the same guarantee.
            //
            // Not an error to swallow, and not one to throw either: the losing write is normal
            // operation on the cancel path, so throwing would make every cancellation log a
            // failure it caused itself. A repeat `cancelled` write is allowed through as a no-op
            // so the path stays idempotent.
            guard transfer.state != .cancelled || state == .cancelled else { return }
            transfer.state = state
            transfer.leaseOwner = nil
            transfer.leaseHeartbeatAt = nil
            transfer.completedAt = state == .completed ? store.clock.now() : nil
            if let failureStatus { transfer.failureStatus = failureStatus }
            if let failureReason { transfer.failureReason = failureReason }
            if let failureBody { transfer.failureBody = failureBody }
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

    public func closeConflict(
        id: Int64,
        resolution: ConflictResolution,
        at closedAt: Date
    ) throws {
        try store.writeSyncState("closeConflict") { db in
            try db.execute(
                sql: "UPDATE conflicts SET resolution = ?, closed_at = ? WHERE id = ?",
                arguments: [resolution.rawValue, closedAt, id]
            )
        }
    }

    public func markConflictTrashed(id: Int64, side: ConflictSide, isTrashed: Bool) throws {
        // The column name comes from the enum, never from a caller: it is interpolated into the
        // statement and a caller-supplied string here would be an injection point.
        let column = side.trashedColumn
        try store.writeSyncState("markConflictTrashed") { db in
            try db.execute(
                sql: "UPDATE conflicts SET \(column) = ? WHERE id = ?",
                arguments: [isTrashed, id]
            )
        }
    }

    public func recordConflictSwapStep(id: Int64, step: ConflictSwapStep?) throws {
        try store.writeSyncState("recordConflictSwapStep") { db in
            try db.execute(
                sql: "UPDATE conflicts SET swap_step = ? WHERE id = ?",
                arguments: [step?.rawValue, id]
            )
        }
    }

    public func acknowledgeConflictClosure(id: Int64, at acknowledgedAt: Date) throws {
        try store.writeSyncState("acknowledgeConflictClosure") { db in
            try db.execute(
                sql: "UPDATE conflicts SET closure_acknowledged_at = ? WHERE id = ?",
                arguments: [acknowledgedAt, id]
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

    /// SCR-0010 R13 — the extension's half of the command queue.
    ///
    /// Deliberately identical in body to `HostStore.enqueue`: the row is a record of intent
    /// whichever process wrote it, and a second shape for the extension's rows would mean the
    /// executor had two things to recognise. `writeCommandQueue` gates neither role, which is
    /// what makes this legal without touching R4's sync-state rule.
    @discardableResult
    public func latchAccountNeedsReauthorization(accountId: String, at endedAt: Date) throws {
        // `writeAccountRecords` rather than `writeSyncState`: this is the account table, and the
        // point of the narrow signature is that the extension reaches it for exactly one
        // transition. `connection_ended_at` uses COALESCE so a repeat latch keeps the first time
        // the connection actually ended rather than sliding forward on every failed refresh.
        try store.writeAccountRecords("latchAccountNeedsReauthorization") { db in
            try db.execute(
                sql: """
                    UPDATE accounts
                    SET connection_state = ?,
                        last_error_class = ?,
                        connection_ended_at = COALESCE(connection_ended_at, ?)
                    WHERE account_id = ?
                    """,
                arguments: [
                    AccountRecordRow.needsReauthorizationState,
                    AccountRecordRow.terminalErrorClass, endedAt, accountId,
                ]
            )
        }
    }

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

    // MARK: - Enumeration (SCR-0005)

    /// Clause 24 — while backing off, the extension records a rate-limited state and the time it
    /// will next try, and **reports no error** to the system or the user. `rateLimited` is not a
    /// fault (`ErrorClass.isFault` is false for it): during a large first sync this is the system
    /// working correctly, and presenting it as a failure generates support load for nothing.
    @discardableResult
    public func recordRateLimited(
        domainId: String,
        message: String,
        nextAttemptAt: Date
    ) throws -> ErrorRecord {
        let now = store.clock.now()
        return try store.writeSyncState("recordRateLimited") { db in
            let existing = try ErrorRecord.fetchOne(
                db,
                sql: """
                    SELECT * FROM errors
                    WHERE domain_id = ? AND error_class = ? AND IFNULL(file_id, '') = ''
                    """,
                arguments: [domainId, ErrorClass.rateLimited.rawValue]
            )
            if var record = existing {
                record.occurrenceCount += 1
                record.lastSeenAt = now
                record.message = message
                record.nextAttemptAt = nextAttemptAt
                try record.update(db)
                return record
            }
            var record = ErrorRecord(
                domainId: domainId,
                errorClass: .rateLimited,
                message: message,
                firstSeenAt: now,
                lastSeenAt: now,
                nextAttemptAt: nextAttemptAt
            )
            try record.insert(db)
            return record
        }
    }

    /// One delta batch, applied atomically, returning the generation it produced.
    ///
    /// **Everything in here has to commit together.** The change-log token, the item rows, the
    /// working-set changes and the journal entries are one fact: "the store is now caught up to
    /// this token". A token written without its rows re-reads on the next tick as work already
    /// done, and the changes it covered are lost with no error anywhere — the failure mode this
    /// method's shape exists to make unrepresentable.
    ///
    /// The journal entry for a deletion is written *before* the row goes, because it needs the
    /// parent and the working-set membership the row is about to stop carrying.
    @discardableResult
    public func applyEnumerationDelta(_ delta: EnumerationDelta) throws -> Int64 {
        let now = store.clock.now()
        return try store.writeSyncState("applyEnumerationDelta") { db in
            let status =
                try SyncStatus.fetchOne(
                    db,
                    sql: "SELECT * FROM sync_status WHERE domain_id = ?",
                    arguments: [delta.domainId]
                ) ?? SyncStatus(domainId: delta.domainId, updatedAt: now)
            let generation =
                delta.recordsJournalEntries ? status.anchorGeneration + 1 : status.anchorGeneration

            for fileId in delta.workingSetAdditions {
                try WorkingSetMembership(
                    domainId: delta.domainId,
                    fileId: fileId,
                    reason: .materialized,
                    addedAt: now
                ).upsert(db)
            }
            for fileId in delta.workingSetRemovals {
                // One reason, never the row set: an item that is also pinned stays a member.
                try db.execute(
                    sql: """
                        DELETE FROM working_set_membership
                        WHERE domain_id = ? AND file_id = ? AND reason = ?
                        """,
                    arguments: [delta.domainId, fileId, WorkingSetReason.materialized.rawValue]
                )
            }

            for item in delta.upserts {
                var record = item
                record.updatedAt = now
                try record.upsert(db)
                if delta.recordsJournalEntries {
                    try Self.journal(
                        db,
                        domainId: delta.domainId,
                        generation: generation,
                        fileId: item.fileId,
                        driveId: item.driveId,
                        parentId: item.parentId,
                        kind: .update,
                        now: now
                    )
                }
            }

            for fileId in delta.deletions {
                let existing = try Item.fetchOne(
                    db,
                    key: ["domain_id": delta.domainId, "file_id": fileId]
                )
                if delta.recordsJournalEntries {
                    try Self.journal(
                        db,
                        domainId: delta.domainId,
                        generation: generation,
                        fileId: fileId,
                        driveId: existing?.driveId,
                        parentId: existing?.parentId,
                        kind: .delete,
                        now: now
                    )
                }
                try db.execute(
                    sql: "DELETE FROM items WHERE domain_id = ? AND file_id = ?",
                    arguments: [delta.domainId, fileId]
                )
                try db.execute(
                    sql: "DELETE FROM working_set_membership WHERE domain_id = ? AND file_id = ?",
                    arguments: [delta.domainId, fileId]
                )
            }

            if let scope = delta.anchorScope, let cursor = delta.anchorCursor {
                try SyncAnchor(
                    domainId: delta.domainId,
                    scope: scope,
                    anchorCursor: cursor,
                    obtainedAt: now,
                    isValid: true
                ).upsert(db)
            }

            // Retention: an anchor pointing before this boundary can no longer be answered and is
            // honestly expired. The window is generous because `syncAnchorExpired` makes the
            // system drop its whole cache and re-enumerate from nil.
            let oldestRetained = max(
                0,
                generation - Int64(StoreTuning.changeJournalRetainedGenerations)
            )
            if oldestRetained > status.oldestRetainedGeneration {
                try db.execute(
                    sql: "DELETE FROM change_journal WHERE domain_id = ? AND generation <= ?",
                    arguments: [delta.domainId, oldestRetained]
                )
            }

            var updated = status
            updated.anchorGeneration = generation
            updated.oldestRetainedGeneration = max(status.oldestRetainedGeneration, oldestRetained)
            updated.updatedAt = now
            try updated.upsert(db)
            return generation
        }
    }

    private static func journal(
        _ db: Database,
        domainId: String,
        generation: Int64,
        fileId: String,
        driveId: String?,
        parentId: String?,
        kind: ChangeKind,
        now: Date
    ) throws {
        let isMember =
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM working_set_membership
                    WHERE domain_id = ? AND file_id = ?
                    """,
                arguments: [domainId, fileId]
            ) ?? 0
        var entry = ChangeJournalEntry(
            domainId: domainId,
            generation: generation,
            fileId: fileId,
            driveId: driveId,
            parentId: parentId,
            kind: kind,
            inWorkingSet: isMember > 0,
            recordedAt: now
        )
        try entry.insert(db)
    }

    /// Grants one reason. Idempotent — the same reason granted twice is one row.
    public func addWorkingSetReason(
        domainId: String,
        fileId: String,
        reason: WorkingSetReason
    ) throws {
        try store.writeSyncState("addWorkingSetReason") { db in
            try WorkingSetMembership(
                domainId: domainId,
                fileId: fileId,
                reason: reason,
                addedAt: store.clock.now()
            ).upsert(db)
        }
    }

    /// Clears **one** reason. The item leaves the working set only when no reason remains, which
    /// is the whole point of the reason column (clause 20).
    public func removeWorkingSetReason(
        domainId: String,
        fileId: String,
        reason: WorkingSetReason
    ) throws {
        try store.writeSyncState("removeWorkingSetReason") { db in
            try db.execute(
                sql: """
                    DELETE FROM working_set_membership
                    WHERE domain_id = ? AND file_id = ? AND reason = ?
                    """,
                arguments: [domainId, fileId, reason.rawValue]
            )
        }
    }

    /// The poll interval (clause 22).
    ///
    /// It is an extension-role write because there is no host-role settings write path in this
    /// release: `HostStoring` declares `enqueue` and `purgeDomain` and nothing else, and AC9 holds
    /// it there deliberately. When the settings surface ships it routes through the command queue
    /// (R13) or adds its own host path; the half this feature owns is that the loop **re-reads**
    /// this row every tick, so a change applies without a restart.
    public func setPollInterval(domainId: String, seconds: Int) throws {
        try store.writeSyncState("setPollInterval") { db in
            try SyncSettings(
                domainId: domainId,
                pollIntervalSeconds: seconds,
                updatedAt: store.clock.now()
            ).upsert(db)
        }
    }

    /// Clause 26/27 — counts as plain integers, plus the derived estimate and the flag saying it
    /// is one. Nothing here is formatted; SCR-0008/SCR-0009 render these rows.
    ///
    /// The arguments are **increments**, not totals, and the arithmetic happens inside the
    /// transaction. Several enumerators run concurrently in one extension process; a
    /// read-then-write of a total would lose one of their contributions whenever two overlapped,
    /// and the first-sync counter would silently run low.
    public func recordEnumerationProgress(
        domainId: String,
        addingRecords: Int64,
        addingContainersKnown: Int64,
        addingContainersEnumerated: Int64,
        lastPageSize: Int?
    ) throws {
        let now = store.clock.now()
        try store.writeSyncState("recordEnumerationProgress") { db in
            let existing =
                try SyncStatus.fetchOne(
                    db,
                    sql: "SELECT * FROM sync_status WHERE domain_id = ?",
                    arguments: [domainId]
                ) ?? SyncStatus(domainId: domainId, updatedAt: now)
            var updated = existing
            updated.enumeratedCount = max(0, existing.enumeratedCount + addingRecords)
            updated.containersKnown = max(0, existing.containersKnown + addingContainersKnown)
            updated.containersEnumerated = max(
                0,
                existing.containersEnumerated + addingContainersEnumerated
            )
            updated.estimatedTotal = FirstSyncEstimate.total(
                recordsEnumerated: updated.enumeratedCount,
                containersKnown: updated.containersKnown,
                containersEnumerated: updated.containersEnumerated
            )
            updated.totalIsEstimate = true
            if let lastPageSize { updated.lastPageSize = lastPageSize }
            updated.updatedAt = now
            try updated.upsert(db)
        }
    }

    /// Clause 13 — a change log's token, persisted on its own and **without** advancing the
    /// generation. First run obtains one per log and persists it before any enumeration result is
    /// reported; bumping the anchor generation for a token that carried no changes would hand the
    /// system a new anchor for an empty batch.
    public func persistChangeLogToken(domainId: String, scope: String, cursor: String) throws {
        try store.writeSyncState("persistChangeLogToken") { db in
            try SyncAnchor(
                domainId: domainId,
                scope: scope,
                anchorCursor: cursor,
                obtainedAt: store.clock.now(),
                isValid: true
            ).upsert(db)
        }
    }

    /// Clause 17 — Drive rejected this log's token. The row goes, and every anchor handed out
    /// before now becomes unanswerable, which is what makes the next `enumerateChanges` report
    /// `syncAnchorExpired`.
    ///
    /// This is expensive on purpose: the system responds by dropping all of its
    /// own cached data and re-enumerating from nil. It must therefore fire only on a genuine
    /// rejection — a `400`/`404` whose body names the page token — and never on a transient fault.
    @discardableResult
    public func discardChangeLogToken(domainId: String, scope: String) throws -> Int64 {
        let now = store.clock.now()
        return try store.writeSyncState("discardChangeLogToken") { db in
            try db.execute(
                sql: "DELETE FROM sync_anchors WHERE domain_id = ? AND scope = ?",
                arguments: [domainId, scope]
            )
            let status =
                try SyncStatus.fetchOne(
                    db,
                    sql: "SELECT * FROM sync_status WHERE domain_id = ?",
                    arguments: [domainId]
                ) ?? SyncStatus(domainId: domainId, updatedAt: now)
            var updated = status
            updated.anchorGeneration = status.anchorGeneration + 1
            // Every anchor at or below the previous generation is now strictly below this
            // boundary, so the uniform expiry rule (`anchor.generation < oldestRetained`) covers
            // a rejected token and a pruned journal with one comparison.
            updated.oldestRetainedGeneration = updated.anchorGeneration
            updated.updatedAt = now
            try updated.upsert(db)
            try db.execute(
                sql: "DELETE FROM change_journal WHERE domain_id = ?",
                arguments: [domainId]
            )
            return updated.anchorGeneration
        }
    }

    public func upsertPageCursor(_ cursor: PageCursorRecord) throws {
        try store.writeSyncState("upsertPageCursor") { db in
            var record = cursor
            record.createdAt = store.clock.now()
            try record.upsert(db)
        }
    }

    public func setItemAttributes(
        domainId: String,
        fileId: String,
        attributes: [String: Data]
    ) throws {
        let now = store.clock.now()
        try store.writeSyncState("setItemAttributes") { db in
            for (key, value) in attributes.sorted(by: { $0.key < $1.key }) {
                try ItemAttribute(
                    domainId: domainId,
                    fileId: fileId,
                    attributeKey: key,
                    attributeValue: value,
                    updatedAt: now
                ).upsert(db)
            }
        }
    }

    /// SCR-0013 R21/R25 — add to a counter, atomically.
    ///
    /// The addition happens inside SQLite rather than in Swift: the host and the extension are
    /// separate processes and a read-modify-write here would lose one side's increment whenever
    /// they interleaved. There is no setter, so a counter cannot be quietly reset by a call site.
    public func incrementCounter(domainId: String, key: CounterKey, by amount: Int64 = 1) throws {
        let now = store.clock.now()
        try store.writeSyncState("incrementCounter") { db in
            try db.execute(
                sql: """
                    INSERT INTO counters (domain_id, key, value, updated_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(domain_id, key)
                    DO UPDATE SET value = value + excluded.value, updated_at = excluded.updated_at
                    """,
                arguments: [domainId, key.rawValue, amount, now]
            )
        }
    }

    /// SCR-0013 R16 — insert rows that are not already there, and leave the ones that are.
    ///
    /// **The conflict clause is what makes it insert-if-absent, rather than a read followed by a
    /// write.** A caller that checks `item(for:)` and then upserts has a window between the two, and
    /// an enumeration committing a row inside that window loses it — specifically it loses the
    /// disambiguated name (SCR-0005 clause 6), because a search result set is not a sibling set and
    /// the search writer can only supply the raw one. `DO NOTHING` closes the window inside SQLite,
    /// where the two processes are already serialised.
    ///
    /// Nothing else about this is an enumeration delta: no journal entry (the system is being handed
    /// the item by the search enumerator in the same breath), no working-set change, no anchor
    /// generation. Returns how many rows were actually written.
    @discardableResult
    public func insertItemsIfAbsent(_ items: [Item]) throws -> Int {
        guard !items.isEmpty else { return 0 }
        let now = store.clock.now()
        return try store.writeSyncState("insertItemsIfAbsent") { db in
            var inserted = 0
            for item in items {
                var record = item
                record.updatedAt = now
                try record.insert(db, onConflict: .ignore)
                inserted += db.changesCount
            }
            return inserted
        }
    }

    // MARK: - SCR-0011 — Workspace documents

    public func replaceExportFormats(domainId: String, formats: [String: [String]]) throws {
        try store.writeSyncState("replaceExportFormats") { db in
            let now = store.clock.now()
            try db.execute(
                sql: "DELETE FROM export_formats WHERE domain_id = ?",
                arguments: [domainId]
            )
            // Sorted so the rows land in a deterministic order — the read that rebuilds the
            // matrix orders by the same columns, and a diff of two stores should be a diff of
            // their contents rather than of their insertion history.
            for sourceMimeType in formats.keys.sorted() {
                for exportMimeType in (formats[sourceMimeType] ?? []).sorted() {
                    try ExportFormatRow(
                        domainId: domainId,
                        sourceMimeType: sourceMimeType,
                        exportMimeType: exportMimeType,
                        readAt: now
                    )
                    .upsert(db)
                }
            }
        }
    }

    /// **`resolvedAt` is written exactly as the caller set it**, unlike every other timestamp in
    /// this file. It is not a bookkeeping stamp: it is the input to the 24-hour freshness rule the
    /// resolver reads, so stamping it with the store's clock would compare two different clocks
    /// and make the cache either permanently stale or permanently fresh depending on which was
    /// ahead. The resolver owns the time it resolved at.
    public func upsertShortcutResolution(_ resolution: ShortcutResolution) throws {
        try store.writeSyncState("upsertShortcutResolution") { db in
            try resolution.upsert(db)
        }
    }

    /// A delta naming either the shortcut **or** its target invalidates the row, which is why the
    /// match is on both columns. Dropping the target half would leave a shortcut pointing at a
    /// document whose type changed showing the old class for up to 24 hours.
    @discardableResult
    public func invalidateShortcutResolutions(domainId: String, fileIds: [String]) throws -> Int {
        guard !fileIds.isEmpty else { return 0 }
        return try store.writeSyncState("invalidateShortcutResolutions") { db in
            var deleted = 0
            for chunk in Paging.chunked(fileIds) {
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                try db.execute(
                    sql: """
                        DELETE FROM shortcut_resolutions
                        WHERE domain_id = ?
                          AND (shortcut_file_id IN (\(placeholders))
                               OR target_file_id IN (\(placeholders)))
                        """,
                    arguments: StatementArguments([domainId] + chunk + chunk)
                )
                deleted += db.changesCount
            }
            return deleted
        }
    }
}

/// Clause 26's estimate, in one place so the derivation is inspectable rather than inlined.
///
/// No Drive endpoint returns a total item count (A6), so the estimate is the running count
/// divided by the fraction of known containers already enumerated. It is written alongside a flag
/// marking it an estimate, which is what lets the surface say "about".
public enum FirstSyncEstimate {
    public static func total(
        recordsEnumerated: Int64,
        containersKnown: Int64,
        containersEnumerated: Int64
    ) -> Int64? {
        // Nothing enumerated yet: an estimate from a zero denominator would be an invented
        // number, and a null is the honest answer the surface can render as "counting…".
        guard containersEnumerated > 0, containersKnown > 0 else { return nil }
        guard containersEnumerated < containersKnown else { return recordsEnumerated }
        let fraction = Double(containersEnumerated) / Double(containersKnown)
        return Int64((Double(recordsEnumerated) / fraction).rounded())
    }
}
