import Foundation
import SyncStore

/// A pinned root's state (clause 17).
///
/// Eviction recurses and download does not (`SYNTHESIS.md`), so a pinned root has **no known byte
/// total** until its subtree has been enumerated: the completion figure is counted, never predicted,
/// and "known" grows as enumeration proceeds — the denominator is allowed to move.
public enum PinnedRootState: Equatable, Sendable {
    /// Nothing enumerated yet. Renders `Queued` and `—`, never a guessed figure.
    case queued
    case filling(done: Int, known: Int)
    case complete(known: Int)
}

public struct PinnedRootRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let domainID: String
    public let name: String
    public let state: PinnedRootState
    /// `nil` for a root whose subtree has not been enumerated — the `—` the mock draws. Zero is a
    /// different claim ("we looked, it occupies nothing") and is rendered as `0 B`.
    public let residentBytes: Int64?

    public init(
        id: String,
        domainID: String,
        name: String,
        state: PinnedRootState,
        residentBytes: Int64?
    ) {
        self.id = id
        self.domainID = domainID
        self.name = name
        self.state = state
        self.residentBytes = residentBytes
    }

    public var fractionCompleted: Double? {
        switch state {
        case .queued: return nil
        case let .filling(done, known):
            guard known > 0 else { return nil }
            return min(1, Double(done) / Double(known))
        case .complete: return 1
        }
    }
}

public enum PinnedRootMapping {
    /// `PinOccupancy` in, row out. `itemCount` is what is known; `residentCount` is what is done.
    public static func row(
        for occupancy: PinOccupancy,
        name: String
    ) -> PinnedRootRow {
        let known = occupancy.itemCount
        let done = min(occupancy.residentCount, known)
        let state: PinnedRootState
        let bytes: Int64?
        if known == 0 {
            state = .queued
            bytes = nil
        } else if done >= known {
            state = .complete(known: known)
            bytes = occupancy.residentBytes
        } else {
            state = .filling(done: done, known: known)
            bytes = occupancy.residentBytes
        }
        return PinnedRootRow(
            id: occupancy.pinRootId,
            domainID: occupancy.domainId,
            name: name,
            state: state,
            residentBytes: bytes
        )
    }

    /// The section header's "3 folders · 3.1 GB on this Mac". Counted from the rows that have a
    /// figure; a queued root contributes to the count and not to the bytes.
    public static func total(of rows: [PinnedRootRow]) -> (folders: Int, bytes: Int64) {
        (rows.count, rows.compactMap(\.residentBytes).reduce(0, +))
    }
}
