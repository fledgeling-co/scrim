import Foundation
import SyncStore

/// Clause 20 — what a change batch does to the open conflict records, as a pure function.
///
/// **The test is the `didDeleteItems` signal, never disappearance from a parent.** SCR-0005 clause
/// 16, verbatim: "Permanent removals report through `didDeleteItems(withIdentifiers:)`. A **trash**
/// is not a delete: the SDK defines it as the item's `parentItemIdentifier` becoming
/// `.trashContainer`, so it reports through `didUpdate(_:)` with the new parent, and untrash
/// likewise." An out-of-family review summarised this the other way round; building to that summary
/// would auto-close records on trash, which clause 20 forbids.
///
/// The hazard sits on the other side and is why the naive test is wrong: a trashed file still
/// leaves its former parent's enumeration (SCR-0005 AC12), so "no longer enumerable in this parent"
/// would close a record for a file the user can still restore — and silently clear the
/// needs-attention state on the surviving side.
///
/// In this store's own vocabulary, a permanent removal is an `EnumerationDelta.deletions` entry and
/// a trash is an upsert whose `parentId` is the trash sentinel, exactly as `ChangeApplication`
/// writes them.
public enum ConflictDeltaEffects {
    public struct Effects: Equatable, Sendable {
        /// Records to close with `closedByDeletion` — one side is permanently gone.
        public var closures: [Int64] = []
        /// `(recordId, side, isTrashed)`. A trashed side marks the record; it never closes it, and
        /// an untrash clears the mark.
        public var trashMarks: [TrashMark] = []

        public init(closures: [Int64] = [], trashMarks: [TrashMark] = []) {
            self.closures = closures
            self.trashMarks = trashMarks
        }

        public var isEmpty: Bool { closures.isEmpty && trashMarks.isEmpty }
    }

    public struct TrashMark: Equatable, Sendable {
        public let recordId: Int64
        public let side: ConflictSide
        public let isTrashed: Bool

        public init(recordId: Int64, side: ConflictSide, isTrashed: Bool) {
            self.recordId = recordId
            self.side = side
            self.isTrashed = isTrashed
        }
    }

    /// Every `fileId` this batch says something about — what to ask the store for before deciding.
    public static func touchedFileIds(_ delta: EnumerationDelta) -> [String] {
        var ids = delta.deletions
        ids.append(contentsOf: delta.upserts.map(\.fileId))
        return Array(Set(ids))
    }

    /// `openRecords` are the rows the store returned for `touchedFileIds`.
    public static func effects(
        delta: EnumerationDelta,
        openRecords: [Conflict]
    ) -> Effects {
        guard !openRecords.isEmpty else { return Effects() }
        let deleted = Set(delta.deletions)
        var trashedNow: [String: Bool] = [:]
        for item in delta.upserts {
            trashedNow[item.fileId] =
                item.isTrashed || item.parentId == EnumerationContainer.trashSentinel
        }

        var effects = Effects()
        for record in openRecords {
            guard let id = record.id else { continue }
            // A permanent removal of *either* file leaves the record describing something that no
            // longer exists. It closes without user action and without an error.
            if deleted.contains(record.localFileId) || deleted.contains(record.remoteFileId) {
                effects.closures.append(id)
                continue
            }
            if let isTrashed = trashedNow[record.localFileId],
                isTrashed != record.isLocalTrashed
            {
                effects.trashMarks.append(
                    TrashMark(recordId: id, side: .conflictCopy, isTrashed: isTrashed)
                )
            }
            if let isTrashed = trashedNow[record.remoteFileId],
                isTrashed != record.isRemoteTrashed
            {
                effects.trashMarks.append(
                    TrashMark(recordId: id, side: .original, isTrashed: isTrashed)
                )
            }
        }
        effects.closures.sort()
        return effects
    }

    /// Applies the effects. Kept separate from `effects(delta:openRecords:)` so the decision stays
    /// testable without a store.
    public static func apply(
        _ effects: Effects,
        to records: ConflictRecordWriting,
        at now: Date
    ) throws {
        for id in effects.closures {
            try records.close(id: id, resolution: .closedByDeletion, at: now)
        }
        for mark in effects.trashMarks {
            try records.markTrashed(
                id: mark.recordId,
                side: mark.side,
                isTrashed: mark.isTrashed
            )
        }
    }
}
