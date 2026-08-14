import Foundation

/// R23 — a domain Scrim registered that no longer has an account row behind it.
public struct StaleLocation: Sendable, Equatable, Identifiable {
    public var id: DomainIdentifier { identifier }
    public let identifier: DomainIdentifier
    public let displayName: String

    public init(identifier: DomainIdentifier, displayName: String) {
        self.identifier = identifier
        self.displayName = displayName
    }
}

/// R23 — the launch sweep.
///
/// **This is not a second mechanism.** SCR-0004's reconciler already classifies a registered
/// domain with no account row as `.orphan`, and its `RepairPlanner` already answers that with
/// `.removeOrphan` — remove and purge, and **no re-add**, because re-adding an orphan recreates a
/// sidebar entry with no account behind it and a second replica directory alongside. This type
/// surfaces those decisions at launch; it does not make new ones.
///
/// Deriving the list from `Reconciler.reconcile` rather than diffing the two lists again is the
/// whole point. A second diff is a second place for "what counts as an orphan" to be decided, and
/// the two would drift the first time a state like `removalInterrupted` is added — an account
/// mid-teardown has no domain, not a domain with no account, and only one of the two readings
/// gets that right.
public enum OrphanSweep {
    public static func staleLocations(
        domains: [DomainSnapshot],
        accounts: [AccountSnapshot]
    ) -> [StaleLocation] {
        let byIdentifier = Dictionary(domains.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a })
        return Reconciler.reconcile(accounts: accounts, domains: domains)
            .compactMap { action in
                guard case let .orphan(identifier) = action else { return nil }
                guard let domain = byIdentifier[identifier] else { return nil }
                return StaleLocation(identifier: identifier, displayName: domain.displayName)
            }
    }
}

/// R23 — the launch-time surface and its one action.
///
/// - Composition: host
///
/// `getDomains()` returns this app's own domains: `NSFileProviderManager.domains()` is scoped to
/// the calling provider, and `DomainSnapshot.init(domain:)` additionally returns `nil` for any
/// identifier we could not have minted. Another provider's domains are therefore never in the
/// list this sweeps, which is what R23's second sentence asks for — it is a property of where the
/// list comes from rather than a filter someone has to remember to apply.
public actor LaunchOrphanSweep {
    private let manager: DomainManaging
    private let records: AccountRecordStore
    private let coordinator: DomainCoordinator

    public init(
        manager: DomainManaging,
        records: AccountRecordStore,
        coordinator: DomainCoordinator
    ) {
        self.manager = manager
        self.records = records
        self.coordinator = coordinator
    }

    public func staleLocations() async throws -> [StaleLocation] {
        let domains = try await manager.getDomains()
        let accounts = try records.allRecords().map(AccountSnapshot.init(record:))
        return OrphanSweep.staleLocations(domains: domains, accounts: accounts)
    }

    /// R23 — the Remove action, and it is SCR-0004 clause 21a's, called by name.
    ///
    /// It issues **no `add`**. That is the defect SCR-0004's out-of-family review found in its own
    /// original clause 21, and the reason this method delegates rather than composing a removal of
    /// its own: a second removal path would have to re-derive "and no re-add" from the same
    /// reasoning, and would be one edit away from getting it wrong.
    public func remove(_ stale: StaleLocation) async throws {
        try await coordinator.runRepair(.orphan(stale.identifier))
    }
}
