import Foundation
import SyncStore

/// One presented condition: a cause, an account, and the single action that clears it
/// (clauses 9, 10, 15).
///
/// **One entry per cause per account, never one per file.** Grouping by cause is what turns a list
/// of failures into a list of decisions, and it is also what stops a large first sync — which
/// legitimately produces sustained rate limiting across thousands of items — becoming a wall of red
/// for a system working correctly (risk R2).
public struct PresentedCondition: Equatable, Sendable, Identifiable {
    public let accountID: String
    public let cause: Cause
    public let affectedItemCount: Int
    /// Clause 11 — when the retry scheduler (SCR-0007) has published one. This spec consumes the
    /// value; the backoff schedule behind it is asserted there, not here.
    public let nextAttemptAt: Date?
    /// Clause 11 — progress so far, so a rate-limited surface reads as work continuing.
    public let completedItemCount: Int?
    public let totalItemCount: Int?

    public var id: String { "\(accountID)#\(cause.diagnosticsKey)" }

    /// Answered once, by the cause. No view decides how alarming to look.
    public var isFault: Bool { cause.isFault }

    /// Clause 15 — and it follows `isFault`, not a hand-picked list.
    public var countsTowardNeedsAttention: Bool { cause.countsTowardNeedsAttention }

    /// Clause 10 — at most one.
    public var primaryAction: CauseAction? { cause.primaryAction }

    /// Clause 10 — the single secondary, and only on the count-of-1 `driveFull` entry
    /// (`menubar-errors.html`, "1 file couldn't upload"). A per-file action is meaningless on an
    /// entry that groups many files, so at any other count it is withheld rather than disabled.
    public var secondaryAction: CauseSecondaryAction? {
        guard cause == .driveFull, affectedItemCount == 1 else { return nil }
        return .showTheFile
    }

    public init(
        accountID: String,
        cause: Cause,
        affectedItemCount: Int,
        nextAttemptAt: Date? = nil,
        completedItemCount: Int? = nil,
        totalItemCount: Int? = nil
    ) {
        self.accountID = accountID
        self.cause = cause
        self.affectedItemCount = affectedItemCount
        self.nextAttemptAt = nextAttemptAt
        self.completedItemCount = completedItemCount
        self.totalItemCount = totalItemCount
    }
}

/// One classified failure, before grouping.
public struct ClassifiedFailure: Equatable, Sendable {
    public let accountID: String
    public let cause: Cause
    /// How many items this record covers. An `ErrorRecord` coalesces repeats into one row with a
    /// count, so this is that count rather than always 1.
    public let itemCount: Int

    public init(accountID: String, cause: Cause, itemCount: Int = 1) {
        self.accountID = accountID
        self.cause = cause
        self.itemCount = itemCount
    }
}

/// What the retry scheduler and the enumerator publish, consumed here (clause 11, AC8).
public struct RetryProgress: Equatable, Sendable {
    public let nextAttemptAt: Date?
    public let completedItemCount: Int?
    public let totalItemCount: Int?

    public init(
        nextAttemptAt: Date? = nil,
        completedItemCount: Int? = nil,
        totalItemCount: Int? = nil
    ) {
        self.nextAttemptAt = nextAttemptAt
        self.completedItemCount = completedItemCount
        self.totalItemCount = totalItemCount
    }
}

/// Clause 9's grouping, and clause 19's automatic clearing.
public enum ConditionPresenter {
    /// Groups by `(account, cause)`, summing affected items.
    ///
    /// Clause 19 falls out of the shape rather than needing a rule: the list is rebuilt from
    /// current state on every refresh, so a condition whose underlying state has cleared simply
    /// stops appearing. There is no dismissal, and nothing to leave behind.
    public static func conditions(
        from failures: [ClassifiedFailure],
        retry: [String: RetryProgress] = [:]
    ) -> [PresentedCondition] {
        var counts: [Key: Int] = [:]
        var order: [Key] = []
        for failure in failures {
            let key = Key(accountID: failure.accountID, cause: failure.cause)
            if counts[key] == nil { order.append(key) }
            counts[key, default: 0] += failure.itemCount
        }

        return
            order
            .sorted { lhs, rhs in
                // Faults first, then stable by diagnostics key so the list does not reorder under
                // the user's cursor.
                if lhs.cause.isFault != rhs.cause.isFault { return lhs.cause.isFault }
                if lhs.accountID != rhs.accountID { return lhs.accountID < rhs.accountID }
                return lhs.cause.diagnosticsKey < rhs.cause.diagnosticsKey
            }
            .map { key in
                let progress = retry[key.accountID]
                return PresentedCondition(
                    accountID: key.accountID,
                    cause: key.cause,
                    affectedItemCount: counts[key] ?? 0,
                    nextAttemptAt: key.cause == .rateLimited ? progress?.nextAttemptAt : nil,
                    completedItemCount: key.cause == .rateLimited
                        ? progress?.completedItemCount : nil,
                    totalItemCount: key.cause == .rateLimited ? progress?.totalItemCount : nil
                )
            }
    }

    /// Clause 15 — the menu bar's "needs attention" total.
    public static func needsAttentionCount(_ conditions: [PresentedCondition]) -> Int {
        conditions.filter(\.countsTowardNeedsAttention).count
    }

    private struct Key: Hashable {
        let accountID: String
        let cause: Cause
    }
}
