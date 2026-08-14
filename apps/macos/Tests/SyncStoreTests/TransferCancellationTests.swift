import Foundation
import XCTest

@testable import SyncStore

/// A user's cancellation must survive the failure that cancelling causes.
///
/// This exists because of a real defect, not a hypothetical one. `SCR-0016`'s report called it a
/// flaky test; it reproduced 1 run in 6, and the assertion that failed was that the row reached
/// `cancelled` while the assertion that the completion fired exactly once passed. So the completion
/// was correct and the *row* was wrong, which is the whole shape of the bug: `OnceCompletion` gave
/// the completion an exactly-once guarantee and nothing gave the row one.
///
/// The mechanism, in the upload path: the progress cancellation handler cancels the task, and the
/// task's own `work()` then returns — a return that the upload path can only read as a failure,
/// because from its side a cancelled request and a broken one look identical. Two writers therefore
/// race for every cancellation, and the one that loses is not an error condition. Ordering the
/// handler so the row is marked before the task is cancelled narrows that race but cannot close it,
/// since `work()` writes the row too and can terminalise after the reorder.
///
/// What closes it is here: `cancelled` is absorbing. These tests are at the store rather than at
/// the callback because that is where the guarantee lives — a fix asserted only through the racing
/// caller would be asserted by the same interleaving that made the original test flaky.
final class TransferCancellationTests: StoreTestCase {
    private func uploadRow(fileId: String = "file-1") -> Transfer {
        Transfer(
            domainId: TestData.domain,
            fileId: fileId,
            itemIdentifier: "gdrive:dom:myDrive:\(fileId)",
            direction: .upload,
            operation: .create,
            requestedVersion: "cv-1",
            totalBytes: 2_097_152,
            state: .pending
        )
    }

    private func state(of id: Int64, in fixture: StoreFixture) throws -> TransferState? {
        try fixture.extensionStore.transferPage(
            domainId: TestData.domain,
            states: TransferState.allCases,
            after: nil,
            limit: 100
        )
        .first { $0.id == id }?.state
    }

    /// The exact interleaving the defect reproduced on: the cancel lands, then the cancelled task's
    /// own completion reports the failure it caused. Before this guard the row read `failed`, so a
    /// person who cancelled an upload was told it had gone wrong.
    func testAFailureArrivingAfterACancelDoesNotOverwriteIt() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let row = try fixture.extensionStore.enqueueTransfer(uploadRow())
        let id = try XCTUnwrap(row.id)

        try fixture.extensionStore.finishTransfer(id: id, state: .cancelled)
        try fixture.extensionStore.finishTransfer(
            id: id,
            state: .failed,
            failureStatus: 499,
            failureReason: "transport",
            failureBody: "cancelled by the caller"
        )

        XCTAssertEqual(try state(of: id, in: fixture), .cancelled)
    }

    /// And the losing write leaves nothing behind. A row that kept the failure fields would render
    /// as a cancelled transfer carrying a Drive error, which is a different lie from the first one.
    func testTheLosingWriteLeavesNoFailureFieldsOnTheRow() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let row = try fixture.extensionStore.enqueueTransfer(uploadRow())
        let id = try XCTUnwrap(row.id)

        try fixture.extensionStore.finishTransfer(id: id, state: .cancelled)
        try fixture.extensionStore.finishTransfer(
            id: id,
            state: .failed,
            failureStatus: 503,
            failureReason: "backendError",
            failureBody: "{}"
        )

        let stored = try XCTUnwrap(
            try fixture.extensionStore.transferPage(
                domainId: TestData.domain,
                states: TransferState.allCases,
                after: nil,
                limit: 100
            )
            .first { $0.id == id }
        )
        XCTAssertEqual(stored.state, .cancelled)
        XCTAssertNil(stored.failureStatus)
        XCTAssertNil(stored.failureReason)
        XCTAssertNil(stored.failureBody)
    }

    /// The other side of the race, and the one with the worse failure if it were wrong: an upload
    /// that genuinely reached Drive before the cancel arrived must not be reported as completed
    /// once someone has cancelled it either. The bytes are in Drive; the row says a person stopped
    /// it. That is deliberate — the row records the decision, and `markCancelled` only reaches a
    /// *non-terminal* row, so a transfer that completed before the cancel was requested never gets
    /// here in the first place.
    func testACompletionArrivingAfterACancelDoesNotOverwriteItEither() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let row = try fixture.extensionStore.enqueueTransfer(uploadRow(fileId: "file-2"))
        let id = try XCTUnwrap(row.id)

        try fixture.extensionStore.finishTransfer(id: id, state: .cancelled)
        try fixture.extensionStore.finishTransfer(id: id, state: .completed)

        XCTAssertEqual(try state(of: id, in: fixture), .cancelled)
        XCTAssertNil(
            try fixture.extensionStore.transferPage(
                domainId: TestData.domain,
                states: TransferState.allCases,
                after: nil,
                limit: 100
            )
            .first { $0.id == id }?.completedAt,
            "a cancelled row has no completion time"
        )
    }

    /// Cancelling twice is a no-op rather than a throw. Both handlers can fire on one transfer.
    func testCancellingAnAlreadyCancelledRowIsIdempotent() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let row = try fixture.extensionStore.enqueueTransfer(uploadRow(fileId: "file-3"))
        let id = try XCTUnwrap(row.id)

        try fixture.extensionStore.finishTransfer(id: id, state: .cancelled)
        XCTAssertNoThrow(try fixture.extensionStore.finishTransfer(id: id, state: .cancelled))
        XCTAssertEqual(try state(of: id, in: fixture), .cancelled)
    }

    /// The negative control, and the reason it is here: a guard written slightly too wide would
    /// freeze every terminal row and this suite would still be green. An ordinary transfer must
    /// still finish.
    func testAnUncancelledRowStillReachesItsTerminalState() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let completed = try fixture.extensionStore.enqueueTransfer(uploadRow(fileId: "file-4"))
        let completedId = try XCTUnwrap(completed.id)
        try fixture.extensionStore.finishTransfer(id: completedId, state: .completed)
        XCTAssertEqual(try state(of: completedId, in: fixture), .completed)

        let failed = try fixture.extensionStore.enqueueTransfer(uploadRow(fileId: "file-5"))
        let failedId = try XCTUnwrap(failed.id)
        try fixture.extensionStore.finishTransfer(
            id: failedId,
            state: .failed,
            failureStatus: 500,
            failureReason: "backendError",
            failureBody: "{}"
        )
        XCTAssertEqual(try state(of: failedId, in: fixture), .failed)
    }
}
