import Foundation
import XCTest

@testable import AppCore

/// AC4b, AC6, AC7, AC8, AC9, AC14 and AC17 against `RecordingDomainManager` — everything the
/// spec's harness preconditions do *not* gate, because none of it registers a real domain.
///
/// The device lane (AC4a, AC5, AC10b, and the rendered sidebar string) is on the plan's manual
/// checklist and is listed in this item's open issues, not silently dropped.
final class DomainCoordinatorTests: XCTestCase {
    private struct Fixture {
        let manager: RecordingDomainManager
        let records: InMemoryAccountRecordStore
        let credentials: InMemoryCredentialStore
        let purge: RecordingDomainPurge
        let coordinator: DomainCoordinator
    }

    private let aliceIdentifier = DomainIdentifier.mint()
    private let bobIdentifier = DomainIdentifier.mint()

    private func aliceRecord(
        connectionState: AccountConnectionState = .connected,
        domainState: AccountDomainState = .healthy
    ) -> AccountRecord {
        AccountRecord(
            accountID: "alice",
            email: "alice@rhodes.gg",
            domainIdentifier: aliceIdentifier,
            connectionState: connectionState,
            domainState: domainState
        )
    }

    private func bobRecord() -> AccountRecord {
        AccountRecord(
            accountID: "bob",
            email: "bob@work.com",
            domainIdentifier: bobIdentifier
        )
    }

    private func makeFixture(
        records: [AccountRecord] = [],
        domains: [DomainSnapshot] = [],
        credentials: [StoredCredential] = []
    ) -> Fixture {
        let manager = RecordingDomainManager(domains: domains)
        let recordStore = InMemoryAccountRecordStore(seed: records)
        let credentialStore = InMemoryCredentialStore(seed: credentials)
        let purge = RecordingDomainPurge()
        return Fixture(
            manager: manager,
            records: recordStore,
            credentials: credentialStore,
            purge: purge,
            coordinator: DomainCoordinator(
                manager: manager,
                records: recordStore,
                credentials: credentialStore,
                purge: purge,
                log: AuthLog(sink: CapturingLogSink())
            )
        )
    }

    private func credential(for account: String) -> StoredCredential {
        StoredCredential(
            accountID: account,
            refreshToken: RefreshToken("refresh-\(account)"),
            accessToken: nil,
            accessTokenExpiry: nil
        )
    }

    // MARK: - AC1/AC6 — registration

    func testRegisteringAnAccountIssuesExactlyOneAddWithTheStoredIdentifier() async throws {
        let fixture = makeFixture(records: [aliceRecord()])
        try await fixture.coordinator.registerDomain(for: "alice")

        XCTAssertEqual(
            fixture.manager.log.calls,
            [.add(aliceIdentifier, displayName: "alice@rhodes.gg")]
        )
        let domains = try await fixture.manager.getDomains()
        XCTAssertEqual(domains.map(\.identifier), [aliceIdentifier])
        XCTAssertEqual(domains.first?.displayName, "alice@rhodes.gg")
    }

    // MARK: - AC4b — the injected FileExists error

    func testAnAddThatFailsWithFileExistsRetainsTheAccountAndMarksItForRepair() async throws {
        let fixture = makeFixture(records: [aliceRecord()])
        fixture.manager.fail(
            .add(aliceIdentifier),
            with: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteFileExistsError)
        )

        // R9 — recoverable, not a crash and not a thrown user-facing error.
        try await fixture.coordinator.registerDomain(for: "alice")

        let record = try XCTUnwrap(fixture.records.record(for: "alice"))
        XCTAssertEqual(record.domainState, .unregisterable)
        XCTAssertEqual(record.connectionState, .connected, "the account row is retained")
    }

    /// AC4b's second half: invoking the repair issues exactly one
    /// `removeDomain(.preserveDownloadedUserData)` followed by exactly one `add` with the same
    /// identifier. Asserted off the recorder's ordered call log, not off a count.
    func testUnregisterableRepairIssuesRemoveThenAddWithTheSameIdentifier() async throws {
        let fixture = makeFixture(records: [aliceRecord(domainState: .unregisterable)])
        fixture.manager.log.reset()

        try await fixture.coordinator.runRepair(
            .unregisterable(aliceIdentifier, displayName: "alice@rhodes.gg")
        )

        XCTAssertEqual(
            fixture.manager.log.calls,
            [
                .removeDomain(aliceIdentifier, mode: .preserveDownloadedUserData),
                .add(aliceIdentifier, displayName: "alice@rhodes.gg"),
            ]
        )
        XCTAssertEqual(try fixture.records.record(for: "alice")?.domainState, .healthy)
    }

    // MARK: - AC17 — orphan repair is the opposite action

    func testOrphanRepairRemovesAndIssuesNoAdd() async throws {
        let stray = DomainIdentifier.mint()
        let fixture = makeFixture(
            domains: [DomainSnapshot(identifier: stray, displayName: "ghost@work.com")]
        )

        try await fixture.coordinator.runRepair(.orphan(stray))

        XCTAssertEqual(
            fixture.manager.log.calls,
            [.removeDomain(stray, mode: .preserveDownloadedUserData)]
        )
        XCTAssertFalse(
            fixture.manager.log.calls.contains { if case .add = $0 { return true } else { return false } },
            "re-adding an orphan produces another orphan plus a second replica directory"
        )
        // Clause 16's note: the orphan path purges too, or it leaves the same corpse.
        XCTAssertEqual(fixture.purge.purgedDomains, [stray.rawValue])
    }

    // MARK: - AC6 / AC7 — the removal call sites

    func testKeepDownloadedFilesIssuesExactlyOnePreserveDownloadedRemoval() async throws {
        let fixture = makeFixture(
            records: [aliceRecord()],
            domains: [DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg")],
            credentials: [credential(for: "alice")]
        )
        let preserved = URL(fileURLWithPath: NSTemporaryDirectory())
        fixture.manager.setPreservedLocation(preserved, for: aliceIdentifier)

        let outcome = try await fixture.coordinator.removeAccount(
            accountID: "alice",
            mode: .preserveDownloadedUserData
        )

        let removals = fixture.manager.log.calls.filter {
            if case .removeDomain = $0 { return true } else { return false }
        }
        XCTAssertEqual(removals, [.removeDomain(aliceIdentifier, mode: .preserveDownloadedUserData)])
        // R17 — a non-`nil` preservedLocation must exist on disk and be readable.
        let location = try XCTUnwrap(outcome.preservedLocation)
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: location.path))
    }

    func testRemoveDownloadedFilesIssuesExactlyOnePreserveDirtyRemoval() async throws {
        let fixture = makeFixture(
            records: [aliceRecord()],
            domains: [DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg")],
            credentials: [credential(for: "alice")]
        )

        _ = try await fixture.coordinator.removeAccount(
            accountID: "alice",
            mode: .preserveDirtyUserData
        )

        let removals = fixture.manager.log.calls.filter {
            if case .removeDomain = $0 { return true } else { return false }
        }
        XCTAssertEqual(removals, [.removeDomain(aliceIdentifier, mode: .preserveDirtyUserData)])
    }

    /// R17 — `preservedLocation` is `_Nullable_result`, so `nil` is a normal outcome. The UI
    /// omits the affordance rather than pointing at a guessed path.
    func testANilPreservedLocationIsANormalOutcome() async throws {
        let fixture = makeFixture(
            records: [aliceRecord()],
            domains: [DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg")]
        )
        let outcome = try await fixture.coordinator.removeAccount(
            accountID: "alice",
            mode: .preserveDownloadedUserData
        )
        XCTAssertNil(outcome.preservedLocation)
    }

    // MARK: - AC8 — the removal is complete, and the other account is untouched

    func testASuccessfulRemovalClearsCredentialRecordAndEveryDomainScopedRow() async throws {
        let fixture = makeFixture(
            records: [aliceRecord(), bobRecord()],
            domains: [
                DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg"),
                DomainSnapshot(identifier: bobIdentifier, displayName: "bob@work.com"),
            ],
            credentials: [credential(for: "alice"), credential(for: "bob")]
        )

        _ = try await fixture.coordinator.removeAccount(
            accountID: "alice",
            mode: .preserveDownloadedUserData
        )

        XCTAssertNil(try fixture.credentials.load(account: "alice"))
        XCTAssertNil(try fixture.records.record(for: "alice"))
        // The purge is the assertion the account record alone cannot make: without it the old
        // rows are unreachable forever, because the next sign-in mints a new identifier.
        XCTAssertEqual(fixture.purge.purgedDomains, [aliceIdentifier.rawValue, aliceIdentifier.rawValue])

        XCTAssertNotNil(try fixture.credentials.load(account: "bob"))
        XCTAssertNotNil(try fixture.records.record(for: "bob"))
        let domains = try await fixture.manager.getDomains()
        XCTAssertEqual(domains.map(\.identifier), [bobIdentifier])
        XCTAssertEqual(domains.first?.isDisconnected, false)
        XCTAssertTrue(
            fixture.manager.log.calls(for: bobIdentifier).isEmpty,
            "removing one account must not touch another's domain"
        )
    }

    /// AC8's injected-failure half, at **every** step in turn: the account row survives, is
    /// marked as needing repair, and records the step reached.
    func testAFailureAtEachStepLeavesTheAccountMarkedWithTheStepItReached() async throws {
        let cases: [(RemovalStep, RemovalStep?)] = [
            (.tombstone, nil),
            (.disconnect, .tombstone),
            (.removeDomain, .disconnect),
            (.deleteCredential, .removeDomain),
            (.purgeStore, .deleteCredential),
            (.deleteAccountRecord, .purgeStore),
        ]
        let injected = NSError(domain: "test", code: 1)

        for (failing, expectedLastCompleted) in cases {
            let manager = RecordingDomainManager(
                domains: [
                    DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg")
                ]
            )
            let records = FailableAccountRecordStore(seed: [aliceRecord()])
            let credentials = FailableCredentialStore(seed: [credential(for: "alice")])
            let purge = RecordingDomainPurge()
            let coordinator = DomainCoordinator(
                manager: manager,
                records: records,
                credentials: credentials,
                purge: purge,
                log: AuthLog(sink: CapturingLogSink())
            )

            switch failing {
            case .tombstone: purge.setFailure(injected, fromCall: 0)
            case .disconnect: manager.fail(.disconnect(aliceIdentifier), with: injected)
            case .removeDomain: manager.fail(.removeDomain(aliceIdentifier), with: injected)
            case .deleteCredential: credentials.deleteFailure = injected
            case .purgeStore: purge.setFailure(injected, fromCall: 1)
            case .deleteAccountRecord: records.deleteFailure = injected
            }

            do {
                _ = try await coordinator.removeAccount(
                    accountID: "alice",
                    mode: .preserveDownloadedUserData
                )
                XCTFail("removal should have failed at \(failing.rawValue)")
            } catch {
                let record = try XCTUnwrap(
                    records.record(for: "alice"),
                    "a failed removal must leave the account row, not half-delete it"
                )
                XCTAssertEqual(
                    record.domainState,
                    .removalInterrupted(lastCompletedStep: expectedLastCompleted),
                    "failing at \(failing.rawValue) must record \(String(describing: expectedLastCompleted))"
                )
                // And the recorded step is exactly what repair resumes from — a suffix, never a
                // restart.
                XCTAssertEqual(
                    RepairPlanner.plan(
                        for: .removalInterrupted(
                            aliceIdentifier,
                            lastCompletedStep: expectedLastCompleted
                        )
                    ),
                    .resumeRemoval(
                        aliceIdentifier,
                        steps: RemovalSequence.remainingSteps(after: expectedLastCompleted)
                    )
                )
            }
        }
    }

    /// AC8's sharpest clause, and the one nothing else asserts: a failure **after**
    /// `removeDomain` issues no further `add` before the token and rows are gone.
    func testResumingAfterRemoveDomainIssuesNoAdd() async throws {
        var interrupted = aliceRecord(
            domainState: .removalInterrupted(lastCompletedStep: .removeDomain)
        )
        interrupted.connectionState = .connected
        let fixture = makeFixture(
            records: [interrupted],
            credentials: [credential(for: "alice")]
        )

        _ = try await fixture.coordinator.resumeRemoval(accountID: "alice")

        XCTAssertTrue(
            fixture.manager.log.calls.isEmpty,
            "the remaining suffix is credential, purge, record — no framework call at all: \(fixture.manager.log.calls)"
        )
        XCTAssertNil(try fixture.credentials.load(account: "alice"))
        XCTAssertNil(try fixture.records.record(for: "alice"))
        XCTAssertEqual(fixture.purge.purgedDomains, [aliceIdentifier.rawValue])
    }

    // MARK: - AC9 — per-account isolation

    func testDisconnectingOneAccountLeavesTheOtherConnected() async throws {
        let fixture = makeFixture(
            records: [aliceRecord(), bobRecord()],
            domains: [
                DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg"),
                DomainSnapshot(identifier: bobIdentifier, displayName: "bob@work.com"),
            ]
        )

        try await fixture.coordinator.disconnectForSignOut(accountID: "alice")
        var domains = try await fixture.manager.getDomains()
        XCTAssertEqual(domains.first { $0.identifier == aliceIdentifier }?.isDisconnected, true)
        XCTAssertEqual(domains.first { $0.identifier == bobIdentifier }?.isDisconnected, false)
        XCTAssertTrue(fixture.manager.log.calls(for: bobIdentifier).isEmpty)

        try await fixture.coordinator.reconnectAfterSignIn(accountID: "alice")
        domains = try await fixture.manager.getDomains()
        XCTAssertEqual(domains.first { $0.identifier == aliceIdentifier }?.isDisconnected, false)
    }

    // MARK: - AC14 — sign-out is not removal

    func testSignOutDisconnectsAndNeverRemoves() async throws {
        let fixture = makeFixture(
            records: [aliceRecord(), bobRecord()],
            domains: [
                DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg"),
                DomainSnapshot(identifier: bobIdentifier, displayName: "bob@work.com"),
            ]
        )

        try await fixture.coordinator.disconnectForSignOut(accountID: "alice")

        XCTAssertEqual(fixture.manager.log.calls, [.disconnect(aliceIdentifier)])
        XCTAssertFalse(
            fixture.manager.log.calls.contains {
                if case .removeDomain = $0 { return true } else { return false }
            }
        )
        XCTAssertTrue(fixture.purge.purgedDomains.isEmpty, "sign-out never purges (clause 16a)")
        XCTAssertNotNil(try fixture.records.record(for: "alice"), "the account row survives")
    }

    /// The whole of AC14 through the reconciler as well: after sign-out, a launch pass issues no
    /// framework call for that account at all.
    func testALaunchAfterSignOutIssuesNoAddForTheSignedOutAccount() async throws {
        let fixture = makeFixture(
            records: [aliceRecord(connectionState: .signedOut)],
            domains: [
                DomainSnapshot(
                    identifier: aliceIdentifier,
                    displayName: "alice@rhodes.gg",
                    isDisconnected: true
                )
            ]
        )

        let actions = try await fixture.coordinator.reconcileOnLaunch()

        XCTAssertEqual(actions, [.leaveAlone(aliceIdentifier, reason: .signedOut)])
        XCTAssertEqual(fixture.manager.log.calls, [.getDomains])
    }

    // MARK: - AC15 — a disabled domain is not touched

    func testALaunchIssuesNoCallForADomainTurnedOffInSystemSettings() async throws {
        let fixture = makeFixture(
            records: [aliceRecord()],
            domains: [
                DomainSnapshot(
                    identifier: aliceIdentifier,
                    displayName: "stale@rhodes.gg",
                    userEnabled: false
                )
            ]
        )

        let actions = try await fixture.coordinator.reconcileOnLaunch()

        XCTAssertEqual(actions, [.leaveAlone(aliceIdentifier, reason: .userDisabled)])
        XCTAssertTrue(fixture.manager.log.calls(for: aliceIdentifier).isEmpty)
        XCTAssertEqual(
            try fixture.records.record(for: "alice")?.domainState,
            .healthy,
            "a switch we cannot flip is not a repair state"
        )
    }

    // MARK: - R7 — reconciliation reads before it writes

    func testLaunchAlwaysReadsDomainsBeforeAnyAdd() async throws {
        let fixture = makeFixture(records: [aliceRecord()])
        _ = try await fixture.coordinator.reconcileOnLaunch()
        XCTAssertEqual(
            fixture.manager.log.calls,
            [.getDomains, .add(aliceIdentifier, displayName: "alice@rhodes.gg")],
            "`add` is never called unconditionally (R7)"
        )
    }

    /// R10/R22 — one account's failed registration must not stop another's. A launch loop that
    /// rethrows on the first error couples two accounts that the product insists are independent.
    func testAFailedAddForOneAccountStillRegistersTheOther() async throws {
        let fixture = makeFixture(records: [aliceRecord(), bobRecord()])
        fixture.manager.fail(.add(aliceIdentifier), with: NSError(domain: "transient", code: 7))

        _ = try await fixture.coordinator.reconcileOnLaunch()

        let registered = try await fixture.manager.getDomains().map(\.identifier)
        XCTAssertEqual(
            registered,
            [bobIdentifier],
            "B must be registered even though A's add failed"
        )
    }
}
