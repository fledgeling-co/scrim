import Foundation

/// R23 — one row per account-or-domain, for Settings → Accounts and the menu-bar popover.
///
/// **The union is the point.** Reading only registered domains would make the repair path
/// unreachable: `NSFileWriteFileExistsError` is precisely the case where the domain is *not*
/// registered, so `getDomains` never returns it, and the account row clause 9 goes to the trouble
/// of retaining would be invisible on both surfaces that are supposed to offer the fix.
public struct AccountRow: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
        /// Account and domain both present and enabled. The ordinary row.
        case syncing
        /// R16a — signed out, domain still registered and browsable. Offers Sign in.
        case signedOut
        /// R24 — the domain exists but the user turned it off in System Settings. `userEnabled`
        /// is `readonly`, so the row's whole job is naming where the switch is.
        case turnedOffInSystemSettings
        /// R21b — the account exists, `add` failed. Offers the remove-then-add repair.
        case unregisterable
        /// R21c — a removal stopped partway. Offers to finish it, never to start over.
        case removalInterrupted(lastCompletedStep: RemovalStep?)
        /// R21a — a registered domain with no account row. Offers Remove, and nothing else.
        case orphanedLocation
    }

    public let id: String
    /// `nil` only for an orphan: there is no account behind it, which is what makes it one.
    public let email: String?
    public let domainIdentifier: DomainIdentifier
    public let state: State

    public init(
        id: String,
        email: String?,
        domainIdentifier: DomainIdentifier,
        state: State
    ) {
        self.id = id
        self.email = email
        self.domainIdentifier = domainIdentifier
        self.state = state
    }
}

public enum AccountsRowModel {
    /// The union of (a) account rows in the shared store and (b) this provider's registered
    /// domains, in a stable order: accounts by id, then orphans by identifier.
    ///
    /// Note what is deliberately absent: no "current account", no switcher, and no control that
    /// unmounts one account to view another. The domain **is** the sidebar entry, so multi-account
    /// is domain add/remove and never app state.
    public static func rows(
        accounts: [AccountSnapshot],
        domains: [DomainSnapshot]
    ) -> [AccountRow] {
        var domainsByIdentifier: [DomainIdentifier: DomainSnapshot] = [:]
        for domain in domains { domainsByIdentifier[domain.identifier] = domain }

        var rows: [AccountRow] = []
        var claimed: Set<DomainIdentifier> = []

        for account in accounts.sorted(by: { $0.accountID < $1.accountID }) {
            claimed.insert(account.domainIdentifier)
            rows.append(
                AccountRow(
                    id: account.accountID,
                    email: account.email,
                    domainIdentifier: account.domainIdentifier,
                    state: state(for: account, domain: domainsByIdentifier[account.domainIdentifier])
                )
            )
        }

        for domain in domains.sorted(by: { $0.identifier < $1.identifier })
        where !claimed.contains(domain.identifier) {
            rows.append(
                AccountRow(
                    id: domain.identifier.rawValue,
                    email: nil,
                    domainIdentifier: domain.identifier,
                    state: .orphanedLocation
                )
            )
        }

        return rows
    }

    private static func state(
        for account: AccountSnapshot,
        domain: DomainSnapshot?
    ) -> AccountRow.State {
        if case let .removalInterrupted(step) = account.domainState {
            return .removalInterrupted(lastCompletedStep: step)
        }
        if account.connectionState == .signedOut { return .signedOut }
        guard let domain else {
            // No domain and no removal in progress: either the `add` has not run yet or it
            // failed. Both surface as the repair row — the one clause 9 retains the account for.
            return .unregisterable
        }
        if !domain.userEnabled { return .turnedOffInSystemSettings }
        if account.domainState == .unregisterable { return .unregisterable }
        return .syncing
    }
}
