import Foundation
import SyncStore

/// The store seam for conflict records (clauses 14, 15, 17, 17a, 18, 20, 20a).
///
/// A protocol rather than a direct `ExtensionStoring` call at each site, so every record test runs
/// without a File Provider domain and without SQLite — and so the fixture double can record the
/// **order** writes arrived in, which is what AC13 and AC14 actually assert.
public protocol ConflictRecordWriting: Sendable {
    /// Clause 14. Returns the stored record, with its assigned id.
    @discardableResult
    func open(_ conflict: Conflict) throws -> Conflict
    /// Clauses 17 and 20 — closing removes only the record. Never a file.
    func close(id: Int64, resolution: ConflictResolution, at closedAt: Date) throws
    /// Clause 17a — journalled before the first rename.
    func recordSwapStep(id: Int64, step: ConflictSwapStep?) throws
    /// Clause 17a's failure arm — the record is **reopened**, not closed, and the step it reached
    /// stays on the row so the partially-applied swap is describable.
    func reopen(id: Int64) throws
    /// Clause 20 — a trashed side is marked; the record stays open.
    func markTrashed(id: Int64, side: ConflictSide, isTrashed: Bool) throws
    /// Clause 20a.
    func acknowledgeClosure(id: Int64, at acknowledgedAt: Date) throws
    /// Clauses 15 and 20 — records naming any of these files, on either side.
    func conflicts(involving fileIds: [String], openOnly: Bool) throws -> [Conflict]
}

/// The shipping writer: SCR-0001's extension-role store, scoped to one domain.
public struct StoreConflictRecords: ConflictRecordWriting, @unchecked Sendable {
    private let domainId: String
    private let store: ExtensionStoring

    public init(domainId: String, store: ExtensionStoring) {
        self.domainId = domainId
        self.store = store
    }

    @discardableResult
    public func open(_ conflict: Conflict) throws -> Conflict {
        var record = conflict
        record.domainId = domainId
        return try store.recordConflict(record)
    }

    public func close(id: Int64, resolution: ConflictResolution, at closedAt: Date) throws {
        try store.closeConflict(id: id, resolution: resolution, at: closedAt)
    }

    public func recordSwapStep(id: Int64, step: ConflictSwapStep?) throws {
        try store.recordConflictSwapStep(id: id, step: step)
    }

    public func reopen(id: Int64) throws {
        // Back to `unresolved` with no `closed_at`: a reopened record is one the user still has to
        // act on, and a `closed_at` left behind would make it read as history in the menu bar.
        try store.resolveConflict(id: id, resolution: .unresolved)
    }

    public func markTrashed(id: Int64, side: ConflictSide, isTrashed: Bool) throws {
        try store.markConflictTrashed(id: id, side: side, isTrashed: isTrashed)
    }

    public func acknowledgeClosure(id: Int64, at acknowledgedAt: Date) throws {
        try store.acknowledgeConflictClosure(id: id, at: acknowledgedAt)
    }

    public func conflicts(involving fileIds: [String], openOnly: Bool) throws -> [Conflict] {
        try store.conflicts(domainId: domainId, involving: fileIds, openOnly: openOnly)
    }
}

/// SCR-0009's seam, filled.
///
/// The type it replaces — `ConflictAttentionUnavailable` — answered "none" and said so, because
/// `conflicts` carried nothing that named which side was the original. It does now: **`remoteFileId`
/// is the original**, and `localFileId` is the conflict copy. Badging the wrong one would send the
/// user to the file they did not create.
public struct StoreConflictAttention: ConflictAttentionReading, @unchecked Sendable {
    private let store: StoreReading

    public init(store: StoreReading) {
        self.store = store
    }

    public func openConflictOriginals(domainId: String, fileIds: [String]) throws -> Set<String> {
        let records = try store.conflicts(domainId: domainId, involving: fileIds, openOnly: true)
        let requested = Set(fileIds)
        return Set(records.map(\.remoteFileId).filter(requested.contains))
    }
}
