import Foundation
import GRDB

/// SCR-0019 R11 — where one member of a pin root has got to.
///
/// A closed set, checked at the schema boundary like `working_set_membership.reason`, and frozen
/// against `Migrations.v7PinMembershipStates`.
///
/// `materialized` is the interesting one: it is the only state that means *the bytes are on this
/// Mac*, and R13 says a transfer we believe succeeded is a belief. So it is unreachable from the
/// fill — see `PinTransitionOrigin` — and reachable only from a reconciliation against the
/// system's own materialized set.
public enum PinMembershipState: String, Codable, CaseIterable, Sendable {
    /// A folder whose children are not yet known. Also where a row lands before anything has
    /// classified it, which is why `FillClassifier` may move a blob straight out of it.
    case pendingEnumeration
    /// A blob the system knows about and has not been asked for yet.
    case pendingDownload
    /// A blob `requestDownloadForItem` has been issued for. **Not** "downloading": the completion
    /// handler of that call reports acknowledgement, never arrival.
    case requested
    /// The system reports it in the materialized set. The only state that claims local bytes.
    case materialized
    /// A Workspace-native document. There is no file to download, so it leaves *both* sides of the
    /// completion fraction rather than sitting in the denominator forever (R20).
    case skippedWorkspaceDoc
    /// A member the fill could not place. Terminal so a run does not spin on it; never a
    /// non-fault — rate limiting and a reserve pause are states the run holds, not row failures.
    case failed

    /// States a fill run does not pick up again.
    ///
    /// `materialized` is terminal *to the fill* and not to reconciliation: the system may evict
    /// under us at any moment and correctly, and R14's return path is the reason this enum has a
    /// second writer at all.
    public static let terminal: [PinMembershipState] = [
        .materialized, .skippedWorkspaceDoc, .failed,
    ]

    public static let nonTerminal: [PinMembershipState] = allCases.filter {
        !terminal.contains($0)
    }

    public var isTerminal: Bool { Self.terminal.contains(self) }

    /// Counts toward a root's denominator. A Workspace doc does not: a folder holding one Google
    /// Doc would otherwise never read "Complete", which a user reads as a broken pin (R20).
    public var countsTowardCompletion: Bool { self != .skippedWorkspaceDoc }
}

/// Who is asking for a transition, and therefore which transitions are legal.
///
/// This exists so that "a download's reported success can never write `materialized`" is a
/// property of the type system rather than a rule call sites are asked to remember. `FillRun` only
/// ever holds `.fill`, and `.fill` has no edge into `materialized` at all.
public enum PinTransitionOrigin: String, Sendable, CaseIterable {
    /// The fill loop: classification, issuing requests, recording a failure.
    case fill
    /// `MaterializationReconciler`, driven by the system's own materialized set. The sole writer
    /// of `materialized`, and the sole path back out of it.
    case reconciliation
}

public enum PinMembershipTransition {
    /// The whole transition table, as one function.
    ///
    /// Written as an exhaustive switch rather than a set of edges so a new state cannot be added
    /// without the compiler asking what it may become.
    public static func isLegal(
        from: PinMembershipState,
        to: PinMembershipState,
        origin: PinTransitionOrigin
    ) -> Bool {
        if from == to { return true }
        switch origin {
        case .fill:
            switch (from, to) {
            // Classification: a row lands `pendingEnumeration` and the first pass says what it is.
            case (.pendingEnumeration, .pendingDownload),
                (.pendingEnumeration, .skippedWorkspaceDoc),
                (.pendingDownload, .skippedWorkspaceDoc):
                return true
            // A folder is "done" once its children are known, and a folder holds no bytes of its
            // own, so it leaves the fraction the same way a Workspace doc does.
            case (.pendingEnumeration, .requested):
                return true
            case (.pendingDownload, .requested):
                return true
            // A request the system rejected, or a folder whose enumeration failed. Terminal.
            case (_, .failed):
                return true
            // A request that was never acknowledged returns to the queue on the next pass — the
            // engine may be a fresh one, so this is what resume looks like from the fill's side.
            case (.requested, .pendingDownload):
                return true
            // Everything else, and `materialized` in particular. R13: what the system holds is the
            // authority for what is kept offline, and the fill is not the system.
            default:
                return false
            }
        case .reconciliation:
            switch (from, to) {
            // The system reports it materialized. Legal from any non-skipped state, including
            // `failed` — a file that arrived is present whatever we last believed about it.
            case (_, .materialized):
                return from != .skippedWorkspaceDoc
            // R14 — the system evicted it while the pin still stands. Back to the queue, and
            // **no error record**: automatic eviction is normal operation (`DESIGN.md`).
            case (.materialized, .pendingDownload):
                return true
            default:
                return false
            }
        }
    }
}

/// A pin root's counted progress (R27). Every figure is counted from rows; none is predicted,
/// extrapolated or averaged, and none comes from `globalProgress(for:)`, which is domain-wide and
/// additive and cannot be scoped to a root.
public struct PinRootProgress: Sendable, Equatable {
    public var pinRootId: String
    public var domainId: String
    /// Members that count toward completion — everything except Workspace docs (R20).
    public var knownCount: Int
    public var materializedCount: Int
    public var skippedWorkspaceDocCount: Int
    public var failedCount: Int
    /// Members still to be placed. What resume reads.
    public var nonTerminalCount: Int
    /// The summed `byte_size` of members whose size is known, or nil where **nothing** is known
    /// yet. Nil is the honest answer for a root whose subtree has not begun enumeration: SCR-0008
    /// clause 17 renders it `—`, and a zero here would put a bar at the start of a bar it has no
    /// business drawing (R28).
    public var knownByteTotal: Int64?

    public init(
        pinRootId: String,
        domainId: String,
        knownCount: Int,
        materializedCount: Int,
        skippedWorkspaceDocCount: Int,
        failedCount: Int,
        nonTerminalCount: Int,
        knownByteTotal: Int64?
    ) {
        self.pinRootId = pinRootId
        self.domainId = domainId
        self.knownCount = knownCount
        self.materializedCount = materializedCount
        self.skippedWorkspaceDocCount = skippedWorkspaceDocCount
        self.failedCount = failedCount
        self.nonTerminalCount = nonTerminalCount
        self.knownByteTotal = knownByteTotal
    }

    /// True only when every counted member is materialized **and** at least one member exists.
    /// A root whose only row is the root itself, still pending, is not complete.
    public var isComplete: Bool { nonTerminalCount == 0 && failedCount == 0 }
}
