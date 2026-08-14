import XCTest

@testable import AppCore

/// AC11 plus the two fixtures the out-of-family review added (Finding 4).
///
/// Clause 4's whole correction is that derivation is **per domain first, then aggregated**. A single
/// precedence chain over merged inputs let one signed-out account hide the other's syncing or error,
/// and left the signed-out account's still-registered disconnected domain tripping "any domain
/// disconnected" so the working account read as paused.
final class StatusDerivationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_760_000_000)

    private func input(
        _ identifier: String,
        state: AccountConnectionState? = .connected,
        disconnected: Bool = false,
        userEnabled: Bool = true,
        fault: Bool = false,
        pauseFailed: Bool = false,
        inFlight: Bool = false,
        completedAt: Date? = nil
    ) -> DomainInput {
        DomainInput(
            domain: MenuBarFixtures.domain(
                identifier,
                isDisconnected: disconnected,
                userEnabled: userEnabled
            ),
            connectionState: state,
            hasFaultRows: fault,
            pauseFailed: pauseFailed,
            progress: inFlight
                ? [
                    MenuBarFixtures.readout(
                        id: "\(identifier)#downloading",
                        domainID: identifier,
                        isFinished: false,
                        total: 100,
                        completed: 10,
                        at: now
                    )
                ]
                : [
                    MenuBarFixtures.readout(
                        id: "\(identifier)#downloading",
                        domainID: identifier,
                        isFinished: true,
                        total: 1,
                        completed: 1,
                        at: now
                    )
                ],
            lastCompletedAt: completedAt
        )
    }

    private func status(_ inputs: [DomainInput], at date: Date? = nil) -> StatusItemState {
        StatusDerivation.status(for: inputs, now: date ?? now)
    }

    // MARK: - AC11

    func testSyncingWithAnErrorRowResolvesToError() {
        XCTAssertEqual(status([input("a", fault: true, inFlight: true)]), .error)
    }

    func testSignedOutWithAnErrorResolvesToSignedOut() {
        // The only domain is signed out, so there is no eligible domain at all.
        XCTAssertEqual(status([input("a", state: .signedOut, fault: true)]), .signedOut)
    }

    func testCompleteHoldsThenDecaysToIdleOnTheTimer() {
        let finished = now.addingTimeInterval(-1)
        XCTAssertEqual(status([input("a", completedAt: finished)]), .complete)

        let afterHold = now.addingTimeInterval(StatusDerivation.defaultCompleteHoldSeconds + 1)
        XCTAssertEqual(status([input("a", completedAt: finished)], at: afterHold), .idle)
    }

    // MARK: - Finding 4: the multi-account fixtures

    func testOneSignedOutAccountDoesNotHideTheOtherSyncing() {
        // SCR-0004 16a leaves the signed-out account registered and disconnected, which is exactly
        // what used to make the working account read as paused.
        let signedOut = input("a", state: .signedOut, disconnected: true)
        let syncing = input("b", inFlight: true)
        XCTAssertEqual(status([signedOut, syncing]), .syncing)
    }

    func testOneSignedOutAccountDoesNotHideTheOtherError() {
        let signedOut = input("a", state: .signedOut, disconnected: true)
        let faulted = input("b", fault: true)
        XCTAssertEqual(status([signedOut, faulted]), .error)
    }

    func testATransferStartingDuringTheCompleteHoldReadsAsSyncing() {
        // "complete decays on a timer, never on a state change" applies only to the decay, and only
        // while nothing higher-precedence is true.
        let midHold = input("a", inFlight: true, completedAt: now.addingTimeInterval(-1))
        XCTAssertEqual(status([midHold]), .syncing)
    }

    func testPausedOnlyWhenEveryEligibleDomainIsDisconnected() {
        let pausedOne = input("a", disconnected: true)
        let runningOne = input("b")
        XCTAssertEqual(status([pausedOne, runningOne]), .idle)
        XCTAssertEqual(status([pausedOne]), .paused)
        XCTAssertEqual(status([pausedOne, input("b", disconnected: true)]), .paused)
    }

    func testAUserDisabledDomainIsNotEligibleAndDoesNotForcePaused() {
        // SCR-0004 clause 24: the System Settings switch is not ours to write, and a domain the user
        // disabled must not make the other account look paused.
        let disabled = input("a", userEnabled: false)
        let syncing = input("b", inFlight: true)
        XCTAssertEqual(status([disabled, syncing]), .syncing)
    }

    func testNoDomainsAtAllIsSignedOut() {
        XCTAssertEqual(status([]), .signedOut)
    }

    func testAPartialPauseIsAFaultNotAPausedState() {
        // Clause 10 — the domain this host failed to pause is still running.
        let paused = input("a", disconnected: true)
        let failed = input("b", pauseFailed: true)
        XCTAssertEqual(status([paused, failed]), .error)
    }

    func testARegisteredDomainWithNoAccountRowDerivesAsError() {
        // SCR-0004 21a's orphan cannot sync and needs repair; a quiet idle would never move.
        XCTAssertEqual(status([input("a", state: nil)]), .error)
    }

    func testNeedsReauthorizationIsAFaultRatherThanASilentIdle() {
        XCTAssertEqual(status([input("a", state: .needsReauthorization)]), .error)
    }

    // MARK: - The per-domain half, asserted on its own

    func testPerDomainActivityIsComputedBeforeAnythingIsAggregated() {
        let results = [
            input("a", state: .signedOut),
            input("b", inFlight: true),
        ].map { StatusDerivation.activity(for: $0, now: now) }

        XCTAssertEqual(results.map(\.activity), [.signedOut, .syncing])
        XCTAssertEqual(results.map(\.isEligible), [false, true])
    }

    func testEveryStatusItemStateIsReachable() {
        // Six variants, and each one has to be produced by some real input — otherwise a glyph
        // exists that the derivation can never show.
        let produced: Set<StatusItemState> = [
            status([input("a", state: .signedOut)]),
            status([input("a", fault: true)]),
            status([input("a", disconnected: true)]),
            status([input("a", inFlight: true)]),
            status([input("a", completedAt: now.addingTimeInterval(-1))]),
            status([input("a")]),
        ]
        XCTAssertEqual(produced, Set(StatusItemState.allCases))
    }
}
