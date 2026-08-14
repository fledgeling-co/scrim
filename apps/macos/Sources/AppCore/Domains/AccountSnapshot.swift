import Foundation

/// R16/R21 — where an account's *domain registration* stands, as distinct from where its
/// *credential* stands (`AccountConnectionState`, SCR-0002 R16).
///
/// The two are genuinely different axes and collapsing them loses a state the product needs: an
/// account can be connected and unregisterable (its `add` failed on a leftover replication
/// directory), or signed out and perfectly registered (clause 16a). This is the field clause 16
/// means by "marked as needing repair … and the step reached is recorded".
public enum AccountDomainState: Sendable, Equatable, Codable {
    /// Registered, or waiting to be on the next reconciliation. The ordinary case.
    case healthy
    /// R21b — `add` failed, typically with `NSFileWriteFileExistsError` from a replication
    /// directory left behind by a reinstall or an interrupted removal. The account row survives
    /// (clause 9) and the repair is remove-then-add.
    case unregisterable
    /// R21c — the clause 16 removal sequence failed partway. `lastCompletedStep` is `nil` when it
    /// failed on the very first step.
    ///
    /// Repair runs **only the remaining suffix**. Restarting instead would `add` a domain whose
    /// refresh token is still present — the authentication-failing extension clause 16's ordering
    /// exists to prevent, and the worst state in this feature.
    case removalInterrupted(lastCompletedStep: RemovalStep?)
}

/// An account as the reconciler sees it: identity, the domain it owns, and the two states.
///
/// A snapshot rather than a live record, for the same reason `DomainSnapshot` is one — the
/// decision logic is a pure function of two lists and must not be able to read anything that
/// could change underneath it mid-decision.
public struct AccountSnapshot: Sendable, Equatable {
    public let accountID: String
    public let email: String
    public let domainIdentifier: DomainIdentifier
    public let connectionState: AccountConnectionState
    public let domainState: AccountDomainState

    public init(
        accountID: String,
        email: String,
        domainIdentifier: DomainIdentifier,
        connectionState: AccountConnectionState = .connected,
        domainState: AccountDomainState = .healthy
    ) {
        self.accountID = accountID
        self.email = email
        self.domainIdentifier = domainIdentifier
        self.connectionState = connectionState
        self.domainState = domainState
    }

    /// R5 — the sidebar entry's name is the account email.
    ///
    /// `finder-sidebar-location.html` draws the row as "Scrim — luke@rhodes.gg", but **no
    /// evidence in the corpus or the SDK establishes how macOS composes the visible string from
    /// `displayName`**, so the prefix is treated as unverified system behaviour: we set the
    /// email, assert the email, and confirm the rendered string by eye on first run.
    public var domainDisplayName: String { email }
}

extension AccountSnapshot {
    /// The projection of a stored account record. The record is the durable form; this is the
    /// shape the decision logic reads.
    public init(record: AccountRecord) {
        self.init(
            accountID: record.accountID,
            email: record.email,
            domainIdentifier: record.domainIdentifier,
            connectionState: record.connectionState,
            domainState: record.domainState
        )
    }
}
