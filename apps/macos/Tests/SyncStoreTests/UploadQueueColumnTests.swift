import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// The `transfers` reshape SCR-0007 clause 21a needs, as the schema half of that feature.
///
/// The columns matter for one reason each, and the tests are written against the reason rather
/// than against the column's existence — a `db.columns(in:)` assertion passes over a column that
/// nothing reads or writes.
final class UploadQueueColumnTests: StoreTestCase {
    private func uploadRow(
        itemIdentifier: String = "gdrive:dom:myDrive:file-1",
        fileId: String = "file-1",
        operation: TransferOperation = .create,
        state: TransferState = .pending,
        totalBytes: Int64 = 2_097_152
    ) -> Transfer {
        Transfer(
            domainId: TestData.domain,
            fileId: fileId,
            itemIdentifier: itemIdentifier,
            direction: .upload,
            operation: operation,
            requestedVersion: "cv-1",
            totalBytes: totalBytes,
            clonePath: "/tmp/clone.bin",
            idempotencyKey: fileId,
            state: state
        )
    }

    // MARK: - The replay key

    /// Clause 22a: the replayed callback claims the row its item already has. The claim is by
    /// identity, never by "the next pending row in this domain".
    func testARowIsClaimedByItsItemIdentifier() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.extensionStore.enqueueTransfer(uploadRow())
        try fixture.extensionStore.enqueueTransfer(
            uploadRow(
                itemIdentifier: "gdrive:dom:myDrive:file-2",
                fileId: "file-2"
            )
        )

        let claimed = try fixture.extensionStore.claimTransfer(
            domainId: TestData.domain,
            itemIdentifier: "gdrive:dom:myDrive:file-2",
            owner: "owner-1"
        )
        XCTAssertEqual(claimed?.fileId, "file-2", "the claim must resolve by identifier, not by id order")
        XCTAssertEqual(claimed?.state, .inFlight)
        XCTAssertEqual(claimed?.leaseOwner, "owner-1")
        XCTAssertEqual(claimed?.operation, .create)
        XCTAssertEqual(claimed?.clonePath, "/tmp/clone.bin")
        XCTAssertEqual(claimed?.idempotencyKey, "file-2")

        // The first row is untouched: a claim by identity must not disturb a neighbour.
        let first = try fixture.extensionStore.claimTransfer(
            domainId: TestData.domain,
            itemIdentifier: "gdrive:dom:myDrive:file-1",
            owner: "owner-2"
        )
        XCTAssertEqual(first?.fileId, "file-1")
        XCTAssertEqual(first?.attemptCount, 1)
    }

    /// A terminal row is not claimable — otherwise a replayed create would attach to the row that
    /// already completed and upload the file a second time.
    func testATerminalRowIsNotClaimable() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let row = try fixture.extensionStore.enqueueTransfer(uploadRow())
        try fixture.extensionStore.finishTransfer(id: try XCTUnwrap(row.id), state: .completed)

        XCTAssertNil(
            try fixture.extensionStore.claimTransfer(
                domainId: TestData.domain,
                itemIdentifier: "gdrive:dom:myDrive:file-1",
                owner: "owner-1"
            )
        )
    }

    /// The v2 migration cannot invent an identifier for a row already on disk, so it defaults them
    /// to the empty string. That row must never be claimable, or every legacy row would answer to
    /// the first callback that asked.
    func testTheEmptyIdentifierNeverMatches() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.extensionStore.enqueueTransfer(
            Transfer(
                domainId: TestData.domain,
                fileId: "legacy",
                direction: .download,
                requestedVersion: "cv-1"
            )
        )

        XCTAssertNil(
            try fixture.extensionStore.claimTransfer(
                domainId: TestData.domain,
                itemIdentifier: "",
                owner: "owner-1"
            )
        )
    }

    // MARK: - Confirmed offset provenance

    /// The offset is monotone and separate from the progress figure. A resume reads this column,
    /// so a value that could move backwards — or move on bytes we merely wrote — is the bug that
    /// uploads a corrupt file under a `200`.
    func testConfirmedOffsetIsMonotoneAndDrivesTheProgressFigure() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let row = try fixture.extensionStore.enqueueTransfer(uploadRow())
        let id = try XCTUnwrap(row.id)
        _ = try fixture.extensionStore.claimTransfer(
            domainId: TestData.domain,
            itemIdentifier: "gdrive:dom:myDrive:file-1",
            owner: "owner-1"
        )

        try fixture.extensionStore.advanceConfirmedOffset(
            id: id,
            owner: "owner-1",
            confirmedOffset: 8_388_608,
            sessionUri: "https://upload.example/session",
            sessionUriExpiresAt: Date(timeIntervalSince1970: 1_000_000)
        )
        XCTAssertEqual(try fixture.extensionStore.transfer(id: id)?.confirmedOffset, 8_388_608)
        XCTAssertEqual(try fixture.extensionStore.transfer(id: id)?.bytesTransferred, 8_388_608)

        // A server answering with less than it previously confirmed does not rewind us.
        try fixture.extensionStore.advanceConfirmedOffset(
            id: id,
            owner: "owner-1",
            confirmedOffset: 4_194_304,
            sessionUri: nil,
            sessionUriExpiresAt: nil
        )
        XCTAssertEqual(try fixture.extensionStore.transfer(id: id)?.confirmedOffset, 8_388_608)
        XCTAssertEqual(
            try fixture.extensionStore.transfer(id: id)?.sessionUri,
            "https://upload.example/session",
            "a later advance with no URI must not clear the one already stored"
        )
    }

    /// Discarding an expired session throws away everything the session confirmed, because none of
    /// it is addressable any more (R10).
    func testDiscardingAnExpiredSessionResetsTheOffset() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let row = try fixture.extensionStore.enqueueTransfer(uploadRow())
        let id = try XCTUnwrap(row.id)
        _ = try fixture.extensionStore.claimTransfer(
            domainId: TestData.domain,
            itemIdentifier: "gdrive:dom:myDrive:file-1",
            owner: "owner-1"
        )
        try fixture.extensionStore.advanceConfirmedOffset(
            id: id,
            owner: "owner-1",
            confirmedOffset: 8_388_608,
            sessionUri: "https://upload.example/session",
            sessionUriExpiresAt: Date()
        )

        try fixture.extensionStore.discardSessionUri(id: id, owner: "owner-1")

        let after = try XCTUnwrap(fixture.extensionStore.transfer(id: id))
        XCTAssertNil(after.sessionUri)
        XCTAssertNil(after.sessionUriExpiresAt)
        XCTAssertEqual(after.confirmedOffset, 0)
    }

    // MARK: - Terminal writes and retention

    func testAFailedRowKeepsTheRawDriveRejection() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let row = try fixture.extensionStore.enqueueTransfer(uploadRow())
        try fixture.extensionStore.finishTransfer(
            id: try XCTUnwrap(row.id),
            state: .failed,
            failureStatus: 403,
            failureReason: "storageQuotaExceeded",
            failureBody: "{\"error\":{\"message\":\"The user's Drive storage quota has been exceeded.\"}}"
        )

        let after = try XCTUnwrap(fixture.extensionStore.transfer(id: try XCTUnwrap(row.id)))
        XCTAssertEqual(after.state, .failed)
        XCTAssertEqual(after.failureStatus, 403)
        XCTAssertEqual(after.failureReason, "storageQuotaExceeded")
        XCTAssertNil(after.completedAt, "only a completed row carries a completion time")
    }

    /// Retention: `completed` goes at midnight with a hard cap; `failed` and `cancelled` stay,
    /// because those are the rows carrying information the user has not acted on.
    func testPruneRemovesOldCompletedRowsAndCapsTheRest() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = MutableClock(now.addingTimeInterval(-86_400))
        let fixture = try makeFixture(clock: clock)
        defer { fixture.close() }

        // Two completed rows dated yesterday, one failed row dated yesterday.
        for index in 0..<2 {
            let row = try fixture.extensionStore.enqueueTransfer(
                uploadRow(
                    itemIdentifier: "gdrive:dom:myDrive:old-\(index)",
                    fileId: "old-\(index)"
                )
            )
            try fixture.extensionStore.finishTransfer(id: try XCTUnwrap(row.id), state: .completed)
        }
        let failed = try fixture.extensionStore.enqueueTransfer(
            uploadRow(itemIdentifier: "gdrive:dom:myDrive:kept", fileId: "kept")
        )
        try fixture.extensionStore.finishTransfer(id: try XCTUnwrap(failed.id), state: .failed)

        // Three completed rows dated today.
        clock.set(now)
        for index in 0..<3 {
            let row = try fixture.extensionStore.enqueueTransfer(
                uploadRow(
                    itemIdentifier: "gdrive:dom:myDrive:new-\(index)",
                    fileId: "new-\(index)"
                )
            )
            try fixture.extensionStore.finishTransfer(id: try XCTUnwrap(row.id), state: .completed)
        }

        let removed = try fixture.extensionStore.pruneCompletedTransfers(
            domainId: TestData.domain,
            completedBefore: now.addingTimeInterval(-3_600),
            cap: 2
        )
        XCTAssertEqual(removed, 3, "two stale completions plus one over the cap")

        let survivors = try fixture.extensionStore.transferPage(
            domainId: TestData.domain,
            states: TransferState.allCases,
            after: nil,
            limit: 100
        )
        XCTAssertEqual(
            Set(survivors.map(\.fileId)),
            ["kept", "new-1", "new-2"],
            "the failed row survives, and the cap keeps the newest completions"
        )
    }

    // MARK: - The operation vocabulary

    /// A typo is rejected at the boundary rather than stored, the same rule
    /// `working_set_membership.reason` carries. Written through raw SQL because the Swift enum
    /// makes the value unrepresentable — which is the point: the schema does not rely on it.
    func testAnUnknownOperationIsRejected() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        XCTAssertThrowsError(
            try fixture.extensionStore.store.writeSyncState("bad-operation") { db in
                try db.execute(
                    sql: """
                        INSERT INTO transfers
                            (domain_id, file_id, item_identifier, direction, operation,
                             requested_version, state, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        TestData.domain, "f", "gdrive:dom:myDrive:f", "upload", "sideload",
                        "cv-1", TransferState.pending.rawValue, Date(),
                    ]
                )
            }
        )
    }

    /// The positive control the check above needs: a legal operation, and a NULL one for a
    /// download, both insert. Without this the rejection test passes over a trigger that rejects
    /// everything.
    func testLegalOperationsAndANullOperationInsert() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        for (index, operation) in TransferOperation.allCases.enumerated() {
            try fixture.extensionStore.enqueueTransfer(
                uploadRow(
                    itemIdentifier: "gdrive:dom:myDrive:op-\(index)",
                    fileId: "op-\(index)",
                    operation: operation
                )
            )
        }
        try fixture.extensionStore.enqueueTransfer(
            Transfer(
                domainId: TestData.domain,
                fileId: "download-1",
                itemIdentifier: "gdrive:dom:myDrive:download-1",
                direction: .download,
                requestedVersion: "cv-1"
            )
        )

        let rows = try fixture.extensionStore.transferPage(
            domainId: TestData.domain,
            states: TransferState.allCases,
            after: nil,
            limit: 100
        )
        XCTAssertEqual(rows.count, TransferOperation.allCases.count + 1)
        XCTAssertNil(rows.first(where: { $0.fileId == "download-1" })?.operation)
    }
}
