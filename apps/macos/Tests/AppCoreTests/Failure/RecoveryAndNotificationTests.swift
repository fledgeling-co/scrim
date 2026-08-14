import Foundation
import XCTest

@testable import AppCore

/// AC9 (the assertable half), AC11, AC12 — recovery, notifications and the checklist.
final class RecoveryAndNotificationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_770_000_000)

    // MARK: - AC9: recovery signals, exactly once, on the transition

    /// Clause 18 — completing sign-in clears the condition and re-triggers work, with **no** Finder
    /// relaunch, remount or domain re-add. This is the single mechanism the whole repair path rests
    /// on, and it was orphaned between three specs until this one took it.
    func testLeavingSignedOutIssuesBothSignalsExactlyOnce() async {
        let signaller = RecordingRecoverySignaller()
        let coordinator = RecoveryCoordinator(signaller: signaller)

        await coordinator.observe(causes: [.signedOut], domainID: "work")
        XCTAssertTrue(signaller.calls.isEmpty, "entering a cause signals nothing")

        await coordinator.observe(causes: [], domainID: "work")
        XCTAssertEqual(
            signaller.calls,
            [.errorResolved(.signedOut, domainID: "work"), .workingSet(domainID: "work")]
        )

        // Staying clear signals nothing more, however many passes are made.
        for _ in 0..<3 { await coordinator.observe(causes: [], domainID: "work") }
        XCTAssertEqual(signaller.calls.count, 2, "exactly once per transition")
    }

    /// The working set, and only the working set: per-container signalling is ignored on a
    /// replicated extension, which SCR-0005 and SCR-0009 were both corrected for.
    func testTheReTriggerIsAlwaysTheWorkingSet() async {
        let signaller = RecordingRecoverySignaller()
        let coordinator = RecoveryCoordinator(signaller: signaller)
        await coordinator.observe(causes: [.signedOut, .driveFull], domainID: "work")
        await coordinator.observe(causes: [], domainID: "work")

        XCTAssertEqual(
            signaller.calls.filter { if case .workingSet = $0 { return true } else { return false } }
                .count,
            1,
            "one working-set signal per transition, not one per cause"
        )
        XCTAssertEqual(
            signaller.calls.last,
            .workingSet(domainID: "work"),
            "the re-trigger comes after the resolutions it is re-triggering"
        )
    }

    /// A cause the framework will not accept a resolution for is not signalled at all, rather than
    /// issuing a call it would discard. `signalErrorResolved` documents its supported set as
    /// notAuthenticated, insufficientQuota, serverUnreachable, cannotSynchronize and
    /// excludedFromSync.
    func testOnlyResolvableCausesAreSignalled() async {
        let signaller = RecordingRecoverySignaller()
        let coordinator = RecoveryCoordinator(signaller: signaller)
        await coordinator.observe(causes: [.rateLimited, .localDiskPressure(.writeFailed)], domainID: "work")
        await coordinator.observe(causes: [], domainID: "work")
        XCTAssertTrue(signaller.calls.isEmpty)

        XCTAssertEqual(Cause.signedOut.resolvableProviderErrorCode, -1000)
        XCTAssertEqual(Cause.driveFull.resolvableProviderErrorCode, -1003)
        XCTAssertEqual(Cause.offline.resolvableProviderErrorCode, -1004)
        XCTAssertNil(Cause.rateLimited.resolvableProviderErrorCode)
        XCTAssertNil(Cause.localDiskPressure(.writeFailed).resolvableProviderErrorCode)
        XCTAssertNil(Cause.other.resolvableProviderErrorCode)
    }

    func testDomainsAreSignalledIndependently() async {
        let signaller = RecordingRecoverySignaller()
        let coordinator = RecoveryCoordinator(signaller: signaller)
        await coordinator.observe(causes: [.signedOut], domainID: "work")
        await coordinator.observe(causes: [.signedOut], domainID: "personal")
        await coordinator.observe(causes: [], domainID: "work")

        XCTAssertEqual(
            signaller.calls,
            [.errorResolved(.signedOut, domainID: "work"), .workingSet(domainID: "work")]
        )
    }

    /// A re-added domain must not inherit a stale cause set, which would swallow its first real
    /// signal.
    func testForgettingADomainResetsItsTransitionState() async {
        let signaller = RecordingRecoverySignaller()
        let coordinator = RecoveryCoordinator(signaller: signaller)
        await coordinator.observe(causes: [.signedOut], domainID: "work")
        await coordinator.forget(domainID: "work")
        await coordinator.observe(causes: [], domainID: "work")
        XCTAssertTrue(signaller.calls.isEmpty, "there was no known cause to have cleared")
    }

    /// A signal that fails must be retried, not lost. `notAuthenticated` stops the system retrying
    /// until it is re-triggered, so a swallowed failure here strands the domain until the user
    /// removes and re-adds it (risk R3).
    func testAFailedSignalIsRetriedOnTheNextPass() async {
        let signaller = RecordingRecoverySignaller()
        let coordinator = RecoveryCoordinator(signaller: signaller)
        await coordinator.observe(causes: [.signedOut], domainID: "work")

        signaller.setFailing(true)
        let refused = await coordinator.observe(causes: [], domainID: "work")
        XCTAssertEqual(refused, [])
        XCTAssertTrue(signaller.calls.isEmpty)

        signaller.setFailing(false)
        let retried = await coordinator.observe(causes: [], domainID: "work")
        XCTAssertEqual(retried, [.signedOut])
        XCTAssertEqual(
            signaller.calls,
            [.errorResolved(.signedOut, domainID: "work"), .workingSet(domainID: "work")]
        )
    }

    func testTheLiveDomainRepairRoundTrip() throws {
        throw XCTSkip(
            "AC9 device lane: revoking a token against a registered domain, confirming the repair "
                + "surface, completing sign-in and observing that queued uploads proceed with no "
                + "Finder relaunch needs a signed build, the File Provider testing-mode "
                + "entitlement and a real Google account. Spec Q3 is what it settles."
        )
    }

    // MARK: - AC11: notifications

    func testEnteringSignedOutNotifiesOnceAndStayingDoesNot() {
        let gate = CauseNotificationGate()
        let signedOut = [PresentedCondition(accountID: "work", cause: .signedOut, affectedItemCount: 1)]

        XCTAssertEqual(
            gate.notifications(for: signedOut),
            [CauseNotification(accountID: "work", cause: .signedOut)]
        )
        for _ in 0..<3 {
            XCTAssertEqual(gate.notifications(for: signedOut), [], "no repeat while the cause persists")
        }
    }

    func testTheThreeNormalOperationCausesNeverNotify() {
        let gate = CauseNotificationGate()
        let conditions = [Cause.rateLimited, .localDiskPressure(.automaticEviction), .offline, .localDiskPressure(.writeFailed), .other]
            .map { PresentedCondition(accountID: "work", cause: $0, affectedItemCount: 1) }
        XCTAssertEqual(gate.notifications(for: conditions), [])
    }

    func testDriveFullNotifiesAndReEntryNotifiesAgain() {
        let gate = CauseNotificationGate()
        let full = [PresentedCondition(accountID: "work", cause: .driveFull, affectedItemCount: 4)]

        XCTAssertEqual(gate.notifications(for: full).map(\.cause), [.driveFull])
        XCTAssertEqual(gate.notifications(for: []), [])
        XCTAssertEqual(
            gate.notifications(for: full).map(\.cause),
            [.driveFull],
            "a cause that cleared and came back is a new event"
        )
    }

    /// Clause 22's permitted set is a property of the cause, so a cause added later cannot start
    /// notifying by default.
    func testExactlyTwoCausesMayNotify() {
        XCTAssertEqual(
            Set(Cause.allCauses.filter(\.mayRaiseNotification)),
            [.signedOut, .driveFull]
        )
    }

    func testNotificationsAreScopedPerAccount() {
        let gate = CauseNotificationGate()
        _ = gate.notifications(for: [
            PresentedCondition(accountID: "work", cause: .signedOut, affectedItemCount: 1)
        ])
        XCTAssertEqual(
            gate.notifications(for: [
                PresentedCondition(accountID: "work", cause: .signedOut, affectedItemCount: 1),
                PresentedCondition(accountID: "personal", cause: .signedOut, affectedItemCount: 1),
            ]).map(\.accountID),
            ["personal"]
        )
    }

    // MARK: - AC12: the checklist

    /// Clause 26 — the extension is not running, so nothing was read. Six unknown rows, no hang,
    /// and specifically no confident failures.
    func testAnUnreadChecklistRendersUnknownRowsRatherThanFailures() {
        let entries = SyncChecklist.entries(for: .unread)
        XCTAssertEqual(entries.count, ChecklistRow.allCases.count)
        XCTAssertEqual(Set(entries.map(\.state)), [.unknown])
        XCTAssertTrue(entries.allSatisfy { $0.cause == nil })
        XCTAssertTrue(entries.allSatisfy { $0.detail == nil })
    }

    /// Clause 25 — every failed row's cause equals the classifier's cause for the same underlying
    /// state, so a row and the grouped entry above it can never disagree.
    func testEveryFailedRowCarriesTheClassifiersCause() {
        let cases: [(FailureInput, ChecklistRow)] = [
            (.providerError(FailureClassifier.notAuthenticatedCode), .signedIn),
            (.providerError(FailureClassifier.insufficientQuotaCode), .driveStorageAvailable),
            (.providerError(FailureClassifier.serverUnreachableCode), .readingChangesFromDrive),
            (.drive(status: 429), .readingChangesFromDrive),
            (.errno(ENOSPC), .diskSpaceAvailable),
            (
                .eviction(EvictionObservation(unattributedItemCount: 2, unattributedBytes: 10)),
                .diskSpaceAvailable
            ),
        ]

        for (input, row) in cases {
            let cause = FailureClassifier.classify(input).cause
            let entries = SyncChecklist.entries(
                for: ChecklistInput(causes: Set([cause].compactMap { $0 }))
            )
            let entry = entries.first { $0.row == row }
            XCTAssertEqual(entry?.state, .failed, "\(row.rawValue) for \(String(describing: cause))")
            XCTAssertEqual(
                entry?.cause,
                cause,
                "the row must name the same cause the classifier produced"
            )
        }
    }

    /// A cause that is not a condition never fails a row.
    func testANonConditionFailsNoRow() {
        for input in [FailureInput.providerError(-1002), .disconnectedDomain] {
            XCTAssertNil(FailureClassifier.classify(input).cause)
        }
        let entries = SyncChecklist.entries(for: ChecklistInput(causes: []))
        XCTAssertTrue(entries.allSatisfy { $0.state != .failed })
    }

    /// Clause 24 — one row per precondition, each with a state and a mono detail value.
    func testAHealthyChecklistRendersEveryRowWithItsDetail() {
        let entries = SyncChecklist.entries(
            for: ChecklistInput(
                isSignedIn: true,
                domainIsMounted: true,
                enumerationPage: (3, 7),
                isApplyingChanges: false,
                hasQueuedWork: true,
                quota: DriveQuotaSnapshot(
                    limitBytes: 200_000_000_000,
                    usageBytes: 41_200_000_000,
                    usageInDriveBytes: 41_200_000_000,
                    fetchedAt: now
                ),
                localFreeBytes: 212_000_000_000
            )
        )
        XCTAssertEqual(entries.map(\.row), ChecklistRow.allCases)
        XCTAssertEqual(entries.first { $0.row == .signedIn }?.state, .ok)
        XCTAssertEqual(entries.first { $0.row == .readingChangesFromDrive }?.state, .inProgress)
        XCTAssertEqual(entries.first { $0.row == .readingChangesFromDrive }?.detail, "3/7")
        XCTAssertEqual(entries.first { $0.row == .applyingToThisMac }?.state, .waiting)
        // Value-shaped, and specifically not a placeholder.
        let driveDetail = entries.first { $0.row == .driveStorageAvailable }?.detail
        XCTAssertNotNil(driveDetail)
        XCTAssertTrue(driveDetail?.contains(where: \.isNumber) ?? false)
        XCTAssertNotEqual(driveDetail, "—")
        XCTAssertTrue(entries.allSatisfy { $0.state != .failed })
    }
}
