import AppCore
import SyncStore
import XCTest

/// Clause 1's pre-commit read, Q5's "no `files.list` on the conflict path", and AC7's request-log
/// assertion.
final class ConflictGateTests: XCTestCase {
    /// A `DriveFileReading` that records every id it was asked for and can refuse.
    final class RecordingReader: DriveFileReading, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var requested: [String] = []
        private(set) var resourceKeysSeen: [[String: String]] = []
        var file = DriveFile(id: "file-1", name: "plan.pdf", parents: ["parent-1"], md5Checksum: "ffff")
        var throws_ = false

        func getFile(id: String, resourceKeys: [String: String]) async throws -> DriveFile {
            lock.lock()
            requested.append(id)
            resourceKeysSeen.append(resourceKeys)
            lock.unlock()
            if throws_ { throw DriveWriteFailure(status: 503, message: "offline") }
            return file
        }
    }

    private var directory: URL!
    private var fixture: ConflictGateFixture!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("scr17-gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fixture = try ConflictGateFixture(directory: directory)
    }

    override func tearDownWithError() throws {
        fixture = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func request(fileId: String = "file-1") -> ConflictRequest {
        ConflictRequest(
            itemIdentifier: "gdrive:d:myDrive:\(fileId)",
            fileId: fileId,
            baseContentComponentHex: "stale",
            cloneURL: nil,
            localModifiedAt: nil
        )
    }

    // MARK: - Clause 13 comes before the network call

    /// AC8's other half: a Workspace-native item issues **zero** Drive requests from this path, so
    /// the classification cannot come from a `files.get` we would have to send in order to learn
    /// the MIME type.
    func testAWorkspaceNativeItemIsExcludedWithoutASingleDriveRequest() async throws {
        try fixture.seed(
            fileId: "doc-1",
            mimeType: "application/vnd.google-apps.document"
        )
        let reader = RecordingReader()
        let gate = fixture.gate(reader: reader)

        let outcome = await gate.evaluate(request(fileId: "doc-1"))
        guard case .workspaceNativeExcluded = outcome else {
            return XCTFail("expected exclusion; got \(outcome)")
        }
        XCTAssertEqual(reader.requested, [], "not one request")
    }

    // MARK: - A7 — one `files.get`, never a `files.list`

    func testThePreCommitReadIsExactlyOneFilesGetForTheItem() async throws {
        try fixture.seed(fileId: "file-1", mimeType: DriveMimeType.binary, resourceKey: "rk-1")
        let reader = RecordingReader()
        let gate = fixture.gate(reader: reader)

        _ = await gate.evaluate(request())

        XCTAssertEqual(reader.requested, ["file-1"], "one read, for this item")
        XCTAssertEqual(
            reader.resourceKeysSeen.first,
            ["file-1": "rk-1"],
            "a link-shared ancestor's resource key travels with the read or the read 404s"
        )
    }

    /// **Q5 as a type property.** The conflict path is handed a `DriveFileReading`, which declares
    /// one method and no `files.list` at all — so a network round trip inside a rename is not
    /// something a call site could add by accident. AC7's request-log assertion is the same fact
    /// read off the other end.
    func testTheReadSeamDeclaresNoListingCall() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/AppCore/Conflict/DriveFileReading.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(source.isEmpty, "the scan read nothing — the scan itself is broken")
        for banned in ["listFiles", "searchFiles", "listChanges"] {
            XCTAssertFalse(source.contains(banned), "\(banned) has no business on the conflict path")
        }
        XCTAssertTrue(source.contains("getFile"))
    }

    // MARK: - The failed read

    /// **The safe arm.** A failed pre-commit read means we cannot tell whether the remote moved;
    /// proceeding would let the ordinary `files.update` overwrite a change we merely failed to
    /// observe, which is the one outcome this feature exists to prevent.
    func testAFailedPreCommitReadFailsTheModificationRatherThanProceeding() async throws {
        try fixture.seed(fileId: "file-1", mimeType: DriveMimeType.binary)
        let reader = RecordingReader()
        reader.throws_ = true

        let outcome = await fixture.gate(reader: reader).evaluate(request())
        guard case .copyFailed = outcome else {
            return XCTFail("expected the safe arm; got \(outcome)")
        }
    }

    // MARK: - No row

    /// An item this store has never seen is SCR-0007's business, not a conflict. Inventing one here
    /// would be a false positive on the very first save.
    func testAnUnknownItemProceedsRatherThanConflicting() async throws {
        let reader = RecordingReader()
        let outcome = await fixture.gate(reader: reader).evaluate(request(fileId: "never-seen"))
        guard case .proceedNormally = outcome else {
            return XCTFail("expected the normal path; got \(outcome)")
        }
        XCTAssertEqual(reader.requested, [], "and no Drive request for a row we do not have")
    }

    // MARK: - Clause 7's sibling names come from the store

    func testTheSiblingNamesAreReadFromTheItemsTable() throws {
        try fixture.seed(fileId: "file-1", mimeType: DriveMimeType.binary)
        try fixture.seed(fileId: "file-2", mimeType: DriveMimeType.binary, name: "other.pdf")
        let gate = fixture.gate(reader: RecordingReader())

        let names = gate.siblingNames(parentId: "parent-1")
        XCTAssertEqual(Set(names), ["plan.pdf", "other.pdf"])
        XCTAssertEqual(gate.siblingNames(parentId: nil), [])
    }
}

/// A real store plus the gate over it, so the sibling read and the row read are the shipping ones.
final class ConflictGateFixture {
    let store: ExtensionStore
    let domainId = "d"

    init(directory: URL) throws {
        store = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.test.\(UUID().uuidString)"
        )
    }

    deinit { store.close() }

    func seed(
        fileId: String,
        mimeType: String,
        name: String = "plan.pdf",
        resourceKey: String? = nil
    ) throws {
        try store.upsertItems([
            Item(
                fileId: fileId,
                domainId: domainId,
                parentId: "parent-1",
                name: name,
                mimeType: mimeType,
                contentVersion: "stored",
                metadataVersion: "meta",
                resourceKey: resourceKey
            )
        ])
    }

    func gate(reader: DriveFileReading) -> ConflictGate {
        ConflictGate(
            domainId: domainId,
            store: store,
            reader: reader,
            sequencer: ConflictSequencer(
                domainId: domainId,
                records: NoOpConflictRecords(),
                uploader: NoOpUploader(),
                canceller: NoOpCanceller()
            ),
            machineName: "MacBook"
        )
    }
}

struct NoOpConflictRecords: ConflictRecordWriting {
    @discardableResult func open(_ conflict: Conflict) throws -> Conflict { conflict }
    func close(id: Int64, resolution: ConflictResolution, at closedAt: Date) throws {}
    func recordSwapStep(id: Int64, step: ConflictSwapStep?) throws {}
    func reopen(id: Int64) throws {}
    func markTrashed(id: Int64, side: ConflictSide, isTrashed: Bool) throws {}
    func acknowledgeClosure(id: Int64, at acknowledgedAt: Date) throws {}
    func conflicts(involving fileIds: [String], openOnly: Bool) throws -> [Conflict] { [] }
}

struct NoOpUploader: ConflictCopyUploading {
    func uploadCopy(
        cloneURL: URL,
        name: String,
        parentFileId: String,
        contentType: String
    ) async throws -> DriveFile {
        DriveFile(id: "copy", name: name, parents: [parentFileId])
    }
}

struct NoOpCanceller: InFlightUploadCancelling {
    func cancelInFlightUpload(itemIdentifier: String) -> Bool { false }
    func hasInFlightUpload(itemIdentifier: String) -> Bool { false }
}
