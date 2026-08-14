import Foundation

/// R8 + R24 — launch reconciliation as a pure function.
///
/// This is the whole of clause 8's four-way rule plus clause 24's non-action, and it touches no
/// framework type. That is deliberate: it is a decision table over two lists, and a decision
/// table wants a table test rather than a signed build and a device.
public enum Reconciler {
    /// Decides what to do about every account and every domain, in a stable order.
    ///
    /// Account-driven decisions come first in account-id order, then orphans in identifier order,
    /// so a caller can assert on the whole result rather than on a set.
    public static func reconcile(
        accounts: [AccountSnapshot],
        domains: [DomainSnapshot]
    ) -> [DomainAction] {
        var domainsByIdentifier: [DomainIdentifier: DomainSnapshot] = [:]
        for domain in domains { domainsByIdentifier[domain.identifier] = domain }

        var actions: [DomainAction] = []
        var claimed: Set<DomainIdentifier> = []

        for account in accounts.sorted(by: { $0.accountID < $1.accountID }) {
            let identifier = account.domainIdentifier
            claimed.insert(identifier)
            let domain = domainsByIdentifier[identifier]

            // Clause 21c first, and before anything reads the connection state: an account whose
            // removal failed partway is mid-teardown. Re-adding its domain would produce exactly
            // the domain-with-a-live-token that clause 16's ordering exists to prevent, and it is
            // reachable here because a removal that failed after `removeDomain` leaves an account
            // row with no domain — which is otherwise clause 8's first arm.
            if case .removalInterrupted = account.domainState {
                actions.append(.leaveAlone(identifier, reason: .removalInterrupted))
                continue
            }

            // Clause 16a — sign-out is not removal. The domain stays registered if it is there,
            // and is **not** added if it is not. The second half is the assertion that catches
            // the infinite add loop.
            if account.connectionState == .signedOut {
                actions.append(.leaveAlone(identifier, reason: .signedOut))
                continue
            }

            guard let domain else {
                actions.append(.add(identifier, displayName: account.domainDisplayName))
                continue
            }

            // Clause 24 — before the display-name comparison, because a disabled domain must not
            // be "updated" via re-add either.
            guard domain.userEnabled else {
                actions.append(.leaveAlone(identifier, reason: .userDisabled))
                continue
            }

            if domain.displayName == account.domainDisplayName {
                actions.append(.leaveAlone(identifier, reason: .matched))
            } else {
                actions.append(
                    .updateDisplayName(identifier, displayName: account.domainDisplayName)
                )
            }
        }

        for domain in domains.sorted(by: { $0.identifier < $1.identifier })
        where !claimed.contains(domain.identifier) {
            actions.append(.orphan(domain.identifier))
        }

        return actions
    }
}
