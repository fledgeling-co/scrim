import Foundation

/// The state pill `menubar-accounts.html` draws on each row.
public enum AccountPill: String, CaseIterable, Sendable, Equatable {
    case syncing
    case paused
    /// Something needs the user — a revoked connection, a fault row, an unregisterable domain.
    case needsAction
    case signedOut
    case complete
    case idle

    public static func pill(for activity: DomainActivity) -> AccountPill {
        switch activity {
        case .signedOut: return .signedOut
        case .error: return .needsAction
        case .paused: return .paused
        case .syncing: return .syncing
        case .complete: return .complete
        case .idle: return .idle
        }
    }
}

/// One row of the accounts list (clause 20).
public struct MenuBarAccountRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let accountID: String?
    public let domainID: String?
    /// The account's email, or the domain's display name for an orphan.
    public let title: String
    public let itemCount: Int?
    /// **Omitted, never zeroed**, whenever the quota cache is empty — first launch and a cold cache
    /// as much as sign-out. Signed-out is the account row's connection state, not a missing
    /// `about.get`.
    public let usageBytes: Int64?
    public let pill: AccountPill
    /// SCR-0004 clause 21a — a registered domain with no account row.
    public let isOrphanDomain: Bool
    /// An account row with no registered domain. This is the case
    /// `NSFileWriteFileExistsError` produces, and reading only `getDomainsWithCompletionHandler`
    /// hides the repair row in exactly the case that needs it.
    public let isUnregisteredAccount: Bool

    public init(
        id: String,
        accountID: String?,
        domainID: String?,
        title: String,
        itemCount: Int?,
        usageBytes: Int64?,
        pill: AccountPill,
        isOrphanDomain: Bool,
        isUnregisteredAccount: Bool
    ) {
        self.id = id
        self.accountID = accountID
        self.domainID = domainID
        self.title = title
        self.itemCount = itemCount
        self.usageBytes = usageBytes
        self.pill = pill
        self.isOrphanDomain = isOrphanDomain
        self.isUnregisteredAccount = isUnregisteredAccount
    }
}

/// Clause 20 — the accounts list renders the **same union SCR-0004 clause 23 defines**: account rows
/// from the shared store plus this provider's domains from `getDomainsWithCompletionHandler`.
///
/// There is no "active account" mode. Every domain is mounted simultaneously, each with its own
/// Finder sidebar entry and its own extension process.
public enum MenuBarAccountsModel {
    public static func rows(
        links: AccountDomainLinks,
        activities: [String: DomainActivity],
        itemCounts: [String: Int],
        quota: DriveQuotaProviding
    ) -> [MenuBarAccountRow] {
        links.links.map { link in
            let domainID = link.domain?.identifier.rawValue
            let activity: DomainActivity
            if let domainID, let known = activities[domainID] {
                activity = known
            } else if link.account?.connectionState == .signedOut {
                activity = .signedOut
            } else if link.isUnregisteredAccount || link.isOrphanDomain {
                activity = .error
            } else {
                activity = .idle
            }

            let usage: Int64?
            if let domainID, let snapshot = try? quota.quota(domainID: domainID) {
                usage = snapshot.usageBytes
            } else {
                usage = nil
            }

            return MenuBarAccountRow(
                id: link.id,
                accountID: link.account?.accountID,
                domainID: domainID,
                title: link.account?.email ?? link.domain?.displayName ?? link.id,
                itemCount: domainID.flatMap { itemCounts[$0] },
                usageBytes: usage,
                pill: AccountPill.pill(for: activity),
                isOrphanDomain: link.isOrphanDomain,
                isUnregisteredAccount: link.isUnregisteredAccount
            )
        }
    }
}
