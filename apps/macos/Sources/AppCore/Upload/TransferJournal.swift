import Foundation
import SyncStore

/// The queue row's whole life, in one place (R8, R9, R10, clause 21a, clause 22a).
///
/// **The row is bookkeeping a callback attaches to, never work a scheduler claims.** That runs
/// against the grain of the rest of this store — SCR-0001 shipped `claimNextTransfer`, a pull-based
/// drainer, which is the right shape for downloads and the wrong one here. The header is explicit
/// that the system is already the retry engine: a missing completion, "including crashes of the
/// extension process, will be considered to be transient and will cause the creation to be
/// retried", and the template identifier is "guaranteed to stay the same for a given item in case
/// the creation is replayed after a crash". So after a kill there is already exactly one driver for
/// the file — the replayed callback — and a relaunch scanner that started every non-terminal row
/// would be a second one.
public struct TransferJournal: @unchecked Sendable {
    public enum JournalError: Error, Equatable {
        /// An upload row with no item identifier cannot be replayed onto, so committing one would
        /// silently give up the protection clause 21a exists for.
        case missingItemIdentifier
        case rowHasNoIdentity
    }

    /// What a claim found, which is the whole of clause 12's replay resolution.
    public enum Attachment: Sendable, Equatable {
        /// This item has already completed. The Drive `fileId` is on the row; no request is
        /// issued and no bytes move.
        case alreadyCompleted(fileId: String, row: Transfer)
        /// A non-terminal row exists and is now leased to us. Its `idempotency_key` is the Drive
        /// id a replayed `files.create` re-sends.
        case resumed(Transfer)
        /// Nothing for this item yet.
        case none
    }

    public let domainId: String
    public let owner: String
    private let store: ExtensionStoring
    private let clock: DateProviding

    public init(
        domainId: String,
        owner: String,
        store: ExtensionStoring,
        clock: DateProviding = SystemClock()
    ) {
        self.domainId = domainId
        self.owner = owner
        self.store = store
        self.clock = clock
    }

    // MARK: - Attach

    /// Clause 12 and clause 22a together: has this item been done, is it part-done, or is it new?
    ///
    /// A completed row is read **without** claiming anything — there is nothing to lease, and the
    /// answer is already on the row.
    public func attach(itemIdentifier: String) throws -> Attachment {
        guard !itemIdentifier.isEmpty else { throw JournalError.missingItemIdentifier }
        if let completed = try completedRow(itemIdentifier: itemIdentifier) {
            return .alreadyCompleted(fileId: completed.fileId, row: completed)
        }
        if let claimed = try store.claimTransfer(
            domainId: domainId,
            itemIdentifier: itemIdentifier,
            owner: owner
        ) {
            return .resumed(claimed)
        }
        return .none
    }

    /// The completed row for one item, if there is one. Read through the paging API rather than a
    /// bespoke query so this stays inside `StoreReading`'s contract.
    func completedRow(itemIdentifier: String) throws -> Transfer? {
        try row(itemIdentifier: itemIdentifier, states: [.completed])
    }

    /// The live row for one item, **without** claiming it. Cancellation needs to reach a row it
    /// already owns, and taking a second lease to do so would bump the attempt count for a
    /// transfer that is ending rather than retrying.
    public func nonTerminalRow(itemIdentifier: String) throws -> Transfer? {
        try row(itemIdentifier: itemIdentifier, states: TransferState.nonTerminal)
    }

    private func row(itemIdentifier: String, states: [TransferState]) throws -> Transfer? {
        var after: Int64?
        while true {
            let page = try store.transferPage(
                domainId: domainId,
                states: states,
                after: after,
                limit: 200
            )
            if page.isEmpty { return nil }
            if let match = page.first(where: { $0.itemIdentifier == itemIdentifier }) {
                return match
            }
            after = page.last?.id
            if after == nil { return nil }
        }
    }

    // MARK: - Commit

    /// R8 — **before the first byte of any content transfer is sent**, and before a metadata-only
    /// request is issued, the row exists and is readable from the shared store.
    ///
    /// The row is committed already leased to us: it is created by the callback that is about to
    /// drive it, so a separate claim would be a round trip to reach a state we are already in.
    @discardableResult
    public func commit(
        itemIdentifier: String,
        fileId: String,
        operation: TransferOperation,
        requestedVersion: String,
        totalBytes: Int64?,
        clonePath: String?,
        idempotencyKey: String?
    ) throws -> Transfer {
        guard !itemIdentifier.isEmpty else { throw JournalError.missingItemIdentifier }
        let now = clock.now()
        return try store.enqueueTransfer(
            Transfer(
                domainId: domainId,
                fileId: fileId,
                itemIdentifier: itemIdentifier,
                direction: .upload,
                operation: operation,
                requestedVersion: requestedVersion,
                totalBytes: totalBytes,
                clonePath: clonePath,
                idempotencyKey: idempotencyKey,
                attemptCount: 1,
                state: .inFlight,
                leaseOwner: owner,
                leaseHeartbeatAt: now,
                createdAt: now
            )
        )
    }

    // MARK: - Progress

    /// The offset moves **only** from a server-reported `Range`. There is deliberately no member
    /// here that takes "bytes we wrote": the whole failure this guards is an upload that resumes
    /// past bytes Drive never received, which Drive then answers `200` over with no local signal.
    public func recordServerConfirmed(
        row: Transfer,
        confirmedOffset: Int64,
        sessionUri: String? = nil,
        sessionOpenedAt: Date? = nil
    ) throws {
        guard let id = row.id else { throw JournalError.rowHasNoIdentity }
        try store.advanceConfirmedOffset(
            id: id,
            owner: owner,
            confirmedOffset: confirmedOffset,
            sessionUri: sessionUri,
            sessionUriExpiresAt: sessionOpenedAt.map {
                $0.addingTimeInterval(DriveUploadLimits.sessionLifetime)
            }
        )
    }

    public func discardSession(row: Transfer) throws {
        guard let id = row.id else { throw JournalError.rowHasNoIdentity }
        try store.discardSessionUri(id: id, owner: owner)
    }

    // MARK: - Terminal

    public func complete(row: Transfer) throws {
        guard let id = row.id else { throw JournalError.rowHasNoIdentity }
        try store.finishTransfer(id: id, state: .completed)
    }

    /// The raw Drive rejection is stored unclassified. SCR-0018 owns turning it into something a
    /// person reads; keeping the status and the `reason` means the one failure class nobody has
    /// ever captured — the 750 GB/day cap, which no published Drive error describes — can be
    /// classified from a real response instead of from a guess (R20).
    public func fail(row: Transfer, failure: DriveWriteFailure) throws {
        guard let id = row.id else { throw JournalError.rowHasNoIdentity }
        try store.finishTransfer(
            id: id,
            state: .failed,
            failureStatus: failure.status,
            failureReason: failure.reason ?? (failure.isTransportFailure ? "transport" : nil),
            failureBody: failure.bodySnippet ?? failure.message
        )
    }

    /// R25 — a size rejection is ours, not Drive's, so it carries a reason string rather than a
    /// status.
    public func failOverSizeLimit(row: Transfer, totalBytes: Int64) throws {
        guard let id = row.id else { throw JournalError.rowHasNoIdentity }
        try store.finishTransfer(
            id: id,
            state: .failed,
            failureStatus: nil,
            failureReason: "fileTooLarge",
            failureBody: DriveUploadLimits.overLimitReason(totalBytes: totalBytes)
        )
    }

    /// R22 — a cancelled row is terminal and is neither `completed` (nothing completed) nor
    /// `failed` (nothing failed).
    public func cancel(row: Transfer) throws {
        guard let id = row.id else { throw JournalError.rowHasNoIdentity }
        try store.finishTransfer(id: id, state: .cancelled)
    }

    // MARK: - Retention

    /// `completed` rows go at local midnight, capped at 200 oldest-first, so a busy day cannot
    /// grow the table without bound. `failed` and `cancelled` rows stay until the user acts on
    /// them — they are the ones carrying information.
    @discardableResult
    public func pruneCompleted(
        calendar: Calendar = .current,
        cap: Int = TransferJournal.completedRowCap
    ) throws -> Int {
        let midnight = calendar.startOfDay(for: clock.now())
        return try store.pruneCompletedTransfers(
            domainId: domainId,
            completedBefore: midnight,
            cap: cap
        )
    }

    public static let completedRowCap = 200
}
