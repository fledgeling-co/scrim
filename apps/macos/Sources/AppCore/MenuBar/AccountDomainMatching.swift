import Foundation

/// The union SCR-0004 clause 23 defines, computed once and consumed by clause 4's derivation, by
/// `PauseController` and by the accounts list.
///
/// **Read the union, not the domain list.** Reading only `getDomainsWithCompletionHandler` hides
/// the repair row in exactly the case that needs it — `NSFileWriteFileExistsError` is the state
/// where the domain is *not* registered — and the mock's "Signed out · local files kept" row is an
/// account record, not a `getDomains` hit.
public enum AccountDomainMatching {
    /// One `NSFileProviderDomain` per Google account (clause: "Accounts are domains"), joined on
    /// the account id.
    ///
    /// SCR-0004 registers the domains and has not merged, so the join lives here, in one function,
    /// rather than being spelled inline at four call sites: when 0004 lands a different identifier
    /// scheme, this is the one place that changes.
    public static func domainIdentifier(forAccount accountID: String) -> String { accountID }

    public static func match(
        accounts: [AccountRecord],
        domains: [DomainSnapshot]
    ) -> AccountDomainLinks {
        var byIdentifier: [String: DomainSnapshot] = [:]
        for domain in domains { byIdentifier[domain.identifier] = domain }

        var links: [AccountDomainLink] = []
        var claimed: Set<String> = []
        for account in accounts.sorted(by: { $0.accountID < $1.accountID }) {
            let identifier = domainIdentifier(forAccount: account.accountID)
            let domain = byIdentifier[identifier]
            if domain != nil { claimed.insert(identifier) }
            links.append(AccountDomainLink(account: account, domain: domain))
        }
        for domain in domains.sorted(by: { $0.identifier < $1.identifier })
        where !claimed.contains(domain.identifier) {
            // SCR-0004 clause 21a — a registered domain with no account row is the orphan the
            // repair surface exists for.
            links.append(AccountDomainLink(account: nil, domain: domain))
        }
        return AccountDomainLinks(links: links)
    }
}

/// One row of the union: an account, a domain, or both.
public struct AccountDomainLink: Equatable, Sendable, Identifiable {
    public let account: AccountRecord?
    public let domain: DomainSnapshot?

    public init(account: AccountRecord?, domain: DomainSnapshot?) {
        self.account = account
        self.domain = domain
    }

    public var id: String {
        account?.accountID ?? domain?.identifier ?? ""
    }

    /// A domain with no account record behind it.
    public var isOrphanDomain: Bool { account == nil && domain != nil }
    /// An account with no registered domain — sign-in has happened but registration has not, or it
    /// failed with `NSFileWriteFileExistsError`.
    public var isUnregisteredAccount: Bool { account != nil && domain == nil }
}

public struct AccountDomainLinks: Equatable, Sendable {
    public let links: [AccountDomainLink]

    public init(links: [AccountDomainLink]) {
        self.links = links
    }

    public func connectionState(forDomain domainID: String) -> AccountConnectionState? {
        links.first { $0.domain?.identifier == domainID }?.account?.connectionState
    }

    public func link(forDomain domainID: String) -> AccountDomainLink? {
        links.first { $0.domain?.identifier == domainID }
    }
}
