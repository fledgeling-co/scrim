import Foundation
import SyncStore

/// The closed set of things that actually go wrong (clause 1).
///
/// Five causes plus `other` as the catch-all, and **`isFault` is answered here, once**. Three of
/// the five are normal operation — rate limiting, automatic eviction and offline — and `DESIGN.md`
/// is explicit that presenting them as errors generates support load for a system working
/// correctly. Leaving that judgement to each view is how one surface ends up tinting `signedOut`
/// red and `driveFull` calm, which is exactly the defect this type exists to make impossible.
///
/// `localDiskPressure` is the one cause with two origins, and only one of them is a fault
/// (`plan-SCR-0018`, "the eviction / `ENOSPC` pair"). Carrying the origin *inside* the case keeps
/// the plan's "same cause, different fault flag" true while leaving `isFault` a single exhaustive
/// switch rather than a flag a caller can forget to set.
public enum Cause: Equatable, Hashable, Sendable {
    /// Revoked or expired refresh-token state, or `NSFileProviderError.notAuthenticated`
    /// (clause 2). Stops the system retrying until re-triggered, which is why the repair surface
    /// is the restart mechanism and not a notification.
    case signedOut
    /// The user's Google storage is exhausted (clause 3). Never a local free-space condition.
    case driveFull
    /// Google's normal backpressure (clause 4). Never a failure, never error styling.
    case rateLimited
    /// This Mac is short of space (clause 5). Never a Drive quota condition.
    case localDiskPressure(LocalDiskPressureOrigin)
    /// No route to Google (clause 6). Degradation, not failure.
    case offline
    /// Anything the table does not recognise. Renders neutral, never as an error (risk R6).
    case other

    /// Which of the two local-space conditions produced `localDiskPressure`.
    public enum LocalDiskPressureOrigin: String, Equatable, Hashable, Sendable, CaseIterable {
        /// A local write failed for want of space (`ENOSPC`). Something the user has to act on.
        case writeFailed
        /// macOS reclaimed space by itself, "without involving your file provider extension"
        /// (`claude-local.md` §2.3). Normal operation, reported after the fact (clause 13).
        case automaticEviction
    }

    /// Every case, so a cause cannot be added and left unreachable by the closure test.
    public static let allCauses: [Cause] = [
        .signedOut,
        .driveFull,
        .rateLimited,
        .localDiskPressure(.writeFailed),
        .localDiskPressure(.automaticEviction),
        .offline,
        .other,
    ]

    /// The one place "is this an error?" is decided.
    public var isFault: Bool {
        switch self {
        case .signedOut, .driveFull, .localDiskPressure(.writeFailed):
            return true
        case .localDiskPressure(.automaticEviction), .rateLimited, .offline, .other:
            return false
        }
    }

    /// A stable string for logs, diagnostics and the checklist. Never shown to a user.
    public var diagnosticsKey: String {
        switch self {
        case .signedOut: return "signedOut"
        case .driveFull: return "driveFull"
        case .rateLimited: return "rateLimited"
        case .localDiskPressure(let origin): return "localDiskPressure.\(origin.rawValue)"
        case .offline: return "offline"
        case .other: return "other"
        }
    }

    /// Clause 10 — **at most one** primary action per cause, and three causes have none. An action
    /// on a cause the user cannot clear is an invitation to waste their time.
    public var primaryAction: CauseAction? {
        switch self {
        case .signedOut: return .signIn
        case .driveFull: return .manageDriveStorage
        case .rateLimited, .localDiskPressure, .offline, .other: return nil
        }
    }

    /// Clause 22 — only the two causes with a user action may raise a system notification. The
    /// rest are menu-bar-only, because a notification the user can do nothing about is noise.
    public var mayRaiseNotification: Bool {
        switch self {
        case .signedOut, .driveFull: return true
        case .rateLimited, .localDiskPressure, .offline, .other: return false
        }
    }

    /// Clause 15 — what the menu bar's "needs attention" total counts. It follows `isFault` rather
    /// than a hand-picked list, so a cause added later cannot quietly join or miss the count.
    public var countsTowardNeedsAttention: Bool { isFault }
}

/// The single action a cause may offer. Named by outcome, per `DESIGN.md` ("buttons say the
/// outcome, never OK").
public enum CauseAction: String, Equatable, Hashable, Sendable, CaseIterable {
    case signIn
    case manageDriveStorage
}

/// The one secondary a cause may offer, and only under clause 10's count-of-1 condition: a
/// per-file action is meaningless on an entry that groups many files.
public enum CauseSecondaryAction: String, Equatable, Hashable, Sendable, CaseIterable {
    case showTheFile
}

/// Why an input is not a presented condition at all (clauses 7 and 8).
///
/// `none` is deliberately not a member of `Cause`: a caller that handles every cause must still
/// decide what to do with an input that is not a condition, and folding it into the enumeration
/// would let "nothing is wrong" be rendered as a row.
public enum NonCondition: String, Equatable, Hashable, Sendable, CaseIterable {
    /// `-1002` in `NSFileProviderErrorDomain`, surfaced under both `syncAnchorExpired` and
    /// `pageExpired` — the **same raw value**, so the two cannot be told apart by name
    /// (`spec-SCR-0005.md`). Handled by re-enumeration; never shown.
    case syncAnchorExpired
    /// The domain was deliberately paused with `disconnect(reason:)`. Pause is a state, not a
    /// failure.
    case domainDisconnected
    /// A materialized-set shrink fully explained by a recorded local operation — an `evictItem`
    /// run, an unpin, or a delete. Not a failure at all (clause 5).
    case attributedLocalOperation
}

/// The classifier's total result: exactly one cause, or the explicit non-condition (clause 1).
public enum Classification: Equatable, Hashable, Sendable {
    case cause(Cause)
    case none(NonCondition)

    public var cause: Cause? {
        if case .cause(let cause) = self { return cause }
        return nil
    }

    /// Never a fault when there is no condition — there is nothing to be at fault about.
    public var isFault: Bool { cause?.isFault ?? false }
}

// MARK: - The shared store's vocabulary

extension Cause {
    /// How a cause is written to SCR-0001's `errors` table, so the host can read cause state
    /// without the extension running (clause 20).
    public var errorClass: ErrorClass {
        switch self {
        case .signedOut: return .authenticationFailed
        case .driveFull: return .driveQuotaExceeded
        case .rateLimited: return .rateLimited
        case .localDiskPressure(.writeFailed): return .diskFull
        case .localDiskPressure(.automaticEviction): return .automaticallyEvicted
        case .offline: return .offline
        case .other: return .unknown
        }
    }

    /// The inverse, for rows the host reads back. Total over `ErrorClass`, because a row written
    /// by an older build must still classify rather than crash the popover.
    public init(errorClass: ErrorClass) {
        switch errorClass {
        case .authenticationFailed: self = .signedOut
        case .driveQuotaExceeded: self = .driveFull
        // The 750 GB/day upload cap is throughput, not storage (A7): buying Google storage does
        // not lift it, so routing it to "Manage Drive storage" would be the R1 misroute.
        case .rateLimited, .quotaPaused: self = .rateLimited
        case .diskFull: self = .localDiskPressure(.writeFailed)
        case .automaticallyEvicted: self = .localDiskPressure(.automaticEviction)
        case .offline: self = .offline
        case .remoteRejected, .transferFailed, .storeCorrupted, .unknown: self = .other
        }
    }
}
