import Foundation

/// The six status-item variants (`design/mocks/html/menubar-icon-states.html`, clause 3).
///
/// The accessibility labels are **activity, not materialization** (out-of-family review, Job 2).
/// The status item's weave closes while work runs; it is not a meter of how much of the Drive is
/// on this Mac, and no label may say that it is.
public enum StatusItemState: String, CaseIterable, Sendable, Equatable {
    case idle
    case syncing
    case complete
    case paused
    case error
    case signedOut

    /// Clause 24 — `syncing` is the only animated state.
    public var isAnimated: Bool { self == .syncing }

    /// The catalog key for this state's accessibility label. The values live in
    /// `Localizable.xcstrings` (clause 27); nothing here inlines user-facing text.
    public var accessibilityLabelKey: String {
        switch self {
        case .idle: return "statusItem.idle.label"
        case .syncing: return "statusItem.syncing.label"
        case .complete: return "statusItem.complete.label"
        case .paused: return "statusItem.paused.label"
        case .error: return "statusItem.error.label"
        case .signedOut: return "statusItem.signedOut.label"
        }
    }
}

/// One domain's activity, computed before anything is aggregated (clause 4).
///
/// A single precedence chain over merged inputs is the bug this split exists to make
/// unrepresentable: on a two-account Mac it let one signed-out account hide the other's syncing or
/// error, and left the signed-out account's still-registered, disconnected domain (SCR-0004 clause
/// 16a) tripping "any domain disconnected" so the working account read as paused.
public enum DomainActivity: String, CaseIterable, Sendable, Equatable {
    case signedOut
    case error
    case paused
    case syncing
    case complete
    case idle
}

/// What one domain contributed, kept with the eligibility flag the aggregate needs.
public struct DomainActivityResult: Equatable, Sendable {
    public let domainID: String
    /// Clause 9's definition: the account is not signed out **and** the freshly fetched domain has
    /// `userEnabled == YES`. An ineligible domain is not counted in any aggregate branch.
    public let isEligible: Bool
    public let activity: DomainActivity

    public init(domainID: String, isEligible: Bool, activity: DomainActivity) {
        self.domainID = domainID
        self.isEligible = isEligible
        self.activity = activity
    }
}
