import Foundation
import SyncStore

/// The copy one attention group carries. **SCR-0018 owns classification and copy**; this feature
/// owns the layout and the grouped presentation, so the words arrive through this seam rather than
/// being written here.
public struct AttentionCopy: Equatable, Sendable {
    public let title: String
    public let body: String
    public let actionTitle: String?

    public init(title: String, body: String, actionTitle: String?) {
        self.title = title
        self.body = body
        self.actionTitle = actionTitle
    }
}

public protocol AttentionCopySupplying: Sendable {
    func copy(for errorClass: ErrorClass, records: [ErrorRecord]) -> AttentionCopy
}

/// One group: a cause, and the single action that resolves it.
public struct AttentionGroup: Equatable, Sendable, Identifiable {
    public let errorClass: ErrorClass
    /// Three of the four failure classes — rate limiting, automatic eviction, offline — are normal
    /// operation, and presenting them as faults generates support load for a system working
    /// correctly (`DESIGN.md`). This is what the row's treatment branches on.
    public let isFault: Bool
    public let occurrenceCount: Int
    public let copy: AttentionCopy

    public var id: String { errorClass.rawValue }

    public init(
        errorClass: ErrorClass,
        isFault: Bool,
        occurrenceCount: Int,
        copy: AttentionCopy
    ) {
        self.errorClass = errorClass
        self.isFault = isFault
        self.occurrenceCount = occurrenceCount
        self.copy = copy
    }
}

/// Clause 22 — group by cause, not by file. Grouping by cause is what turns a list of failures into
/// a list of decisions.
public enum AttentionGrouping {
    public static func groups(
        from records: [ErrorRecord],
        copy: AttentionCopySupplying
    ) -> [AttentionGroup] {
        var byClass: [ErrorClass: [ErrorRecord]] = [:]
        for record in records { byClass[record.errorClass, default: []].append(record) }

        // Faults first, then stable by class so the list does not reorder under the user.
        return byClass.keys
            .sorted { lhs, rhs in
                if lhs.isFault != rhs.isFault { return lhs.isFault }
                return lhs.rawValue < rhs.rawValue
            }
            .map { errorClass in
                let records = byClass[errorClass] ?? []
                return AttentionGroup(
                    errorClass: errorClass,
                    isFault: errorClass.isFault,
                    occurrenceCount: records.reduce(0) { $0 + $1.occurrenceCount },
                    copy: copy.copy(for: errorClass, records: records)
                )
            }
    }
}
