import Foundation

/// What a File Provider domain looks like to this app, freshly fetched.
///
/// SCR-0004 owns domain registration; until it lands, the shape it hands over is declared here so
/// every acceptance criterion runs under `swift test` with no extension and no signing (clause 26,
/// A3). `FileProviderDomainManager` is the concrete adapter over
/// `+[NSFileProviderManager getDomainsWithCompletionHandler:]` — the call that exists. There is no
/// `NSFileProviderManager.domains` property; an earlier draft of the spec named one.
public struct DomainSnapshot: Equatable, Sendable, Identifiable {
    public let identifier: String
    public let displayName: String
    /// The domain stays present and browsable while disconnected; the extension simply stops
    /// receiving updates (`NSFileProviderDomain.h` 173–176).
    public let isDisconnected: Bool
    /// The System Settings switch. SCR-0004 clause 24 forbids `reconnect` on a domain the user
    /// disabled there, and we cannot write it back.
    public let userEnabled: Bool

    public var id: String { identifier }

    public init(
        identifier: String,
        displayName: String,
        isDisconnected: Bool = false,
        userEnabled: Bool = true
    ) {
        self.identifier = identifier
        self.displayName = displayName
        self.isDisconnected = isDisconnected
        self.userEnabled = userEnabled
    }
}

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
