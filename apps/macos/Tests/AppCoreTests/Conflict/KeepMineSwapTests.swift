import AppCore
import SyncStore
import XCTest

/// AC14 — the `Keep mine` swap invariant, asserted over the **plan** rather than over a live Drive.
///
/// *Passes while broken:* the spec's withdrawn guard that the original name is always occupied.
/// Clause 17a's second rename vacates it by design and the third restores it, so no conforming
/// implementation could ever have passed that one. The invariant is *distinctness*.
final class KeepMineSwapTests: XCTestCase {
    private let plan = KeepMineSwap.plan(
        conflictCopyFileId: "copy",
        conflictName: "Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf",
        originalFileId: "original",
        originalName: "Quarterly plan.pdf",
        temporaryName: "Quarterly plan (scrim swap ABC).pdf"
    )

    // MARK: - The plan

    func testTheSwapIsThreeRenamesInTheOrderClause17aFixes() {
        XCTAssertEqual(plan.steps.count, 3, "three, not two — A4 is not load-bearing and 17a says so")
        XCTAssertEqual(
            plan.steps.map { "\($0.fileId)→\($0.toName)" },
            [
                "copy→Quarterly plan (scrim swap ABC).pdf",
                "original→Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf",
                "copy→Quarterly plan.pdf",
            ]
        )
        XCTAssertEqual(
            plan.steps.map(\.journalled),
            [.copyRenamedToTemporary, .serverRenamedToConflictName, .temporaryRenamedToOriginal]
        )
    }

    /// After **every** boundary: two distinct non-empty names, both drawn from the plan's own
    /// vocabulary. A scheme that invented a fourth name mid-swap fails here rather than passing by
    /// silence.
    func testAtEveryBoundaryTheTwoFilesCarryTwoDistinctNamesFromTheVocabulary() {
        for completed in 0...plan.steps.count {
            let (copyName, originalName) = plan.names(afterCompletedSteps: completed)
            XCTAssertFalse(copyName.isEmpty, "step \(completed)")
            XCTAssertFalse(originalName.isEmpty, "step \(completed)")
            XCTAssertNotEqual(copyName, originalName, "step \(completed): the same name on both")
            XCTAssertTrue(plan.vocabulary.contains(copyName), "step \(completed): \(copyName)")
            XCTAssertTrue(
                plan.vocabulary.contains(originalName),
                "step \(completed): \(originalName)"
            )
        }
    }

    /// The window the temporary name buys, asserted rather than glossed. The original name is
    /// **vacant** between steps two and three, and that is the design.
    func testTheOriginalNameIsDeliberatelyVacantBetweenTheSecondAndThirdRename() {
        let (copyName, originalName) = plan.names(afterCompletedSteps: 2)
        XCTAssertNotEqual(copyName, plan.originalName)
        XCTAssertNotEqual(originalName, plan.originalName)
        // And it is restored by the third.
        XCTAssertEqual(plan.names(afterCompletedSteps: 3).0, plan.originalName)
    }

    func testTheEndStateIsTheTwoNamesSwapped() {
        let (copyName, originalName) = plan.names(afterCompletedSteps: 3)
        XCTAssertEqual(copyName, "Quarterly plan.pdf")
        XCTAssertEqual(originalName, "Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf")
    }

    func testTheTemporaryNameKeepsTheExtension() {
        let temporary = KeepMineSwap.temporaryName(for: "archive.tar.gz", token: "T")
        XCTAssertTrue(temporary.hasSuffix(".gz"), temporary)
        XCTAssertTrue(temporary.contains("scrim swap T"), temporary)
    }

    // MARK: - Execution, and R5's partial failure

    func testASuccessfulSwapJournalsEveryStepAndClosesTheRecord() async {
        let drive = RecordingDrive()
        let records = FakeConflictRecords()
        let stored = try! records.open(
            Conflict(
                domainId: "d",
                localFileId: "copy",
                localDisplayName: "copy.pdf",
                remoteFileId: "original",
                remoteDisplayName: "Quarterly plan.pdf"
            )
        )

        let outcome = await KeepMineSwapExecutor(drive: drive, records: records)
            .run(plan: plan, conflictId: stored.id!, now: Date())

        XCTAssertEqual(outcome, .swapped)
        XCTAssertEqual(drive.verbs, ["files.update", "files.update", "files.update"])
        XCTAssertEqual(
            records.log,
            [
                "open",
                "swapStep:planned",
                "swapStep:copyRenamedToTemporary",
                "swapStep:serverRenamedToConflictName",
                "swapStep:temporaryRenamedToOriginal",
                "close:userResolved",
            ],
            "the journal is written before the first rename, not after the last"
        )
        XCTAssertEqual(records.records[stored.id!]?.resolution, .userResolved)
    }

    /// AC14's failure half: with the **second** rename stubbed to fail, the record is reopened, not
    /// closed, and the journal names the step it reached.
    func testAFailureAtTheSecondRenameReopensTheRecordAndNamesTheStepReached() async {
        let drive = RecordingDrive()
        drive.failUpdateAtCallIndex = 1
        let records = FakeConflictRecords()
        let stored = try! records.open(
            Conflict(
                domainId: "d",
                localFileId: "copy",
                localDisplayName: "copy.pdf",
                remoteFileId: "original",
                remoteDisplayName: "Quarterly plan.pdf"
            )
        )

        let outcome = await KeepMineSwapExecutor(drive: drive, records: records)
            .run(plan: plan, conflictId: stored.id!, now: Date())

        XCTAssertEqual(outcome, .failed(atStep: 1, reached: .copyRenamedToTemporary))
        let record = records.records[stored.id!]
        XCTAssertEqual(
            record?.resolution,
            .unresolved,
            "R5 — a partial failure reopens the record; it never closes it"
        )
        XCTAssertNil(record?.closedAt)
        XCTAssertEqual(
            record?.swapStep,
            .copyRenamedToTemporary,
            "the partially-applied swap is describable, which is the recovery half"
        )
        XCTAssertTrue(records.log.contains("reopen"))
        XCTAssertFalse(records.log.contains { $0.hasPrefix("close:") })

        // And the state after the failure still satisfies the invariant: two distinct names.
        let (copyName, originalName) = plan.names(afterCompletedSteps: 1)
        XCTAssertNotEqual(copyName, originalName)
        XCTAssertTrue(plan.vocabulary.contains(copyName))
        XCTAssertTrue(plan.vocabulary.contains(originalName))
    }

    /// Neither file is ever deleted or trashed by a resolution (clause 18). Asserted on the request
    /// log, because the store cannot express it and only the wire can.
    func testNoResolutionPathEverIssuesADelete() async {
        let drive = RecordingDrive()
        let records = FakeConflictRecords()
        let stored = try! records.open(
            Conflict(
                domainId: "d",
                localFileId: "copy",
                localDisplayName: "copy.pdf",
                remoteFileId: "original",
                remoteDisplayName: "Quarterly plan.pdf"
            )
        )
        _ = await KeepMineSwapExecutor(drive: drive, records: records)
            .run(plan: plan, conflictId: stored.id!, now: Date())

        XCTAssertFalse(drive.verbs.contains("files.delete"))
        XCTAssertFalse(drive.calls.contains { $0.detail.contains("trashed") })
    }
}
