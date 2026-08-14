import Foundation

/// The pending-set summary, consumed as a **stuck-work signal** and nothing else (clause 8).
///
/// The enumeration happens in the extension, which writes these three fields into the shared store.
/// The host performs no pending-set enumeration of its own — not because the API forbids it (the
/// host *may* enumerate; `NSFileProviderManager.h` lists the containing app among the processes that
/// can use the manager) but because of ownership and lifetime: the host may be quit (clause 2) and
/// SCR-0001 R4 forbids it writing sync state.
public struct PendingSummary: Equatable, Sendable {
    public let count: Int
    /// Mirrors `NSFileProviderPendingSetEnumerator.isMaximumSizeReached`. When true the UI must not
    /// present the list as complete.
    public let isTruncated: Bool
    public let observedAt: Date

    public init(count: Int, isTruncated: Bool, observedAt: Date) {
        self.count = count
        self.isTruncated = isTruncated
        self.observedAt = observedAt
    }
}

public protocol PendingSummaryReading: Sendable {
    func pendingSummary(domainID: String) throws -> PendingSummary?
}

/// What the transfer list header may say (AC13).
public struct TransferListHeader: Equatable, Sendable {
    /// `nil` whenever the pending set was truncated: a total that is not a total is worse than no
    /// total.
    public let totalCount: Int?
    public let showsTruncationNotice: Bool

    public init(totalCount: Int?, showsTruncationNotice: Bool) {
        self.totalCount = totalCount
        self.showsTruncationNotice = showsTruncationNotice
    }

    public static func make(rowCount: Int, pending: PendingSummary?) -> TransferListHeader {
        guard let pending, pending.isTruncated else {
            return TransferListHeader(totalCount: rowCount, showsTruncationNotice: false)
        }
        return TransferListHeader(totalCount: nil, showsTruncationNotice: true)
    }
}
