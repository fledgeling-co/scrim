import Foundation

/// R8/R24 — what reconciliation decided about one account-and-domain pair.
///
/// `leaveAlone` carries its reason, so "issues zero calls for this identifier" (AC15) is a
/// **positive** assertion about a decision that was made rather than the absence of one. A test
/// that only counts calls passes just as happily when the reconciler never considered the domain
/// at all, which is the bug it is supposed to catch.
public enum DomainAction: Sendable, Equatable {
    /// Clause 8, first arm — an account that is not signed out and has no domain.
    case add(DomainIdentifier, displayName: String)
    /// Clause 8, second arm — a registered domain whose `displayName` no longer matches its
    /// account. Re-added with the same identifier: "if a domain with the same identifier already
    /// exists, `addDomain` will update the display name and hidden state of the domain and
    /// succeed" (`NSFileProviderManager.h`).
    ///
    /// That sentence is the load-bearing inference of this whole feature and **AC5 is the
    /// experiment that settles it**. If re-adding a live domain in fact throws
    /// `NSFileWriteFileExistsError`, this arm does not exist and clause 8 collapses into the
    /// clause 21b repair path.
    case updateDisplayName(DomainIdentifier, displayName: String)
    /// A matched pair, or a state whose correct response is no framework call at all.
    case leaveAlone(DomainIdentifier, reason: LeaveAloneReason)
    /// Clause 8, fourth arm — a registered domain whose identifier has no account row. Surfaced
    /// as a repair row (clause 21a), never silently removed.
    case orphan(DomainIdentifier)
}

/// Why reconciliation decided to do nothing. Every one of these is a distinct product state with
/// its own row copy, which is the other reason they are not one `nil`.
public enum LeaveAloneReason: String, Sendable, Equatable {
    /// Account and domain agree. The ordinary case, and the one AC3 asserts on relaunch.
    case matched
    /// Clause 16a — signed out but not removed. The domain stays registered and browsable, the
    /// account row stays, and reconciliation must **not** add: doing so on every launch is the
    /// infinite add loop the spec's decision section names, not an orphan.
    case signedOut
    /// Clause 24 — `userEnabled == NO`. The property is `readonly`; the only response available
    /// to us is copy pointing at System Settings. Treating it as unregisterable would run a
    /// remove-and-re-add and discard a replica the user still has, because they flipped a switch
    /// we cannot flip back.
    case userDisabled
    /// Clause 21c — a removal that failed partway. Reconciliation never re-adds a domain whose
    /// teardown is unfinished; the repair row runs the remaining suffix instead.
    case removalInterrupted
}
