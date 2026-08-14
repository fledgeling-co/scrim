import XCTest

@testable import AppCore

/// AC5 and AC6 — pause and resume, per domain, with per-domain outcomes.
///
/// The two **zero** assertions are the point of AC5, not an addendum: a global Resume over every
/// registered domain is the natural implementation and it is the wrong one. SCR-0004 clause 16a
/// leaves a signed-out account registered and disconnected, so reconnecting it wakes a token-less
/// extension into the authentication-failing state; clause 24 forbids `reconnect` on a domain the
/// user disabled in System Settings, which we cannot write anyway.
final class PauseControllerTests: XCTestCase {
    func testPauseDisconnectsEveryEligibleDomainOnceWithTheReasonFinderShows() async {
        let manager = RecordingDomainManager(domains: [
            MenuBarFixtures.domain("a"),
            MenuBarFixtures.domain("b"),
        ])
        let controller = PauseController(manager: manager)
        let outcome = await controller.pause(accounts: [
            MenuBarFixtures.account("a"),
            MenuBarFixtures.account("b"),
        ])

        XCTAssertEqual(
            manager.disconnectCalls,
            [
                .disconnect(domainID: "a", reason: "Paused by you in Scrim"),
                .disconnect(domainID: "b", reason: "Paused by you in Scrim"),
            ]
        )
        XCTAssertTrue(manager.reconnectCalls.isEmpty)
        XCTAssertEqual(outcome.failures, [])
        XCTAssertFalse(outcome.isPartial)
    }

    func testResumeReconnectsEveryEligibleDomainOnce() async {
        let manager = RecordingDomainManager(domains: [MenuBarFixtures.domain("a")])
        let controller = PauseController(manager: manager)
        _ = await controller.resume(accounts: [MenuBarFixtures.account("a")])

        XCTAssertEqual(manager.reconnectCalls, [.reconnect(domainID: "a")])
    }

    /// The first zero: a signed-out account is registered and disconnected, and must not be woken.
    func testResumeIssuesZeroCallsForASignedOutAccount() async {
        let manager = RecordingDomainManager(domains: [
            MenuBarFixtures.domain("a"),
            MenuBarFixtures.domain("out"),
        ])
        let controller = PauseController(manager: manager)
        let outcome = await controller.resume(accounts: [
            MenuBarFixtures.account("a"),
            MenuBarFixtures.account("out", state: .signedOut),
        ])

        XCTAssertEqual(manager.reconnectCalls, [.reconnect(domainID: "a")])
        XCTAssertEqual(
            manager.calls.filter { $0 == .reconnect(domainID: "out") }.count,
            0,
            "reconnecting a signed-out account wakes a token-less extension"
        )
        XCTAssertEqual(outcome.skipped.map(\.domainID), ["out"])
    }

    /// The second zero: the System Settings switch is not ours to fight.
    func testResumeIssuesZeroCallsForAUserDisabledDomain() async {
        let manager = RecordingDomainManager(domains: [
            MenuBarFixtures.domain("a"),
            MenuBarFixtures.domain("off", userEnabled: false),
        ])
        let controller = PauseController(manager: manager)
        _ = await controller.resume(accounts: [
            MenuBarFixtures.account("a"),
            MenuBarFixtures.account("off"),
        ])

        XCTAssertEqual(manager.reconnectCalls, [.reconnect(domainID: "a")])
        XCTAssertEqual(manager.calls.filter { $0 == .reconnect(domainID: "off") }.count, 0)
    }

    func testPauseIssuesZeroCallsForTheSameTwoExclusions() async {
        let manager = RecordingDomainManager(domains: [
            MenuBarFixtures.domain("out"),
            MenuBarFixtures.domain("off", userEnabled: false),
        ])
        let controller = PauseController(manager: manager)
        _ = await controller.pause(accounts: [
            MenuBarFixtures.account("out", state: .signedOut),
            MenuBarFixtures.account("off"),
        ])
        XCTAssertEqual(manager.disconnectCalls, [])
    }

    // MARK: - AC6

    func testAPartialPauseNamesTheStillRunningDomainAndScopesTheRetryToIt() async {
        let manager = RecordingDomainManager(
            domains: [MenuBarFixtures.domain("a"), MenuBarFixtures.domain("b", displayName: "Work")],
            failingDomains: ["b"]
        )
        let controller = PauseController(manager: manager)
        let outcome = await controller.pause(accounts: [
            MenuBarFixtures.account("a"),
            MenuBarFixtures.account("b"),
        ])

        XCTAssertTrue(outcome.isPartial)
        XCTAssertEqual(outcome.retryTargets, ["b"])
        XCTAssertEqual(outcome.affectedDomainNames, ["Work"])

        // And the status the derivation produces for that shape is `error`, not `paused`.
        let inputs = [
            DomainInput(
                domain: MenuBarFixtures.domain("a", isDisconnected: true),
                connectionState: .connected
            ),
            DomainInput(
                domain: MenuBarFixtures.domain("b", displayName: "Work"),
                connectionState: .connected,
                pauseFailed: true
            ),
        ]
        XCTAssertEqual(StatusDerivation.status(for: inputs, now: Date()), .error)
    }

    func testRetryTouchesOnlyTheNamedDomains() async {
        let manager = RecordingDomainManager(
            domains: [MenuBarFixtures.domain("a"), MenuBarFixtures.domain("b")],
            failingDomains: ["b"]
        )
        let controller = PauseController(manager: manager)
        let first = await controller.pause(accounts: [
            MenuBarFixtures.account("a"),
            MenuBarFixtures.account("b"),
        ])
        let retry = await controller.retry(
            .pause,
            domainIDs: first.retryTargets,
            accounts: [MenuBarFixtures.account("a"), MenuBarFixtures.account("b")]
        )

        XCTAssertEqual(retry.outcomes.map(\.domainID), ["b"])
        XCTAssertEqual(
            manager.disconnectCalls.filter { $0 == .disconnect(domainID: "a", reason: PauseReason.userInitiated) }.count,
            1,
            "the domain that already stopped must not be disconnected twice"
        )
    }

    func testAFailureFetchingDomainsIsReportedRatherThanSwallowed() async {
        let manager = RecordingDomainManager(domains: [], domainsThrows: true)
        let controller = PauseController(manager: manager)
        let outcome = await controller.pause(accounts: [])
        XCTAssertEqual(outcome.outcomes, [])
        XCTAssertEqual(manager.disconnectCalls, [])
        XCTAssertTrue(
            outcome.couldNotListDomains,
            "a Pause that quietly does nothing is worse than one that says why"
        )
    }

    func testTheReasonStringIsTheOneFinderDisplays() {
        XCTAssertEqual(PauseReason.userInitiated, "Paused by you in Scrim")
    }
}
