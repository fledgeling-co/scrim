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
    /// the identifier the account record carries.
    ///
    /// SCR-0004 has merged and landed exactly the different identifier scheme this file was
    /// written to absorb: `AccountRecord.domainIdentifier` is a stable UUID minted at first
    /// sign-in (R2/R3), not the account id, so the join reads that field rather than assuming the
    /// two strings are the same.
    public static func match(
        accounts: [AccountRecord],
        domains: [DomainSnapshot]
    ) -> AccountDomainLinks {
        var byIdentifier: [DomainIdentifier: DomainSnapshot] = [:]
        for domain in domains { byIdentifier[domain.identifier] = domain }

        var links: [AccountDomainLink] = []
        var claimed: Set<DomainIdentifier> = []
        for account in accounts.sorted(by: { $0.accountID < $1.accountID }) {
            let identifier = account.domainIdentifier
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

    /// The row's SwiftUI identity, which is a string on both surfaces that render it.
    public var id: String {
        account?.accountID ?? domain?.identifier.rawValue ?? ""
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

    public func connectionState(forDomain domainID: DomainIdentifier) -> AccountConnectionState? {
        links.first { $0.domain?.identifier == domainID }?.account?.connectionState
    }

    public func link(forDomain domainID: DomainIdentifier) -> AccountDomainLink? {
        links.first { $0.domain?.identifier == domainID }
    }
}
