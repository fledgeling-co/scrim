import XCTest

@testable import AppCore

/// R23, AC15 — the launch sweep.
///
/// The assertion the plan singles out is the **absence of an `add`**: re-adding an orphan
/// recreates a sidebar entry with no account behind it and a second replica directory alongside
/// it, which is the defect an out-of-family review found in SCR-0004's original clause 21.
final class OrphanSweepTests: XCTestCase {
    private func identifier(_ raw: String) throws -> DomainIdentifier {
        try XCTUnwrap(DomainIdentifier(rawValue: raw))
    }

    private func account(
        _ accountID: String,
        _ identifier: DomainIdentifier,
        email: String = "luke@rhodes.gg"
    ) -> AccountRecord {
        AccountRecord(accountID: accountID, email: email, domainIdentifier: identifier)
    }

    private func sweep(
        manager: DomainManaging,
        records: AccountRecordStore
    ) -> LaunchOrphanSweep {
        LaunchOrphanSweep(
            manager: manager,
            records: records,
            coordinator: DomainCoordinator(
                manager: manager,
                records: records,
                credentials: InMemoryCredentialStore(),
                purge: RecordingDomainPurge(),
                log: AuthLog(sink: CapturingLogSink())
            )
        )
    }

    // MARK: - AC15 — what is listed

    func testADomainWithNoAccountRowIsListedAndOneWithAnAccountIsNot() async throws {
        let orphaned = try identifier("11111111-1111-4111-8111-111111111111")
        let live = try identifier("22222222-2222-4222-8222-222222222222")

        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: orphaned, displayName: "old@rhodes.gg"),
            DomainSnapshot(identifier: live, displayName: "luke@rhodes.gg"),
        ])
        let records = InMemoryAccountRecordStore(seed: [account("account-a", live)])

        let stale = try await sweep(manager: manager, records: records).staleLocations()

        XCTAssertEqual(stale.map(\.identifier), [orphaned])
        XCTAssertEqual(stale.first?.displayName, "old@rhodes.gg")
    }

    /// The control: with an account behind every domain, the list is empty — so a sweep that
    /// listed everything would fail here rather than reading as a very thorough one.
    func testNothingIsListedWhenEveryDomainHasAnAccount() async throws {
        let live = try identifier("22222222-2222-4222-8222-222222222222")
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: live, displayName: "luke@rhodes.gg")
        ])
        let records = InMemoryAccountRecordStore(seed: [account("account-a", live)])

        let stale = try await sweep(manager: manager, records: records).staleLocations()
        XCTAssertEqual(stale, [])
    }

    /// An account mid-teardown has no domain; that is not a domain with no account. The two read
    /// the same to a naive diff and are opposite states, which is why the sweep derives its list
    /// from SCR-0004's reconciler rather than diffing the lists again.
    func testAnInterruptedRemovalIsNotAStaleLocation() async throws {
        let torn = try identifier("33333333-3333-4333-8333-333333333333")
        var record = account("account-a", torn)
        record.domainState = .removalInterrupted(lastCompletedStep: .removeDomain)

        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: torn, displayName: "luke@rhodes.gg")
        ])
        let stale = try await sweep(
            manager: manager,
            records: InMemoryAccountRecordStore(seed: [record])
        ).staleLocations()

        XCTAssertEqual(stale, [], "an account still exists for this domain; it is mid-teardown")
    }

    /// A signed-out account keeps its domain and its row (clause 16a). Listing it as stale would
    /// offer to remove a location the user is about to sign back into.
    func testASignedOutAccountsDomainIsNotStale() async throws {
        let id = try identifier("44444444-4444-4444-8444-444444444444")
        var record = account("account-a", id)
        record.connectionState = .signedOut

        let stale = try await sweep(
            manager: RecordingDomainManager(domains: [
                DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
            ]),
            records: InMemoryAccountRecordStore(seed: [record])
        ).staleLocations()

        XCTAssertEqual(stale, [])
    }

    // MARK: - The action

    /// **The assertion that matters**: the sweep's Remove issues clause 21a's remove-only action
    /// and **no `add`**.
    func testRemovingAStaleLocationIssuesARemovalAndNoAdd() async throws {
        let orphaned = try identifier("11111111-1111-4111-8111-111111111111")
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: orphaned, displayName: "old@rhodes.gg")
        ])
        let records = InMemoryAccountRecordStore()
        let purge = RecordingDomainPurge()
        let sweep = LaunchOrphanSweep(
            manager: manager,
            records: records,
            coordinator: DomainCoordinator(
                manager: manager,
                records: records,
                credentials: InMemoryCredentialStore(),
                purge: purge,
                log: AuthLog(sink: CapturingLogSink())
            )
        )

        let stale = try await sweep.staleLocations()
        try await sweep.remove(try XCTUnwrap(stale.first))

        XCTAssertEqual(
            manager.log.calls(for: orphaned),
            [.removeDomain(orphaned, mode: .preserveDownloadedUserData)],
            "one removal, keeping downloaded content, and nothing else — no add"
        )
        XCTAssertEqual(
            purge.purgedDomains,
            [orphaned.rawValue],
            "an orphan removed without a purge leaves the same row corpse behind"
        )
        let remaining = try await manager.getDomains()
        XCTAssertEqual(remaining, [])
    }

    /// The planner behind it, asserted directly so the sweep's delegation is checkable without
    /// running the whole coordinator: SCR-0004 answers an orphan with `removeOrphan` and nothing
    /// else can change that without this failing.
    func testTheRepairPlannerAnswersAnOrphanWithRemoveOnly() throws {
        let id = try identifier("11111111-1111-4111-8111-111111111111")
        XCTAssertEqual(RepairPlanner.plan(for: .orphan(id)), .removeOrphan(id))
    }

    // MARK: - The pure half

    func testTheStaleListIsDerivedFromTheReconcilersOrphanDecisions() throws {
        let orphaned = try identifier("11111111-1111-4111-8111-111111111111")
        let live = try identifier("22222222-2222-4222-8222-222222222222")
        let domains = [
            DomainSnapshot(identifier: orphaned, displayName: "old@rhodes.gg"),
            DomainSnapshot(identifier: live, displayName: "luke@rhodes.gg"),
        ]
        let accounts = [
            AccountSnapshot(
                accountID: "account-a",
                email: "luke@rhodes.gg",
                domainIdentifier: live
            )
        ]

        let fromReconciler = Reconciler.reconcile(accounts: accounts, domains: domains)
            .compactMap { action -> DomainIdentifier? in
                if case let .orphan(id) = action { return id }
                return nil
            }
        XCTAssertEqual(
            OrphanSweep.staleLocations(domains: domains, accounts: accounts).map(\.identifier),
            fromReconciler,
            "one code path, not two"
        )
    }
}
