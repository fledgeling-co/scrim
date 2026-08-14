import Foundation
import XCTest

@testable import AppCore

/// AC1–AC3, AC5's shape, AC14 and AC15 — clause 8's four arms and clause 24's non-action, as a
/// decision table.
///
/// None of this needs a device, a signed build or a registered domain: it is a pure function of
/// two lists, which is the whole reason `Reconciler` is one.
final class ReconcilerTests: XCTestCase {
    private let aliceIdentifier = DomainIdentifier.mint()
    private let bobIdentifier = DomainIdentifier.mint()

    private func alice(
        connectionState: AccountConnectionState = .connected,
        domainState: AccountDomainState = .healthy,
        email: String = "alice@rhodes.gg"
    ) -> AccountSnapshot {
        AccountSnapshot(
            accountID: "alice",
            email: email,
            domainIdentifier: aliceIdentifier,
            connectionState: connectionState,
            domainState: domainState
        )
    }

    private func bob() -> AccountSnapshot {
        AccountSnapshot(accountID: "bob", email: "bob@work.com", domainIdentifier: bobIdentifier)
    }

    // MARK: - AC1 / AC2

    func testAnAccountWithNoDomainIsAdded() {
        let actions = Reconciler.reconcile(accounts: [alice()], domains: [])
        XCTAssertEqual(actions, [.add(aliceIdentifier, displayName: "alice@rhodes.gg")])
    }

    /// AC2 — a second account produces a second domain, and the first identifier is unchanged.
    /// No arm of the table deregisters one domain as a side effect of adding another.
    func testASecondAccountAddsASecondDomainAndLeavesTheFirstAlone() {
        let actions = Reconciler.reconcile(
            accounts: [alice(), bob()],
            domains: [DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg")]
        )
        XCTAssertEqual(
            actions,
            [
                .leaveAlone(aliceIdentifier, reason: .matched),
                .add(bobIdentifier, displayName: "bob@work.com"),
            ]
        )
    }

    // MARK: - AC3

    func testRelaunchWithBothDomainsRegisteredIssuesNothing() {
        let actions = Reconciler.reconcile(
            accounts: [alice(), bob()],
            domains: [
                DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg"),
                DomainSnapshot(identifier: bobIdentifier, displayName: "bob@work.com"),
            ]
        )
        XCTAssertEqual(
            actions,
            [
                .leaveAlone(aliceIdentifier, reason: .matched),
                .leaveAlone(bobIdentifier, reason: .matched),
            ]
        )
    }

    // MARK: - AC5's decision half (the experiment itself is a device test)

    /// The *decision* is assertable here; whether `addDomain` actually updates a live domain
    /// rather than throwing `NSFileWriteFileExistsError` is AC5, and it cannot be faked against a
    /// double — a doubled version would assert our own assumption back at us.
    func testAChangedEmailReAddsTheSameIdentifier() {
        let actions = Reconciler.reconcile(
            accounts: [alice(email: "alice@newdomain.gg")],
            domains: [DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg")]
        )
        XCTAssertEqual(
            actions,
            [.updateDisplayName(aliceIdentifier, displayName: "alice@newdomain.gg")]
        )
    }

    // MARK: - Orphans

    func testADomainWithNoAccountIsAnOrphanAndIsNotRemovedHere() {
        let stray = DomainIdentifier.mint()
        let actions = Reconciler.reconcile(
            accounts: [alice()],
            domains: [
                DomainSnapshot(identifier: aliceIdentifier, displayName: "alice@rhodes.gg"),
                DomainSnapshot(identifier: stray, displayName: "ghost@work.com"),
            ]
        )
        XCTAssertEqual(
            actions,
            [.leaveAlone(aliceIdentifier, reason: .matched), .orphan(stray)]
        )
    }

    // MARK: - AC14 — sign-out is not removal, and must not become an add loop

    func testASignedOutAccountKeepsItsDomainAndIsNotAnOrphan() {
        let actions = Reconciler.reconcile(
            accounts: [alice(connectionState: .signedOut)],
            domains: [
                DomainSnapshot(
                    identifier: aliceIdentifier,
                    displayName: "alice@rhodes.gg",
                    isDisconnected: true
                )
            ]
        )
        XCTAssertEqual(actions, [.leaveAlone(aliceIdentifier, reason: .signedOut)])
    }

    /// The assertion that catches the infinite add loop: a signed-out account with **no** domain
    /// is still not added. Deregister-and-keep-the-row would otherwise re-register on every
    /// launch — which is not an orphan, it is an add on every start of the app.
    func testReconciliationAfterSignOutIssuesNoAdd() {
        let actions = Reconciler.reconcile(
            accounts: [alice(connectionState: .signedOut)],
            domains: []
        )
        XCTAssertEqual(actions, [.leaveAlone(aliceIdentifier, reason: .signedOut)])
        XCTAssertFalse(
            actions.contains { if case .add = $0 { return true } else { return false } }
        )
    }

    // MARK: - AC15 — userEnabled == NO

    func testADisabledDomainIsLeftAloneAndNotEvenReAddedToUpdateItsName() {
        let actions = Reconciler.reconcile(
            // A changed email as well, so this also proves clause 24 beats clause 8's update arm
            // rather than merely coinciding with it.
            accounts: [alice(email: "alice@newdomain.gg")],
            domains: [
                DomainSnapshot(
                    identifier: aliceIdentifier,
                    displayName: "alice@rhodes.gg",
                    userEnabled: false
                )
            ]
        )
        XCTAssertEqual(actions, [.leaveAlone(aliceIdentifier, reason: .userDisabled)])
    }

    // MARK: - Interrupted removal

    /// The dangerous arm. An account whose removal failed after `removeDomain` has a row and no
    /// domain, which is clause 8's first arm read literally — and re-adding it produces exactly
    /// the domain-with-a-live-token that clause 16's ordering exists to prevent.
    func testAnAccountWithAnInterruptedRemovalIsNeverReAdded() {
        let actions = Reconciler.reconcile(
            accounts: [
                alice(domainState: .removalInterrupted(lastCompletedStep: .removeDomain))
            ],
            domains: []
        )
        XCTAssertEqual(actions, [.leaveAlone(aliceIdentifier, reason: .removalInterrupted)])
    }
}
