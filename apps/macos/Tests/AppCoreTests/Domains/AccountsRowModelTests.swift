import Foundation
import XCTest

@testable import AppCore

/// R23 — Settings → Accounts and the menu-bar popover render the **union** of account rows and
/// registered domains.
///
/// The reason is the whole test: `NSFileWriteFileExistsError` is precisely the case where the
/// domain is *not* registered, so a screen built from `getDomains` alone could never show the row
/// that offers the repair, and the account row clause 9 goes to the trouble of retaining would be
/// invisible on both surfaces that are supposed to offer it.
final class AccountsRowModelTests: XCTestCase {
    private let aliceIdentifier = DomainIdentifier.mint()
    private let bobIdentifier = DomainIdentifier.mint()

    private func alice(
        connectionState: AccountConnectionState = .connected,
        domainState: AccountDomainState = .healthy
    ) -> AccountSnapshot {
        AccountSnapshot(
            accountID: "alice",
            email: "alice@rhodes.gg",
            domainIdentifier: aliceIdentifier,
            connectionState: connectionState,
            domainState: domainState
        )
    }

    func testAMatchedAccountAndDomainIsTheOrdinaryRow() {
        let rows = AccountsRowModel.rows(
            accounts: [alice()],
            domains: [DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg")]
        )
        XCTAssertEqual(rows.map(\.state), [.syncing])
        XCTAssertEqual(rows.map(\.email), ["alice@rhodes.gg"])
    }

    /// The row that could not exist if the surface read only `getDomains`.
    func testAnAccountWithNoRegisteredDomainStillGetsARow() {
        let rows = AccountsRowModel.rows(
            accounts: [alice(domainState: .unregisterable)],
            domains: []
        )
        XCTAssertEqual(rows.map(\.state), [.unregisterable])
        XCTAssertEqual(rows.first?.domainIdentifier, aliceIdentifier)
    }

    func testASignedOutAccountKeepsItsRowAndItsDomain() {
        let rows = AccountsRowModel.rows(
            accounts: [alice(connectionState: .signedOut)],
            domains: [
                DomainSnapshot(
                    identifier: aliceIdentifier,
                    displayName: "alice@rhodes.gg",
                    isDisconnected: true
                )
            ]
        )
        XCTAssertEqual(rows.map(\.state), [.signedOut])
    }

    func testADisabledDomainReadsAsTurnedOffRatherThanBroken() {
        let rows = AccountsRowModel.rows(
            accounts: [alice()],
            domains: [
                DomainSnapshot(
                    identifier: aliceIdentifier,
                    displayName: "alice@rhodes.gg",
                    userEnabled: false
                )
            ]
        )
        XCTAssertEqual(rows.map(\.state), [.turnedOffInSystemSettings])
    }

    func testADomainWithNoAccountIsAnOrphanRowWithNoEmail() {
        let stray = DomainIdentifier.mint()
        let rows = AccountsRowModel.rows(
            accounts: [alice()],
            domains: [
                DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg"),
                DomainSnapshot(identifier: stray, displayName: "ghost@work.com"),
            ]
        )
        XCTAssertEqual(rows.map(\.state), [.syncing, .orphanedLocation])
        XCTAssertNil(rows.last?.email)
    }

    func testAnInterruptedRemovalCarriesTheStepItReached() {
        let rows = AccountsRowModel.rows(
            accounts: [
                alice(domainState: .removalInterrupted(lastCompletedStep: .removeDomain))
            ],
            domains: []
        )
        XCTAssertEqual(rows.map(\.state), [.removalInterrupted(lastCompletedStep: .removeDomain)])
    }

    /// Two accounts, two rows, and nothing anywhere that names one of them as current. The domain
    /// *is* the sidebar entry, so multi-account is add and remove, never app state.
    func testTwoAccountsProduceTwoIndependentRows() {
        let bob = AccountSnapshot(
            accountID: "bob",
            email: "bob@work.com",
            domainIdentifier: bobIdentifier
        )
        let rows = AccountsRowModel.rows(
            accounts: [alice(), bob],
            domains: [
                DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg"),
                DomainSnapshot(identifier: bobIdentifier, displayName: "bob@work.com"),
            ]
        )
        XCTAssertEqual(rows.map(\.id), ["alice", "bob"])
        XCTAssertEqual(rows.map(\.state), [.syncing, .syncing])
    }
}
