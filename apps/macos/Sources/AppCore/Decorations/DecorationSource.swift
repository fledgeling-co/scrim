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
    func hasOpenConflictOnOriginal(domainId: String, fileId: String) throws -> Bool
}

/// The shipped answer until SCR-0017 lands: no. Named so a reader sees a deliberate hole rather
/// than a forgotten one, and so the moment the column exists there is exactly one type to replace.
public struct ConflictAttentionUnavailable: ConflictAttentionReading {
    public init() {}
    public func hasOpenConflictOnOriginal(domainId: String, fileId: String) -> Bool { false }
}

/// Durable state to a `DecorationInput`.
public protocol DecorationSourcing: Sendable {
    func input(domainId: String, fileId: String) throws -> DecorationInput
}

/// The shipping source: SCR-0001 rows, read synchronously while an item is built (A5).
///
/// Three reads and no network call, which is what lets decoration resolution sit inside
/// enumeration rather than beside it.
public struct StoreDecorationSource: DecorationSourcing, @unchecked Sendable {
    private let store: StoreReading
    private let conflicts: ConflictAttentionReading

    public init(store: StoreReading, conflicts: ConflictAttentionReading = ConflictAttentionUnavailable()) {
        self.store = store
        self.conflicts = conflicts
    }

    public func input(domainId: String, fileId: String) throws -> DecorationInput {
        let row = try store.item(domainId: domainId, fileId: fileId)
        let causes = try attentionCauses(domainId: domainId, fileId: fileId)

        return DecorationInput(
            isPinned: try store.isPinMember(domainId: domainId, fileId: fileId),
            attention: AttentionCause.strongest(among: causes),
            // A3 — shared *by* me, not *with* me. The conjunction is the whole of the semantic:
            // `shared` alone would light up most of a corporate Drive and carry no action, and
            // Google leaves both unpopulated for shared-drive items, which is why those do not
            // badge and why nothing here special-cases them.
            isSharedByMe: (row?.isShared ?? false) && (row?.isOwnedByMe ?? false),
            isMaterialized: row?.isMaterialized ?? false
        )
    }

    /// Every clause-8 cause present on the item. Kept separate from `input` so the delivery path
    /// can ask "does this item need to be in the working set" without building a whole input.
    public func attentionCauses(domainId: String, fileId: String) throws -> Set<AttentionCause> {
        var causes = Set(
            try store.errorClasses(domainId: domainId, fileId: fileId)
                .compactMap(AttentionCause.from(errorClass:))
        )
        if try conflicts.hasOpenConflictOnOriginal(domainId: domainId, fileId: fileId) {
            causes.insert(.openConflictOnOriginal)
        }
        return causes
    }
}
