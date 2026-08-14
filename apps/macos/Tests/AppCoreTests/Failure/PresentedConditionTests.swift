import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC5, AC6, AC8 and clauses 9, 10, 15, 19 — the presentation model.
final class PresentedConditionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_770_000_000)

    // MARK: - AC5: grouped by cause, never by file

    func testFortyFailingItemsAcrossTwoCausesProduceTwoEntries() {
        var failures: [ClassifiedFailure] = []
        for _ in 0..<25 { failures.append(ClassifiedFailure(accountID: "a", cause: .driveFull)) }
        for _ in 0..<15 { failures.append(ClassifiedFailure(accountID: "a", cause: .rateLimited)) }

        let conditions = ConditionPresenter.conditions(from: failures)
        XCTAssertEqual(conditions.count, 2, "one entry per cause, never one per file")
        XCTAssertEqual(conditions.reduce(0) { $0 + $1.affectedItemCount }, 40)
        XCTAssertEqual(
            conditions.map(\.cause),
            [.driveFull, .rateLimited],
            "faults first, so the thing needing a decision is not below the thing that does not"
        )
    }

    /// Clause 10 — the count-of-1 secondary, and its absence at any other count.
    func testShowTheFileAppearsOnlyOnTheDriveFullEntryOfExactlyOne() {
        let many = PresentedCondition(accountID: "a", cause: .driveFull, affectedItemCount: 40)
        XCTAssertNil(many.secondaryAction, "a per-file action is meaningless on a grouped entry")

        let one = PresentedCondition(accountID: "a", cause: .driveFull, affectedItemCount: 1)
        XCTAssertEqual(one.secondaryAction, .showTheFile)
        XCTAssertEqual(
            one.primaryAction,
            .manageDriveStorage,
            "the storage action stays primary — it is the one that clears the cause"
        )

        // And no other cause offers it, at any count.
        for cause in Cause.allCauses where cause != .driveFull {
            XCTAssertNil(
                PresentedCondition(accountID: "a", cause: cause, affectedItemCount: 1)
                    .secondaryAction,
                cause.diagnosticsKey
            )
        }
    }

    /// A6 — signed out is per account. One signed-out account does not affect the other's
    /// presentation.
    func testCausesAreGroupedPerAccount() {
        let conditions = ConditionPresenter.conditions(
            from: [
                ClassifiedFailure(accountID: "work", cause: .signedOut),
                ClassifiedFailure(accountID: "personal", cause: .rateLimited),
                ClassifiedFailure(accountID: "personal", cause: .rateLimited),
            ]
        )
        XCTAssertEqual(conditions.count, 2)
        XCTAssertEqual(conditions.first?.accountID, "work")
        XCTAssertEqual(conditions.first?.cause, .signedOut)
        XCTAssertEqual(conditions.last?.affectedItemCount, 2)
    }

    // MARK: - AC6 and clause 15: what counts as needing attention

    func testOnlyFaultsCountTowardNeedsAttention() {
        let conditions = Cause.allCauses.map {
            PresentedCondition(accountID: "a", cause: $0, affectedItemCount: 1)
        }
        XCTAssertEqual(
            Set(conditions.filter(\.countsTowardNeedsAttention).map(\.cause)),
            [.signedOut, .driveFull, .localDiskPressure(.writeFailed)]
        )
        for cause in [Cause.rateLimited, .offline, .localDiskPressure(.automaticEviction), .other] {
            XCTAssertFalse(
                PresentedCondition(accountID: "a", cause: cause, affectedItemCount: 1)
                    .countsTowardNeedsAttention,
                "\(cause.diagnosticsKey) is normal operation and must not be counted"
            )
        }
    }

    /// Risk R2 — a large first sync legitimately rate-limits across thousands of items. That must
    /// stay one uncounted entry, not a wall of red.
    func testASustainedFirstSyncRateLimitProducesOneUncountedEntry() {
        let failures = (0..<5_000).map { _ in
            ClassifiedFailure(accountID: "a", cause: .rateLimited)
        }
        let conditions = ConditionPresenter.conditions(from: failures)
        XCTAssertEqual(conditions.count, 1)
        XCTAssertEqual(conditions.first?.affectedItemCount, 5_000)
        XCTAssertEqual(ConditionPresenter.needsAttentionCount(conditions), 0)
        XCTAssertFalse(conditions[0].isFault)
    }

    // MARK: - AC8: the next-attempt time

    /// The value is the retry scheduler's; this spec consumes it, and consumes it unchanged.
    func testTheRateLimitedEntryCarriesTheSchedulersTimestamp() {
        let scheduled = now.addingTimeInterval(32)
        let conditions = ConditionPresenter.conditions(
            from: [ClassifiedFailure(accountID: "a", cause: .rateLimited)],
            retry: [
                "a": RetryProgress(
                    nextAttemptAt: scheduled,
                    completedItemCount: 11_780,
                    totalItemCount: 18_402
                )
            ]
        )
        XCTAssertEqual(conditions.first?.nextAttemptAt, scheduled)
        XCTAssertEqual(conditions.first?.completedItemCount, 11_780)
        XCTAssertEqual(conditions.first?.totalItemCount, 18_402)

        // Re-rendering with a moved timestamp moves the entry's value.
        let moved = ConditionPresenter.conditions(
            from: [ClassifiedFailure(accountID: "a", cause: .rateLimited)],
            retry: ["a": RetryProgress(nextAttemptAt: scheduled.addingTimeInterval(64))]
        )
        XCTAssertEqual(moved.first?.nextAttemptAt, scheduled.addingTimeInterval(64))
        XCTAssertNotEqual(moved.first?.nextAttemptAt, conditions.first?.nextAttemptAt)
    }

    /// No cause other than rate limiting shows a next-attempt time, whatever the scheduler
    /// published — a signed-out account is not retrying at all, so a countdown would be a lie.
    func testOnlyRateLimitingShowsANextAttemptTime() {
        for cause in Cause.allCauses where cause != .rateLimited {
            let conditions = ConditionPresenter.conditions(
                from: [ClassifiedFailure(accountID: "a", cause: cause)],
                retry: ["a": RetryProgress(nextAttemptAt: now.addingTimeInterval(32))]
            )
            XCTAssertNil(conditions.first?.nextAttemptAt, cause.diagnosticsKey)
        }
    }

    // MARK: - Clause 19: conditions clear without being dismissed

    func testAClearedConditionSimplyStopsAppearing() {
        let before = ConditionPresenter.conditions(
            from: [
                ClassifiedFailure(accountID: "a", cause: .signedOut),
                ClassifiedFailure(accountID: "a", cause: .rateLimited),
            ]
        )
        XCTAssertEqual(before.count, 2)

        let after = ConditionPresenter.conditions(
            from: [ClassifiedFailure(accountID: "a", cause: .rateLimited)]
        )
        XCTAssertEqual(after.map(\.cause), [.rateLimited])
        XCTAssertEqual(ConditionPresenter.needsAttentionCount(after), 0)
    }

    // MARK: - Clause 20: the store round trip

    /// The host reads cause state from SCR-0001's rows, without the extension running.
    func testErrorRowsCollapseToOneConditionPerCausePerDomain() {
        let rows: [ErrorRecord] = (0..<20).map {
            ErrorRecord(
                domainId: "work",
                errorClass: .driveQuotaExceeded,
                fileId: "file-\($0)",
                message: "quota"
            )
        }
        let store = ErrorRowStore { domainID in domainID == "work" ? rows : [] }

        XCTAssertEqual(store.causes(domainID: "work"), [.driveFull])
        let conditions = store.conditions(domainIDs: ["work", "personal"])
        XCTAssertEqual(conditions.count, 1, "twenty failures of one class in one domain are one row")
        XCTAssertEqual(conditions.first?.affectedItemCount, 20)
        XCTAssertEqual(conditions.first?.cause, .driveFull)
    }

    func testTheSameCauseInASecondDomainIsASecondCondition() {
        let store = ErrorRowStore { domainID in
            [ErrorRecord(domainId: domainID, errorClass: .driveQuotaExceeded, message: "quota")]
        }
        let conditions = store.conditions(domainIDs: ["work", "personal"])
        XCTAssertEqual(conditions.count, 2)
        XCTAssertEqual(Set(conditions.map(\.accountID)), ["work", "personal"])
    }

    /// A repeating condition is one row with an occurrence count — and that count is *retries*,
    /// not items. Summing it would report forty files for one file that failed forty times.
    func testOccurrenceCountsAreNotReportedAsAffectedItems() {
        let store = ErrorRowStore { _ in
            [
                ErrorRecord(
                    domainId: "work",
                    errorClass: .rateLimited,
                    message: "429",
                    occurrenceCount: 40
                )
            ]
        }
        XCTAssertEqual(store.conditions(domainIDs: ["work"]).first?.affectedItemCount, 1)
    }

    // MARK: - Clause 15 in the menu bar's own header

    /// The popover headline counts faults, not groups. Counting every group is how "3 things need
    /// you" appears above one signed-out account, one full Drive and Google's normal backpressure.
    func testTheMenuBarHeaderCountsFaultsOnly() {
        let copy = AttentionCopy(title: "t", body: "b", actionTitle: nil)
        let state = MenuBarViewState(
            attention: [
                AttentionGroup(
                    errorClass: .authenticationFailed,
                    isFault: true,
                    occurrenceCount: 1,
                    copy: copy
                ),
                AttentionGroup(
                    errorClass: .driveQuotaExceeded,
                    isFault: true,
                    occurrenceCount: 1,
                    copy: copy
                ),
                AttentionGroup(
                    errorClass: .rateLimited,
                    isFault: false,
                    occurrenceCount: 5_000,
                    copy: copy
                ),
                AttentionGroup(
                    errorClass: .offline,
                    isFault: false,
                    occurrenceCount: 2,
                    copy: copy
                ),
            ]
        )
        XCTAssertEqual(state.attention.count, 4)
        XCTAssertEqual(state.needsAttentionCount, 2)
    }
}
