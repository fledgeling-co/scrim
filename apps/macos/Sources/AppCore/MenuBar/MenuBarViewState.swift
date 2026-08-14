import Foundation
import SyncStore

/// Everything the popover, the sections and the transfers window render, as one value.
///
/// A value rather than a live object because **this app owns no authoritative state**: every number
/// here was read from the shared store, from a retained `globalProgress`, or from
/// `getDomainsWithCompletionHandler`, and a snapshot makes that literal. The host caches nothing
/// across a popover open as authoritative (clause 12).
public struct MenuBarViewState: Equatable, Sendable {
    public var status: StatusItemState
    public var throughput: ThroughputReadout
    public var transfers: [TransferRow]
    public var failed: [FailedTransferRow]
    public var pinnedRoots: [PinnedRootRow]
    public var storage: StorageViewModel?
    public var accounts: [MenuBarAccountRow]
    public var attention: [AttentionGroup]
    /// SCR-0017 clause 16 — the open conflicts, plus any clause-20a closure still owed its one
    /// showing.
    public var conflicts: [ConflictRow]
    public var header: TransferListHeader
    public var lastCheckedAt: Date?
    /// Non-nil only while a pause or resume left a mixed outcome (clause 10).
    public var partialOutcome: PauseOutcome?
    public var itemCountTotal: Int
    public var keptOfflineFolders: Int
    public var keptOfflineBytes: Int64

    public init(
        status: StatusItemState = .idle,
        throughput: ThroughputReadout = .idle,
        transfers: [TransferRow] = [],
        failed: [FailedTransferRow] = [],
        pinnedRoots: [PinnedRootRow] = [],
        storage: StorageViewModel? = nil,
        accounts: [MenuBarAccountRow] = [],
        attention: [AttentionGroup] = [],
        conflicts: [ConflictRow] = [],
        header: TransferListHeader = TransferListHeader(totalCount: 0, showsTruncationNotice: false),
        lastCheckedAt: Date? = nil,
        partialOutcome: PauseOutcome? = nil,
        itemCountTotal: Int = 0,
        keptOfflineFolders: Int = 0,
        keptOfflineBytes: Int64 = 0
    ) {
        self.status = status
        self.throughput = throughput
        self.transfers = transfers
        self.failed = failed
        self.pinnedRoots = pinnedRoots
        self.storage = storage
        self.accounts = accounts
        self.attention = attention
        self.conflicts = conflicts
        self.header = header
        self.lastCheckedAt = lastCheckedAt
        self.partialOutcome = partialOutcome
        self.itemCountTotal = itemCountTotal
        self.keptOfflineFolders = keptOfflineFolders
        self.keptOfflineBytes = keptOfflineBytes
    }

    /// The rows the paused popover lists, keeping each row's partial progress (clause 15). A system
    /// pause moves no row to a paused state — there is no local paused flag, so the queue is exactly
    /// where it was.
    public var waitingRows: [TransferRow] {
        transfers.filter {
            if case .waiting = $0.state { return true }
            return false
        }
    }

    public var activeRows: [TransferRow] {
        transfers.filter {
            if case .active = $0.state { return true }
            return false
        }
    }

    /// SCR-0018 clause 15 — the "needs attention" total counts **faults only**. Rate limiting,
    /// automatic eviction and offline are normal operation, and a header that counts them turns a
    /// large first sync into "3 things need you" for a system working correctly. The answer comes
    /// from the classifier's `isFault`, so no view maintains its own list.
    public var needsAttentionCount: Int { attention.filter(\.isFault).count }
}

/// The cold-state reads this feature needs from the shared store (clause 12, A3).
///
/// SCR-0001 has merged the transfer queue, the pin set, the error rows and the command table;
/// the quota cache, the pending-set summary and the materialized-bytes split are still to come, so
/// those three arrive through their own protocols and the host reads a fake until they land. None of
/// it is the correctness path on its own: a missed notification is expected, which is why the poll
/// is armed unconditionally.
public protocol MenuBarDataSource: Sendable {
    func accounts() throws -> [AccountRecord]
    func transfers(domainID: String) throws -> [Transfer]
    func itemName(domainID: String, fileID: String) throws -> String?
    func pinOccupancy(domainID: String) throws -> [PinOccupancy]
    func errors(domainID: String) throws -> [ErrorRecord]
    func itemCount(domainID: String) throws -> Int
    func lastCompletedAt(domainID: String) throws -> Date?
}

/// The shipping data source: SCR-0001's host-role read API, plus SCR-0002's account records.
public struct StoreMenuBarDataSource: MenuBarDataSource, @unchecked Sendable {
    private let store: HostStoring
    private let accountStore: AccountRecordStore
    private let pageSize: Int

    public init(store: HostStoring, accountStore: AccountRecordStore, pageSize: Int = 200) {
        self.store = store
        self.accountStore = accountStore
        self.pageSize = pageSize
    }

    public func accounts() throws -> [AccountRecord] { try accountStore.allRecords() }

    /// Non-terminal rows plus whatever failed, because a failed row is what the attention group is
    /// built from. Every read here is paged — no store API returns an unbounded row set (R19).
    public func transfers(domainID: String) throws -> [Transfer] {
        let active = try store.transferPage(
            domainId: domainID,
            states: TransferState.nonTerminal,
            after: nil,
            limit: pageSize
        )
        let failed = try store.transferPage(
            domainId: domainID,
            states: [.failed],
            after: nil,
            limit: pageSize
        )
        return active + failed
    }

    /// Identity is (domain, fileId): Drive's `fileId` is unique per resource, not per account, so
    /// a `fileId` alone does not address a row.
    public func itemName(domainID: String, fileID: String) throws -> String? {
        try store.item(domainId: domainID, fileId: fileID)?.name
    }

    public func pinOccupancy(domainID: String) throws -> [PinOccupancy] {
        try store.pinOccupancy(domainId: domainID)
    }

    public func errors(domainID: String) throws -> [ErrorRecord] {
        try store.errorPage(domainId: domainID, faultsOnly: false, after: nil, limit: pageSize)
    }

    public func itemCount(domainID: String) throws -> Int {
        try store.itemCount(domainId: domainID)
    }

    /// The most recent completed transfer, for clause 4's `complete` hold.
    public func lastCompletedAt(domainID: String) throws -> Date? {
        try store.transferPage(
            domainId: domainID,
            states: [.completed],
            after: nil,
            limit: pageSize
        )
        .map(\.createdAt)
        .max()
    }
}
