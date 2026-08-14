import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// AC3 — the durable queue survives a `SIGKILL` at a deterministic point, and a duplicate
/// in-flight transfer cannot be inserted. Plus R9's lease reclaim.
final class TransferQueueTests: StoreTestCase {
    /// Test-configured lease timeout, at most 2 s per AC3.
    private let leaseTimeout: TimeInterval = 2.0

    /// AC3 in full: populate the queue, claim a row and write byte progress in a separate process,
    /// `SIGKILL` that process after those writes have committed and before any terminal-state
    /// write, then prove on restart that the row is claimable again once the lease has expired.
    func testKilledWriterLeavesAClaimableRowAfterTheLeaseExpires() throws {
        let started = Date()
        let transferId: Int64

        // 1. Populate the queue and close, so what follows is genuinely "on restart".
        do {
            let fixture = try makeFixture(clock: MutableClock(started))
            let enqueued = try fixture.extensionStore.enqueueTransfer(
                TestData.transfer(fileId: "file-1")
            )
            transferId = try XCTUnwrap(enqueued.id)
            fixture.close()
        }

        // 2. Another process claims it and commits byte progress, then blocks.
        let readyFile = directory.appendingPathComponent("ready")
        let helper = try StoreTestSupport.launchHelperUntilReady(
            [
                "claim-then-block", directory.path, TestData.domain, "killed-owner",
                readyFile.path,
            ],
            readyFile: readyFile
        )

        // 3. SIGKILL at the deterministic point AC3 names: after the claim and the progress write
        //    have committed, before any terminal-state write.
        kill(helper.processIdentifier, SIGKILL)
        helper.waitUntilExit()
        XCTAssertEqual(helper.terminationReason, .uncaughtSignal)

        // 4. Restart. The committed work is there; the row is still leased.
        let clock = MutableClock(started)
        let fixture = try makeFixture(clock: clock)
        defer { fixture.close() }

        let afterKill = try XCTUnwrap(try fixture.extensionStore.transfer(id: transferId))
        XCTAssertEqual(afterKill.state, .inFlight, "the claim committed before the kill")
        XCTAssertEqual(afterKill.bytesTransferred, 4_096, "the progress write committed too")
        XCTAssertEqual(afterKill.leaseOwner, "killed-owner")

        // 5. Before the lease expires the row stays leased — the reclaim respects the timeout
        //    rather than sweeping every in-flight row.
        clock.set(started.addingTimeInterval(leaseTimeout / 2))
        XCTAssertEqual(try fixture.extensionStore.reclaimExpiredLeases(leaseTimeout: leaseTimeout), 0)
        XCTAssertNil(try fixture.extensionStore.claimNextTransfer(
            domainId: TestData.domain,
            owner: "next-owner"
        ))

        // 6. Once it has, every non-terminal row is claimable again (R9).
        clock.set(started.addingTimeInterval(leaseTimeout * 5))
        XCTAssertEqual(try fixture.extensionStore.reclaimExpiredLeases(leaseTimeout: leaseTimeout), 1)

        let reclaimed = try XCTUnwrap(try fixture.extensionStore.transfer(id: transferId))
        XCTAssertEqual(reclaimed.state, .pending)
        XCTAssertNil(reclaimed.leaseOwner)
        XCTAssertEqual(
            reclaimed.bytesTransferred,
            4_096,
            "reclaim resumes work rather than discarding the progress already made"
        )

        let claimed = try XCTUnwrap(
            try fixture.extensionStore.claimNextTransfer(
                domainId: TestData.domain,
                owner: "next-owner"
            )
        )
        XCTAssertEqual(claimed.id, transferId)
        XCTAssertEqual(claimed.attemptCount, 2, "the second claim is a second attempt")
    }

    /// AC3's other half: the partial unique index makes a duplicate in-flight transfer impossible
    /// to insert, and — because it is *partial* — permits a fresh one once the first is terminal.
    func testDuplicateInFlightTransferIsRejectedButTerminalRowsDoNotBlock() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let first = try fixture.extensionStore.enqueueTransfer(TestData.transfer(fileId: "file-1"))

        XCTAssertThrowsError(
            try fixture.extensionStore.enqueueTransfer(TestData.transfer(fileId: "file-1"))
        ) { error in
            guard let dbError = error as? DatabaseError else {
                return XCTFail("expected a constraint violation, got \(error)")
            }
            XCTAssertEqual(dbError.resultCode, .SQLITE_CONSTRAINT)
        }

        // A different direction, or a different requested version, is different work.
        XCTAssertNoThrow(
            try fixture.extensionStore.enqueueTransfer(
                TestData.transfer(fileId: "file-1", direction: .upload)
            )
        )
        XCTAssertNoThrow(
            try fixture.extensionStore.enqueueTransfer(
                TestData.transfer(fileId: "file-1", requestedVersion: "cv-2")
            )
        )

        // Once the first is terminal the same work can be queued again.
        try fixture.extensionStore.finishTransfer(id: try XCTUnwrap(first.id), state: .completed)
        XCTAssertNoThrow(
            try fixture.extensionStore.enqueueTransfer(TestData.transfer(fileId: "file-1"))
        )
    }

    /// A claim is one transaction, so two owners cannot hold the same row.
    func testASecondOwnerCannotClaimALeasedRow() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.extensionStore.enqueueTransfer(TestData.transfer(fileId: "file-1"))
        XCTAssertNotNil(
            try fixture.extensionStore.claimNextTransfer(domainId: TestData.domain, owner: "a")
        )
        XCTAssertNil(
            try fixture.extensionStore.claimNextTransfer(domainId: TestData.domain, owner: "b")
        )
    }

    /// Progress and heartbeat writes belong to the lease holder alone.
    func testProgressFromANonHolderIsRejected() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.extensionStore.enqueueTransfer(TestData.transfer(fileId: "file-1"))
        let claimed = try XCTUnwrap(
            try fixture.extensionStore.claimNextTransfer(domainId: TestData.domain, owner: "a")
        )
        let id = try XCTUnwrap(claimed.id)

        XCTAssertThrowsError(
            try fixture.extensionStore.recordTransferProgress(
                id: id,
                owner: "b",
                bytesTransferred: 1,
                sessionUri: nil,
                sessionUriExpiresAt: nil
            )
        ) { XCTAssertEqual($0 as? StoreError, .leaseNotHeld(id: id, owner: "b")) }

        XCTAssertNoThrow(
            try fixture.extensionStore.recordTransferProgress(
                id: id,
                owner: "a",
                bytesTransferred: 2_048,
                sessionUri: "https://upload.example/session",
                sessionUriExpiresAt: Date().addingTimeInterval(604_800)
            )
        )

        let updated = try XCTUnwrap(try fixture.extensionStore.transfer(id: id))
        XCTAssertEqual(updated.bytesTransferred, 2_048)
        XCTAssertEqual(updated.sessionUri, "https://upload.example/session")
        XCTAssertNotNil(
            updated.sessionUriExpiresAt,
            "a resumable session URI expires after about a week, so its expiry is durable (R8)"
        )
    }

    /// Every queue read is paged and ordered (R19).
    func testTransferPageIsBoundedAndOrdered() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        for index in 0..<10 {
            try fixture.extensionStore.enqueueTransfer(
                TestData.transfer(fileId: "file-\(index)")
            )
        }
        let first = try fixture.extensionStore.transferPage(
            domainId: TestData.domain,
            states: TransferState.nonTerminal,
            after: nil,
            limit: 4
        )
        XCTAssertEqual(first.count, 4)
        let second = try fixture.extensionStore.transferPage(
            domainId: TestData.domain,
            states: TransferState.nonTerminal,
            after: first.last?.id,
            limit: 4
        )
        XCTAssertEqual(second.count, 4)
        XCTAssertTrue(
            zip(second, second.dropFirst()).allSatisfy { ($0.id ?? 0) < ($1.id ?? 0) },
            "pages must be ordered by a stable key"
        )
        XCTAssertTrue(Set(first.map(\.id)).isDisjoint(with: Set(second.map(\.id))))
    }
}
