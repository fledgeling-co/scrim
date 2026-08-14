import Foundation

// What a File Provider domain looks like to this app, freshly fetched, is `DomainSnapshot` —
// SCR-0004's (`Domains/DomainSnapshot.swift`). Both builds declared one with the same four fields;
// SCR-0004's carries a validated `DomainIdentifier` where this one carried a raw `String`, so that
// is the one that survives, and `Identifiable` was added there for the SwiftUI lists this feature
// builds. The adapter over `+[NSFileProviderManager getDomainsWithCompletionHandler:]` is
// SCR-0004's `FileProviderDomainManager` for the same reason. There is no
// `NSFileProviderManager.domains` property; an earlier draft of the spec named one.

/// Everything clause 4 derives one domain's activity from: that domain's account row, its freshly
/// fetched `NSFileProviderDomain`, its store error rows and its retained progress.
public struct DomainInput: Equatable, Sendable {
    public let domain: DomainSnapshot
    /// `nil` when no account row matches this domain — SCR-0004 clause 21a's orphan. A registered
    /// domain with no account cannot sync and needs repair, so it derives as `error` rather than as
    /// a quiet idle domain that will never move.
    public let connectionState: AccountConnectionState?
    /// Whether this domain has fault rows in the shared store. Three of the four failure classes
    /// are **not** faults (`DESIGN.md`), and `ErrorRecord.isFault` is the flag to read — rate
    /// limiting must never turn the status item red.
    public let hasFaultRows: Bool
    /// Clause 10 — a domain this host failed to pause or resume is a fault state, not a paused one.
    public let pauseFailed: Bool
    /// The two retained readouts for this domain (`.uploading` and `.downloading`).
    public let progress: [ProgressReadout]
    /// When this domain last finished a transfer, for clause 4's `complete` hold.
    public let lastCompletedAt: Date?

    public init(
        domain: DomainSnapshot,
        connectionState: AccountConnectionState?,
        hasFaultRows: Bool = false,
        pauseFailed: Bool = false,
        progress: [ProgressReadout] = [],
        lastCompletedAt: Date? = nil
    ) {
        self.domain = domain
        self.connectionState = connectionState
        self.hasFaultRows = hasFaultRows
        self.pauseFailed = pauseFailed
        self.progress = progress
        self.lastCompletedAt = lastCompletedAt
    }

    /// Clause 9's eligibility, in one place because both the derivation and `PauseController` turn
    /// on it and a second copy is where they would drift apart.
    public var isEligible: Bool {
        connectionState != .signedOut && domain.userEnabled
    }
}
