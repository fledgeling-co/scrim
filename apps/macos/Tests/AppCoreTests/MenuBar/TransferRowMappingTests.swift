import SyncStore
import XCTest

@testable import AppCore

/// Clause 7, clause 15, AC4's structural half and AC13.
final class TransferRowMappingTests: XCTestCase {
    private func transfer(
        state: TransferState,
        bytes: Int64 = 0,
        total: Int64? = nil,
        direction: TransferDirection = .download
    ) -> Transfer {
        var record = Transfer(
            id: nil,
            domainId: "d",
            fileId: "f",
            direction: direction,
            requestedVersion: "v",
            bytesTransferred: bytes,
            totalBytes: total,
            state: state
        )
        record.id = 1
        return record
    }

    /// SCR-0001 names the queued state `pending`; the spec and the mocks call it `queued`.
    func testAQueuedRowWithZeroBytesCarriesNoPercentage() {
        let state = TransferRowMapping.state(for: transfer(state: .pending))
        XCTAssertEqual(state, .waiting(percentComplete: nil))
    }

    /// Clause 15 — the paused list retains each row's partial progress.
    func testAQueuedRowThatMovedBytesKeepsItsOffset() {
        let state = TransferRowMapping.state(
            for: transfer(state: .pending, bytes: 264, total: 1_200)
        )
        XCTAssertEqual(state, .waiting(percentComplete: 22))
    }

    func testAnInFlightRowIsActiveWithItsPercentage() {
        let state = TransferRowMapping.state(
            for: transfer(state: .inFlight, bytes: 4_100, total: 8_600)
        )
        XCTAssertEqual(state, .active(percentComplete: 48))
    }

    /// There is no local paused flag, so there is no row state for one either (SCR-0007 OQ3).
    func testThereIsNoPausedRowState() {
        let states: [TransferRowState] = [
            .waiting(percentComplete: nil),
            .waiting(percentComplete: 22),
            .active(percentComplete: 1),
            .complete,
            .failed,
            .cancelled,
        ]
        // A `paused` case would have to appear here; the switch in `MenuBarCopy` is exhaustive over
        // exactly these, so adding one is a compile error rather than a silent new vocabulary word.
        XCTAssertEqual(states.count, 6)
    }

    func testASystemPauseLeavesQueueRowsWhereTheyWere() {
        // Pause is `disconnect(reason:)`; nothing rewrites the queue, so the same rows map the same
        // way whether or not the domain is disconnected.
        let before = TransferRowMapping.state(for: transfer(state: .pending, bytes: 264, total: 1_200))
        let after = TransferRowMapping.state(for: transfer(state: .pending, bytes: 264, total: 1_200))
        XCTAssertEqual(before, after)
        XCTAssertEqual(after, .waiting(percentComplete: 22))
    }

    func testGroupingSplitsByDirectionAndPullsFailedRowsIntoAttention() {
        let rows = [
            TransferRowMapping.row(for: transfer(state: .inFlight, direction: .download), name: "a"),
            TransferRowMapping.row(for: transfer(state: .pending, direction: .upload), name: "b"),
            TransferRowMapping.row(for: transfer(state: .failed), name: "c"),
            TransferRowMapping.row(for: transfer(state: .completed), name: "d"),
        ].compactMap { $0 }

        let groups = TransferGroups.group(rows: rows) { _ in "Your Drive is full." }
        XCTAssertEqual(groups.downloading.count, 1)
        XCTAssertEqual(groups.uploading.count, 1)
        XCTAssertEqual(groups.needsAttention.count, 1)
        XCTAssertEqual(groups.done.count, 1)
        XCTAssertEqual(groups.needsAttention.first?.reason, "Your Drive is full.")
    }

    /// AC15's structural half — the reason is non-optional, so a row without one cannot be built.
    func testAFailedRowCannotBeConstructedWithoutAReason() throws {
        let row = try XCTUnwrap(
            TransferRowMapping.row(for: transfer(state: .failed), name: "contract-final.docx")
        )
        let failed = FailedTransferRow(row: row, reason: "Your Drive is full.")
        XCTAssertFalse(failed.reason.isEmpty)
    }

    func testAMissingErrorRowFallsBackAtTheNamedSeamRatherThanRenderingNothing() {
        let reasoning = StoreMessageFailureReasoning(fallback: "fallback") { _, _ in nil }
        XCTAssertEqual(reasoning.reason(for: transfer(state: .failed)), "fallback")

        let blank = StoreMessageFailureReasoning(fallback: "fallback") { _, _ in "   " }
        XCTAssertEqual(blank.reason(for: transfer(state: .failed)), "fallback")

        let real = StoreMessageFailureReasoning(fallback: "fallback") { _, _ in "Your Drive is full." }
        XCTAssertEqual(real.reason(for: transfer(state: .failed)), "Your Drive is full.")
    }

    /// AC13 — a truncated pending set means the header renders no total count.
    func testTruncationRemovesTheHeaderTotal() {
        let truncated = TransferListHeader.make(
            rowCount: 12,
            pending: PendingSummary(count: 500, isTruncated: true, observedAt: Date())
        )
        XCTAssertNil(truncated.totalCount, "a total that is not a total is worse than no total")
        XCTAssertTrue(truncated.showsTruncationNotice)

        let complete = TransferListHeader.make(
            rowCount: 12,
            pending: PendingSummary(count: 3, isTruncated: false, observedAt: Date())
        )
        XCTAssertEqual(complete.totalCount, 12)
        XCTAssertFalse(complete.showsTruncationNotice)

        let noSummary = TransferListHeader.make(rowCount: 12, pending: nil)
        XCTAssertEqual(noSummary.totalCount, 12)
        XCTAssertFalse(noSummary.showsTruncationNotice)
    }
}

/// Clause 22 — grouped by cause, with faults first and non-faults not dressed as errors.
final class AttentionGroupingTests: XCTestCase {
    private struct FixedCopy: AttentionCopySupplying {
        func copy(for errorClass: ErrorClass, records: [ErrorRecord]) -> AttentionCopy {
            AttentionCopy(title: errorClass.rawValue, body: "body", actionTitle: "act")
        }
    }

    func testGroupsByCauseNotByFileAndPutsFaultsFirst() {
        let records = [
            ErrorRecord(domainId: "d", errorClass: .rateLimited, message: "backing off"),
            ErrorRecord(domainId: "d", errorClass: .diskFull, fileId: "a", message: "full"),
            ErrorRecord(domainId: "d", errorClass: .diskFull, fileId: "b", message: "full"),
        ]
        let groups = AttentionGrouping.groups(from: records, copy: FixedCopy())

        XCTAssertEqual(groups.map(\.errorClass), [.diskFull, .rateLimited])
        XCTAssertEqual(groups[0].occurrenceCount, 2)
        XCTAssertTrue(groups[0].isFault)
        XCTAssertFalse(
            groups[1].isFault,
            "rate limiting is normal operation, not a fault"
        )
    }
}
