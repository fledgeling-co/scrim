import Foundation
import SyncStore

/// Whether an item is the **original** side of an open conflict (clause 8, SCR-0017 clause 15).
///
/// A seam, not an implementation, and the reason is a missing column rather than a missing
/// feature. `conflicts` carries `local_file_id` and `remote_file_id` and **nothing that says which
/// side is the original** — SCR-0017's own clause 14 specifies the record as carrying an original
/// `fileId` and a conflict-copy `fileId`, and that reshape is SCR-0001's to make. Guessing here
/// would put the warning on the conflict copy half the time, which is worse than not badging: the
/// user would be sent to the file they did not create.
///
/// The gap is registered in spec-SCR-0001's consolidated table, which is where this repo records a
/// column a downstream feature needs.
public protocol ConflictAttentionReading: Sendable {
    /// Which of these items are the original side of an open conflict.
    func openConflictOriginals(domainId: String, fileIds: [String]) throws -> Set<String>
}

/// The shipped answer until SCR-0017 lands: none. Named so a reader sees a deliberate hole rather
/// than a forgotten one, and so the moment the column exists there is exactly one type to replace.
public struct ConflictAttentionUnavailable: ConflictAttentionReading {
    public init() {}
    public func openConflictOriginals(domainId: String, fileIds: [String]) -> Set<String> { [] }
}

/// Durable state to a `DecorationInput`.
public protocol DecorationSourcing: Sendable {
    func input(domainId: String, fileId: String) throws -> DecorationInput
}

/// The shipping source: SCR-0001 rows, read synchronously while an item is built (A5).
///
/// The page form is the one the enumerators use, and it is the reason this is a batch API at all:
/// resolving a 1,000-row page one item at a time would issue three statements per item where
/// three per page will do, and SCR-0005 AC8's page budget is what that would spend. No read here
/// touches the network.
public struct StoreDecorationSource: DecorationSourcing, @unchecked Sendable {
    private let store: StoreReading
    private let conflicts: ConflictAttentionReading

    public init(
        store: StoreReading,
        conflicts: ConflictAttentionReading = ConflictAttentionUnavailable()
    ) {
        self.store = store
        self.conflicts = conflicts
    }

    /// Inputs for a whole page, keyed by `fileId`. Rows are passed in rather than re-read: the
    /// caller already has them, and reading them again would be a second answer to a question
    /// already asked.
    public func inputs(domainId: String, rows: [Item]) throws -> [String: DecorationInput] {
        let fileIds = rows.map(\.fileId)
        let pinned = try store.pinMembers(domainId: domainId, fileIds: fileIds)
        let causes = try attentionCauses(domainId: domainId, fileIds: fileIds)

        var inputs: [String: DecorationInput] = [:]
        inputs.reserveCapacity(rows.count)
        for row in rows {
            inputs[row.fileId] = DecorationInput(
                isPinned: pinned.contains(row.fileId),
                attention: AttentionCause.strongest(among: causes[row.fileId] ?? []),
                // A3 — shared *by* me, not *with* me. The conjunction is the whole of the
                // semantic: `shared` alone would light up most of a corporate Drive and carry no
                // action, and Google leaves both unpopulated for shared-drive items, which is why
                // those do not badge and why nothing here special-cases them.
                isSharedByMe: row.isShared && row.isOwnedByMe,
                isMaterialized: row.isMaterialized
            )
        }
        return inputs
    }

    public func input(domainId: String, fileId: String) throws -> DecorationInput {
        guard let row = try store.item(domainId: domainId, fileId: fileId) else {
            // No row is not "no decorations by default": the pin and the error are keyed by
            // fileId and can outlive the item row, so they are still read.
            let causes = try attentionCauses(domainId: domainId, fileIds: [fileId])[fileId] ?? []
            return DecorationInput(
                isPinned: try store.isPinMember(domainId: domainId, fileId: fileId),
                attention: AttentionCause.strongest(among: causes)
            )
        }
        return try inputs(domainId: domainId, rows: [row])[fileId] ?? DecorationInput()
    }

    /// Every clause-8 cause present on each item. Kept separate from `inputs` so the delivery path
    /// can ask "does this item need to be in the working set" without building a whole input.
    public func attentionCauses(
        domainId: String,
        fileIds: [String]
    ) throws -> [String: Set<AttentionCause>] {
        var causes: [String: Set<AttentionCause>] = [:]
        for (fileId, classes) in try store.errorClasses(domainId: domainId, fileIds: fileIds) {
            let mapped = Set(classes.compactMap(AttentionCause.from(errorClass:)))
            if !mapped.isEmpty { causes[fileId] = mapped }
        }
        for fileId in try conflicts.openConflictOriginals(domainId: domainId, fileIds: fileIds) {
            causes[fileId, default: []].insert(.openConflictOnOriginal)
        }
        return causes
    }

    public func attentionCauses(domainId: String, fileId: String) throws -> Set<AttentionCause> {
        try attentionCauses(domainId: domainId, fileIds: [fileId])[fileId] ?? []
    }
}
