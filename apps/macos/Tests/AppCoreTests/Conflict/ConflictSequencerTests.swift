import AppCore
import SyncStore
import XCTest

/// The ordering criteria: AC5 (the data-loss guard), AC13 (the upload race), AC8 (Workspace-native)
/// and the clause-2 suppression the sequencer routes.
///
/// **AC5 is written first and is never weakened.** R2 is that returning the server item before the
/// conflict copy is durable destroys the local bytes, and the header is explicit about why: the
/// clone URL "is unlinked after the completion handler is called", and returning the server's
/// `contentVersion` makes the system "call fetchContents … and replace them on disk".
final class ConflictSequencerTests: XCTestCase {
    private let clone = FileManager.default.temporaryDirectory
        .appendingPathComponent("scr17-clone-\(UUID().uuidString).bin")

    override func setUpWithError() throws {
        try Data("the user's bytes".utf8).write(to: clone)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: clone)
    }

    private func context(
        base: String? = "aa",
        remote: String = "bb",
        remoteChecksum: String? = "1111",
        mimeType: String = DriveMimeType.binary,
        siblings: [String] = []
    ) -> ConflictContext {
        ConflictContext(
            itemIdentifier: "drive:acct:file-1",
            fileId: "file-1",
            parentFileId: "parent-1",
            displayName: "Quarterly plan.pdf",
            mimeType: mimeType,
            remoteContentVersionHex: remote,
            remoteChecksum: remoteChecksum,
            remoteModifiedAt: Date(timeIntervalSince1970: 1_000),
            baseContentComponentHex: base,
            cloneURL: clone,
            localModifiedAt: Date(timeIntervalSince1970: 900),
            siblingNames: siblings,
            machineName: "MacBook"
        )
    }

    private func sequencer(
        shared: SharedLog,
        records: FakeConflictRecords,
        canceller: FakeCanceller,
        uploader: LoggingUploader
    ) -> ConflictSequencer {
        ConflictSequencer(
            domainId: "d",
            records: records,
            uploader: uploader,
            canceller: canceller,
            checksums: LocalChecksum(),
            clock: FixedClock(Date(timeIntervalSince1970: 1_755_000_000))
        )
    }

    // MARK: - AC5 / R2 — the data-loss guard

    /// With the conflict-copy upload failing, the handler gets **no item** and the local bytes are
    /// still on disk.
    ///
    /// *Passes while broken:* the spec's own withdrawn wording, "no Drive write occurred" — the
    /// conflict-copy upload **is** a Drive write and is the very thing being stubbed, so an
    /// implementation that opened a session, failed, and then PATCHed the original anyway would
    /// satisfy it. The assertion is about what survives.
    func testAFailedConflictCopyReturnsNoItemAndLeavesTheLocalBytesOnDisk() async throws {
        let shared = SharedLog()
        let records = FakeConflictRecords()
        let outcome = await sequencer(
            shared: shared,
            records: records,
            canceller: FakeCanceller(shared: shared),
            uploader: LoggingUploader(shared: shared, fails: true)
        ).resolve(context())

        guard case let .copyFailed(reason) = outcome else {
            return XCTFail("a failed copy must not produce a receipt; got \(outcome)")
        }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: clone.path),
            "the local bytes are the only copy that exists; they must survive the failure"
        )
        XCTAssertEqual(
            try Data(contentsOf: clone),
            Data("the user's bytes".utf8),
            "and they must be the same bytes, not a truncated or partial write"
        )
        XCTAssertTrue(records.records.isEmpty, "no record is opened for a copy that never landed")
    }

    /// The one arm that may return the server item carries a receipt, and the receipt names a real
    /// Drive file. The type makes the other spelling unavailable; this asserts the payload is real
    /// rather than a placeholder.
    func testTheSuccessArmCarriesAReceiptNamingTheCommittedDriveFile() async throws {
        let shared = SharedLog()
        let records = FakeConflictRecords()
        let outcome = await sequencer(
            shared: shared,
            records: records,
            canceller: FakeCanceller(shared: shared),
            uploader: LoggingUploader(shared: shared)
        ).resolve(context())

        guard case let .conflictResolved(receipt, record) = outcome else {
            return XCTFail("expected the copy to be preserved; got \(outcome)")
        }
        XCTAssertEqual(receipt.fileId, "copy-1")
        XCTAssertEqual(receipt.parentFileId, "parent-1")
        XCTAssertTrue(receipt.committedName.contains("conflicted copy"))
        // The naming trap: `local*` is the conflict copy, `remote*` is the original.
        XCTAssertEqual(record.localFileId, "copy-1")
        XCTAssertEqual(record.remoteFileId, "file-1")
        XCTAssertEqual(record.remoteDisplayName, "Quarterly plan.pdf")
        XCTAssertEqual(record.cause, .contentDivergence)
        XCTAssertEqual(record.parentFileId, "parent-1")
        XCTAssertEqual(record.machineName, "MacBook")
    }

    /// A `DriveFile` with no id is not a durable copy, and refusing to mint a receipt for it is
    /// what stops an upload that "succeeded" without producing a file from buying the success arm.
    func testAnUploadThatConfirmsWithoutAFileDoesNotBuyTheSuccessArm() async throws {
        let shared = SharedLog()
        let outcome = await sequencer(
            shared: shared,
            records: FakeConflictRecords(),
            canceller: FakeCanceller(shared: shared),
            uploader: LoggingUploader(shared: shared, file: DriveFile(id: "", name: ""))
        ).resolve(context())

        guard case .copyFailed = outcome else {
            return XCTFail("an id-less Drive file must not mint a receipt; got \(outcome)")
        }
    }

    /// A store that refuses the record still leaves the **bytes** durable, so the success arm is
    /// still right. Failing here would retry the whole conflict path on the next save and mint a
    /// second copy of the same bytes — A6's pathological loop, bought for a menu-bar row.
    func testARecordWriteFailureStillReturnsTheReceiptBecauseTheBytesAreDurable() async throws {
        let shared = SharedLog()
        let records = FakeConflictRecords()
        records.openThrows = true
        let outcome = await sequencer(
            shared: shared,
            records: records,
            canceller: FakeCanceller(shared: shared),
            uploader: LoggingUploader(shared: shared)
        ).resolve(context())

        guard case let .conflictResolved(receipt, _) = outcome else {
            return XCTFail("the copy is committed, so the bytes are safe; got \(outcome)")
        }
        XCTAssertEqual(receipt.fileId, "copy-1")
    }

    /// No clone means nothing to preserve. Returning the server item here would be the loss this
    /// feature exists to prevent, dressed as a success.
    func testNoCloneIsAFailureRatherThanASilentServerWins() async throws {
        let shared = SharedLog()
        var context = self.context()
        context = ConflictContext(
            itemIdentifier: context.itemIdentifier,
            fileId: context.fileId,
            parentFileId: context.parentFileId,
            displayName: context.displayName,
            mimeType: context.mimeType,
            remoteContentVersionHex: context.remoteContentVersionHex,
            remoteChecksum: context.remoteChecksum,
            remoteModifiedAt: context.remoteModifiedAt,
            baseContentComponentHex: context.baseContentComponentHex,
            cloneURL: nil,
            localModifiedAt: context.localModifiedAt,
            siblingNames: context.siblingNames,
            machineName: context.machineName
        )
        let outcome = await sequencer(
            shared: shared,
            records: FakeConflictRecords(),
            canceller: FakeCanceller(shared: shared),
            uploader: LoggingUploader(shared: shared)
        ).resolve(context)

        guard case .copyFailed = outcome else {
            return XCTFail("expected a failure; got \(outcome)")
        }
    }

    // MARK: - AC13 — the upload race (clause 4), as an ordering assertion

    /// *Passes while broken:* asserting the cancel and the terminal row independently of the
    /// upload, which is true of an implementation that cancels **afterwards**. The assertion is on
    /// the ordered log.
    func testTheProgressCancelAndTheTerminalRowBothPrecedeTheFirstCopyRequest() async throws {
        let shared = SharedLog()
        let canceller = FakeCanceller(shared: shared)
        canceller.inFlight = true
        let records = FakeConflictRecords()

        let outcome = await sequencer(
            shared: shared,
            records: records,
            canceller: canceller,
            uploader: LoggingUploader(shared: shared)
        ).resolve(context())

        guard case let .conflictResolved(_, record) = outcome else {
            return XCTFail("expected the copy to be preserved; got \(outcome)")
        }
        XCTAssertEqual(record.cause, .uploadRace, "clause 4's cause, not content divergence")
        XCTAssertEqual(
            shared.entries,
            ["progress.cancel", "queueRow.terminal", "copy.upload"],
            "the cancel and the terminal row both come before the first conflict-copy request"
        )
        XCTAssertEqual(canceller.cancelled, ["drive:acct:file-1"])
    }

    /// With nothing in flight, nothing is cancelled — a cancel issued anyway would tear down a
    /// transfer for another item on every ordinary conflict.
    func testNothingIsCancelledWhenNoUploadIsInFlight() async throws {
        let shared = SharedLog()
        let canceller = FakeCanceller(shared: shared)
        canceller.inFlight = false

        _ = await sequencer(
            shared: shared,
            records: FakeConflictRecords(),
            canceller: canceller,
            uploader: LoggingUploader(shared: shared)
        ).resolve(context())

        XCTAssertEqual(canceller.cancelled, [])
        XCTAssertEqual(shared.entries, ["copy.upload"])
    }

    // MARK: - AC8 — Workspace-native

    /// *Passes while broken:* asserting the **absence** of any `modifyItem` with `.contents`, which
    /// SCR-0011 clause 12 explicitly provides for and which passes by silence wherever SCR-0011 is
    /// not yet built. The call is made deliberately.
    func testAWorkspaceNativeItemOpensNoRecordAndReadsNoChecksum() async throws {
        let shared = SharedLog()
        let records = FakeConflictRecords()
        let canceller = FakeCanceller(shared: shared)

        let outcome = await sequencer(
            shared: shared,
            records: records,
            canceller: canceller,
            uploader: LoggingUploader(shared: shared)
        ).resolve(context(mimeType: "application/vnd.google-apps.document"))

        guard case .workspaceNativeExcluded = outcome else {
            return XCTFail("expected exclusion; got \(outcome)")
        }
        XCTAssertTrue(records.records.isEmpty)
        XCTAssertTrue(records.log.isEmpty)
        XCTAssertEqual(shared.entries, [], "not one Drive request from this path")
        XCTAssertEqual(canceller.cancelled, [])
    }

    // MARK: - Clause 2, routed

    /// Byte-identical content suppresses the conflict entirely: no copy, no record.
    func testAByteIdenticalResaveIsAMetadataOnlyReconciliation() async throws {
        let shared = SharedLog()
        let records = FakeConflictRecords()
        let localMD5 = LocalChecksum().checksum(ofFileAt: clone)
        XCTAssertNotNil(localMD5, "the fixture must hash, or this row proves nothing")

        let outcome = await sequencer(
            shared: shared,
            records: records,
            canceller: FakeCanceller(shared: shared),
            uploader: LoggingUploader(shared: shared)
        ).resolve(context(remoteChecksum: localMD5))

        guard case .metadataOnlyReconciliation = outcome else {
            return XCTFail("expected suppression; got \(outcome)")
        }
        XCTAssertEqual(shared.entries, [], "nothing is uploaded")
        XCTAssertTrue(records.records.isEmpty)
    }

    /// Clause 1's match short-circuits before the clone is hashed at all (clause 2a's reason for
    /// existing).
    func testAMatchingBaseVersionProceedsWithoutHashingOrUploading() async throws {
        let shared = SharedLog()
        let records = FakeConflictRecords()

        let outcome = await sequencer(
            shared: shared,
            records: records,
            canceller: FakeCanceller(shared: shared),
            uploader: LoggingUploader(shared: shared)
        ).resolve(context(base: "same", remote: "same"))

        guard case .proceedNormally = outcome else {
            return XCTFail("expected the normal path; got \(outcome)")
        }
        XCTAssertEqual(shared.entries, [])
    }
}
