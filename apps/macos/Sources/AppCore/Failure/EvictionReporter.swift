import Foundation

/// One member of the materialized set at a point in time (A4).
///
/// Read from `enumeratorForMaterializedItems()` in the extension — the host may be quit, and
/// SCR-0001 R4 forbids it writing sync state — and snapshotted into the shared store.
public struct MaterializedItem: Equatable, Hashable, Sendable {
    public let fileID: String
    public let bytes: Int64
    /// A pinned item is never removed automatically (`claude-local.md` §2.3: the system evicts
    /// only what you report as uploaded, and a kept-offline root is a commitment we hold).
    public let isPinned: Bool

    public init(fileID: String, bytes: Int64, isPinned: Bool = false) {
        self.fileID = fileID
        self.bytes = bytes
        self.isPinned = isPinned
    }
}

public struct MaterializedSnapshot: Equatable, Sendable {
    public let takenAt: Date
    public let items: [MaterializedItem]

    public init(takenAt: Date, items: [MaterializedItem]) {
        self.takenAt = takenAt
        self.items = items
    }
}

/// A local operation the extension recorded, so its share of a shrink can be subtracted (clause 5).
public struct RecordedLocalOperation: Equatable, Hashable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable, CaseIterable {
        /// SCR-0016's explicit "Free Up Space".
        case evictItem
        case unpin
        case localDelete
        /// SCR-0016 clause 14 — a removal SCR-0005's delta loop applied because Drive said so: a
        /// remote delete, trash or move out of the domain.
        ///
        /// It is on this list because it shrinks the materialized set exactly as an eviction does,
        /// and clause 14 requires the sync engine's own removals to be excluded *before* anything
        /// is called automatic. Without it a file someone else deleted in Drive is reported to the
        /// user as macOS reclaiming space on their Mac.
        case remoteRemoval
    }

    public let kind: Kind
    public let fileID: String
    public let at: Date

    public init(kind: Kind, fileID: String, at: Date) {
        self.kind = kind
        self.fileID = fileID
        self.at = at
    }
}

/// What clause 13 states, after the fact.
///
/// It is deliberately a value with named parts rather than a formatted string, so the four
/// statements clause 13 requires are assertable individually and the copy stays in `AppUI`.
public struct AutomaticEvictionReport: Equatable, Sendable {
    public let bytesReclaimed: Int64
    public let itemCount: Int
    /// The window the figure was measured across. A4: macOS gives no eviction callback, so the
    /// figure is a delta between snapshots and is presented as approximate.
    public let observedFrom: Date
    public let observedTo: Date

    public init(bytesReclaimed: Int64, itemCount: Int, observedFrom: Date, observedTo: Date) {
        self.bytesReclaimed = bytesReclaimed
        self.itemCount = itemCount
        self.observedFrom = observedFrom
        self.observedTo = observedTo
    }

    /// The cause this report belongs to, and it is **not** a fault: macOS reclaiming space it
    /// needs is the system working as designed.
    public var cause: Cause { .localDiskPressure(.automaticEviction) }
}

/// Diffs two materialized-set snapshots and attributes the shrink (clause 5, A4, AC10).
///
/// **A shrink is not an eviction until everything else is subtracted.** An `evictItem` run
/// (SCR-0016), an unpin and a local delete all shrink the same set, and all three pass through the
/// extension and are logged there — so only the unattributed residual is macOS acting on its own.
/// Publishing a bytes-reclaimed figure the snapshots cannot support would read as the app having
/// deleted files itself (risk R4), so the reporter prefers silence: no residual, no report.
public enum EvictionReporter {
    public static func report(
        before: MaterializedSnapshot,
        after: MaterializedSnapshot,
        localOperations: [RecordedLocalOperation]
    ) -> AutomaticEvictionReport? {
        let residual = unattributed(before: before, after: after, localOperations: localOperations)
        guard !residual.isEmpty else { return nil }
        return AutomaticEvictionReport(
            bytesReclaimed: residual.reduce(0) { $0 + $1.bytes },
            itemCount: residual.count,
            observedFrom: before.takenAt,
            observedTo: after.takenAt
        )
    }

    /// The same diff expressed as a classifier input, so the cause and the report come from one
    /// computation rather than two that can disagree.
    public static func observation(
        before: MaterializedSnapshot,
        after: MaterializedSnapshot,
        localOperations: [RecordedLocalOperation]
    ) -> EvictionObservation {
        let residual = unattributed(before: before, after: after, localOperations: localOperations)
        return EvictionObservation(
            unattributedItemCount: residual.count,
            unattributedBytes: residual.reduce(0) { $0 + $1.bytes }
        )
    }

    /// The items that disappeared with nothing on record to explain them.
    ///
    /// A pinned item is excluded outright. Whether the pin set actually survives a real
    /// system-initiated eviction is macOS policy and not this feature's (spec Q4, AC10); excluding
    /// it here means the report never claims we let a kept-offline file go, which is the claim
    /// that would be most damaging to get wrong.
    static func unattributed(
        before: MaterializedSnapshot,
        after: MaterializedSnapshot,
        localOperations: [RecordedLocalOperation]
    ) -> [MaterializedItem] {
        let survivors = Set(after.items.map(\.fileID))
        let attributed = Set(
            localOperations
                .filter { $0.at >= before.takenAt && $0.at <= after.takenAt }
                .map(\.fileID)
        )
        return before.items.filter {
            !survivors.contains($0.fileID) && !attributed.contains($0.fileID) && !$0.isPinned
        }
    }
}
