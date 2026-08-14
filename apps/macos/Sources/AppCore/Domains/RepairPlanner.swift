import Foundation

/// R21 — the broken state a repair row is offering to fix.
public enum RepairSituation: Sendable, Equatable {
    /// 21a — a registered domain whose identifier has no live account row.
    case orphan(DomainIdentifier)
    /// 21b — an account row whose `add` failed, typically `NSFileWriteFileExistsError` from a
    /// leftover replication directory.
    case unregisterable(DomainIdentifier, displayName: String)
    /// 21c — clause 16 failed partway.
    case removalInterrupted(DomainIdentifier, lastCompletedStep: RemovalStep?)
}

/// R21 — what a repair actually does.
public enum RepairAction: Sendable, Equatable {
    /// 21a — remove and purge, and **no re-add**. Re-adding an orphan recreates a sidebar entry
    /// with no account behind it — still an orphan, plus a second replica directory. This matches
    /// SCR-0014 R23, which already specifies Remove-only for a stale location.
    case removeOrphan(DomainIdentifier)
    /// 21b — one `removeDomain(.preserveDownloadedUserData)` followed by one `add` with the same
    /// identifier.
    case removeThenAdd(DomainIdentifier, displayName: String)
    /// 21c — only the remaining suffix of the removal sequence.
    case resumeRemoval(DomainIdentifier, steps: [RemovalStep])
}

/// R21 — **two different broken states, two different actions, and they must not share a button.**
///
/// An orphan is a domain *without* an account; the FileExists case is an account *without* a
/// domain. They are opposite states, and a single shared repair action passes whichever one it is
/// tested against — which is why AC17 asserts them separately and why this returns a distinct
/// case for each.
public enum RepairPlanner {
    public static func plan(for situation: RepairSituation) -> RepairAction {
        switch situation {
        case let .orphan(identifier):
            return .removeOrphan(identifier)
        case let .unregisterable(identifier, displayName):
            return .removeThenAdd(identifier, displayName: displayName)
        case let .removalInterrupted(identifier, lastCompletedStep):
            return .resumeRemoval(
                identifier,
                steps: RemovalSequence.remainingSteps(after: lastCompletedStep)
            )
        }
    }
}
