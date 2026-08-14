import FileProvider
import Foundation
import SyncStore
import UniformTypeIdentifiers
import XCTest

@testable import AppCore

/// The three callbacks, driven end to end against a recording Drive writer and a real store.
final class LocalChangeCoordinatorTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private var writer: RecordingDriveWriter!
    private var clock: FixedClock!
    private var sleeper: RecordingSleeper!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try UploadFixtures.makeStore()
        store = made.store
        directory = made.directory
        writer = RecordingDriveWriter()
        clock = FixedClock()
        sleeper = RecordingSleeper()
    }

    override func tearDownWithError() throws {
        store?.close()
        store = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        try super.tearDownWithError()
    }

    private func makeCoordinator() -> LocalChangeCoordinator {
        LocalChangeCoordinator(
            services: LocalChangeServices(
                domainId: UploadFixtures.domainId,
                domainIdentifier: UploadFixtures.domainIdentifier,
                store: store,
                drive: writer,
                clones: DirectoryCloneStore(
                    directory: directory.appendingPathComponent("clones", isDirectory: true)
                ),
                clock: clock,
                sleeper: sleeper,
                jitter: RecordingJitter(),
                owner: "test-owner"
            )
        )
    }

    private func seed(_ item: Item) throws {
        try store.upsertItems([item])
    }

    private func storedItem(
        fileId: String,
        name: String = "report.pdf",
        parentId: String? = EnumerationContainer.myDriveFileId,
        mimeType: String = DriveMimeType.binary,
        isWorkspaceDoc: Bool = false,
        size: Int64 = 1_024
    ) -> Item {
        Item(
            fileId: fileId,
            domainId: UploadFixtures.domainId,
            parentId: parentId,
            name: name,
            mimeType: mimeType,
            remoteSize: size,
            contentVersion: "cv-\(fileId)",
            metadataVersion: "mv-\(fileId)",
            isWorkspaceDoc: isWorkspaceDoc
        )
    }

    private func rows(_ states: [TransferState] = TransferState.allCases) throws -> [Transfer] {
        try store.transferPage(
            domainId: UploadFixtures.domainId,
            states: states,
            after: nil,
            limit: 200
        )
    }

    // MARK: - R8 / AC14 — the row exists before the bytes

    /// Both size classes. Testing only at 2 GB is what left every sub-5 MB create with no
    /// protection at all before the review — a `media` upload killed between request and response
    /// had nothing on disk to recover from, which is Risk 2.
    func testTheQueueRowIsReadableBeforeTheFirstByteAtEverySize() async throws {
        for (label, bytes) in [("1 MB", Int64(1_048_576)), ("2 GB", Int64(2_147_483_648))] {
            let made = try UploadFixtures.makeStore()
            defer {
                made.store.close()
                try? FileManager.default.removeItem(at: made.directory)
            }
            let writer = RecordingDriveWriter()
            writer.idsToGenerate = ["id-\(label)"]
            writer.fileToReturn = UploadFixtures.file(id: "id-\(label)")

            // The double reads the row the moment the first content request arrives, which is the
            // only way to assert "before the first byte" rather than "eventually".
            let observed = RowBox()
            let observing = RowObservingWriter(inner: writer) {
                observed.value = try? made.store.transferPage(
                    domainId: UploadFixtures.domainId,
                    states: TransferState.nonTerminal,
                    after: nil,
                    limit: 10
                ).first
            }

            let coordinator = LocalChangeCoordinator(
                services: LocalChangeServices(
                    domainId: UploadFixtures.domainId,
                    domainIdentifier: UploadFixtures.domainIdentifier,
                    store: made.store,
                    drive: observing,
                    clones: DirectoryCloneStore(
                        directory: made.directory.appendingPathComponent("clones")
                    ),
                    clock: FixedClock(),
                    sleeper: RecordingSleeper(),
                    jitter: RecordingJitter(),
                    owner: "test-owner"
                )
            )
            let payload = try UploadFixtures.makeFile(bytes: bytes, in: made.directory)
            let template = TestItem(itemIdentifier: UploadFixtures.identifier("template-\(label)"))

            let outcome = await coordinator.performCreate(
                template: template,
                fields: [.contents, .filename],
                contents: payload,
                options: []
            )
            XCTAssertNil(outcome.error, "\(label) create failed")

            let row = try XCTUnwrap(observed.value, "\(label): no row existed when bytes moved")
            XCTAssertEqual(row.totalBytes, bytes, "\(label)")
            XCTAssertEqual(row.direction, .upload)
            XCTAssertEqual(row.operation, .create)
            XCTAssertEqual(row.idempotencyKey, "id-\(label)", "\(label): the key is the Drive id")
            XCTAssertNotNil(row.clonePath, "\(label): a resume needs bytes we own")
            XCTAssertEqual(
                row.state,
                .inFlight,
                "\(label): SCR-0001 names the queued state `pending`; a row being driven is inFlight"
            )
        }
    }

    // MARK: - AC4 / R12 — the replayed create

    func testACompletedKeyCompletesWithTheRecordedIdAndIssuesNoRequests() async throws {
        try seed(storedItem(fileId: "already-made"))
        _ = try store.enqueueTransfer(
            Transfer(
                domainId: UploadFixtures.domainId,
                fileId: "already-made",
                itemIdentifier: UploadFixtures.identifier("template-1").rawValue,
                direction: .upload,
                operation: .create,
                requestedVersion: "",
                idempotencyKey: "already-made",
                state: .completed
            )
        )

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performCreate(
            template: TestItem(itemIdentifier: UploadFixtures.identifier("template-1")),
            fields: [.contents],
            contents: nil,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertEqual(
            outcome.item?.itemIdentifier,
            UploadFixtures.identifier("already-made"),
            "the recorded Drive id is what completes"
        )
        XCTAssertEqual(writer.totalRequestCount, 0, "zero HTTP requests on the replay path")
        XCTAssertEqual(writer.listCalls, 0, "and specifically no files.list (AC4, clause 12)")
    }

    /// The non-terminal case: the same pre-generated id is re-sent, Drive's `409` completes with
    /// it, zero content bytes move, and no `files.list` is issued at all.
    func testANonTerminalKeyResendsTheSameIdAndReadsTheConflictAsConfirmation() async throws {
        try seed(storedItem(fileId: "minted-id"))
        _ = try store.enqueueTransfer(
            Transfer(
                domainId: UploadFixtures.domainId,
                fileId: "minted-id",
                itemIdentifier: UploadFixtures.identifier("template-2").rawValue,
                direction: .upload,
                operation: .create,
                requestedVersion: "",
                idempotencyKey: "minted-id",
                state: .pending
            )
        )
        writer.createFailures = [
            DriveWriteFailure(status: 409, reason: "duplicate", message: "already exists")
        ]

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performCreate(
            template: TestItem(itemIdentifier: UploadFixtures.identifier("template-2")),
            fields: [.contents],
            contents: nil,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.item?.itemIdentifier, UploadFixtures.identifier("minted-id"))
        XCTAssertEqual(writer.createCalls.count, 1, "exactly one files.create")
        XCTAssertTrue(
            writer.createCalls[0].patchJSON.contains("\"id\":\"minted-id\""),
            "the replay re-sends the id Drive already issued: \(writer.createCalls[0].patchJSON)"
        )
        XCTAssertEqual(writer.uploadCalls.count, 0, "zero content bytes move")
        XCTAssertEqual(writer.chunkRanges.count, 0)
        XCTAssertEqual(writer.listCalls, 0, "no files.list at all (AC4)")
        XCTAssertEqual(writer.generateIdsCalls, 0, "a replay does not mint a second id")
        XCTAssertEqual(try rows([.completed]).count, 1)
    }

    // MARK: - AC10 / clause 13

    func testACreateSuppressesTheRedundantFetchThatWouldFollowTheUpload() async throws {
        writer.idsToGenerate = ["fresh-id"]
        writer.fileToReturn = UploadFixtures.file(id: "fresh-id")
        let payload = try UploadFixtures.makeFile(bytes: 4_096, in: directory)

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performCreate(
            template: TestItem(itemIdentifier: UploadFixtures.identifier("template-3")),
            fields: [.contents, .filename],
            contents: payload,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertFalse(
            outcome.shouldFetchContent,
            "returning true would have the system re-download the bytes we just uploaded"
        )
        XCTAssertEqual(outcome.stillPendingFields, [])
    }

    // MARK: - AC16 / R3 — no correlation record

    /// Three neighbouring operations within one second produce three independent rows that do not
    /// reference one another.
    ///
    /// The criterion is the *absence of a reference*, not the absence of state: a correct clause
    /// 21a implementation cannot satisfy "no state survives between the three calls", because the
    /// queue row **is** state — and an implementation holding an in-memory create/delete pairing
    /// while writing no row would pass that phrasing.
    func testACreateARenameAndADeleteProduceThreeUnrelatedRows() async throws {
        try seed(storedItem(fileId: "neighbour-b", name: "b.txt"))
        try seed(storedItem(fileId: "neighbour-c", name: "c.txt"))
        writer.idsToGenerate = ["neighbour-a"]
        writer.fileToReturn = UploadFixtures.file(id: "neighbour-a", name: "a.txt")

        let coordinator = makeCoordinator()
        _ = await coordinator.performCreate(
            template: TestItem(
                itemIdentifier: UploadFixtures.identifier("template-a"),
                filename: "a.txt"
            ),
            fields: [.filename],
            contents: nil,
            options: []
        )
        writer.fileToReturn = UploadFixtures.file(id: "neighbour-b", name: "b-renamed.txt")
        _ = await coordinator.performModify(
            item: TestItem(
                itemIdentifier: UploadFixtures.identifier("neighbour-b"),
                filename: "b-renamed.txt"
            ),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.filename],
            contents: nil,
            options: []
        )
        _ = await coordinator.performDelete(
            identifier: UploadFixtures.identifier("neighbour-c"),
            baseVersion: NSFileProviderItemVersion(),
            options: []
        )

        let all = try rows()
        XCTAssertEqual(all.count, 3, "three operations, three rows")
        XCTAssertEqual(
            Set(all.map(\.operation)),
            [.create, .modifyMetadata, .delete],
            "each row records its own operation and nothing about its neighbours"
        )
        // No row references another: the only identifiers a row carries are its own.
        let identifiers = Set(all.map(\.itemIdentifier))
        XCTAssertEqual(identifiers.count, 3)
        for row in all {
            let others = identifiers.subtracting([row.itemIdentifier])
            for field in [row.fileId, row.idempotencyKey ?? "", row.clonePath ?? "", row.failureReason ?? ""] {
                for other in others {
                    XCTAssertFalse(
                        field.contains(other),
                        "row \(row.itemIdentifier) references \(other) — that is a correlation record"
                    )
                }
            }
        }
    }

    // MARK: - AC17 / R24 — the Workspace stub

    func testAnEditedWorkspaceStubIsRestoredRatherThanErroredOrDeleted() async throws {
        try seed(
            storedItem(
                fileId: "doc-1",
                name: "Notes",
                mimeType: "application/vnd.google-apps.document",
                isWorkspaceDoc: true
            )
        )
        let payload = try UploadFixtures.makeFile(bytes: 128, in: directory)

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performModify(
            item: TestItem(
                itemIdentifier: UploadFixtures.identifier("doc-1"),
                filename: "Notes"
            ),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.contents],
            contents: payload,
            options: []
        )

        XCTAssertNil(outcome.error, "this completes successfully — an error here destroys or stalls")
        XCTAssertTrue(
            outcome.shouldFetchContent,
            "the fetch that follows is what restores the stub over the user's edit"
        )
        XCTAssertEqual(outcome.stillPendingFields, [])
        let capabilities = try XCTUnwrap(outcome.item?.capabilities)
        XCTAssertFalse(
            capabilities.contains(.allowsWriting),
            "the stub is not writable; that is what makes this path the terminal edge case"
        )
        XCTAssertEqual(writer.totalRequestCount, 0, "zero Drive write requests")
        XCTAssertEqual(writer.deletedFileIds, [], "zero deleteItem calls")

        // The absence of all four codes, which is what stops the next implementer reaching for one.
        for code in [
            NSFileProviderError.notAuthenticated,
            .cannotSynchronize,
            .excludedFromSync,
            .noSuchItem,
        ] {
            XCTAssertNotEqual((outcome.error as NSError?)?.code, code.rawValue)
        }
    }

    // MARK: - AC11 / R17 / R18 — the trash split

    func testMoveToTrashIsAMetadataUpdateAndIssuesNoDelete() async throws {
        try seed(storedItem(fileId: "trash-me"))
        writer.fileToReturn = UploadFixtures.file(id: "trash-me", trashed: true)

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performModify(
            item: TestItem(
                itemIdentifier: UploadFixtures.identifier("trash-me"),
                parentItemIdentifier: .trashContainer
            ),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.parentItemIdentifier],
            contents: nil,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertEqual(writer.updateCalls.count, 1, "exactly one files.update")
        XCTAssertTrue(writer.updateCalls[0].patchJSON.contains("\"trashed\":true"))
        XCTAssertEqual(writer.uploadCalls.count, 0, "no uploadType and no bytes")
        XCTAssertEqual(writer.deletedFileIds, [], "no deleteItem is issued for a Move to Trash")
        XCTAssertEqual(
            writer.updateCalls[0].addParents,
            [],
            "`.trashContainer` is not a Drive folder and never reaches addParents"
        )
        XCTAssertEqual(writer.updateCalls[0].removeParents, [])
        XCTAssertEqual(try rows([.completed]).first?.operation, .trash)
    }

    func testEmptyTrashIsAPermanentDelete() async throws {
        try seed(storedItem(fileId: "gone-for-good", parentId: EnumerationContainer.trashSentinel))

        let coordinator = makeCoordinator()
        let error = await coordinator.performDelete(
            identifier: UploadFixtures.identifier("gone-for-good"),
            baseVersion: NSFileProviderItemVersion(),
            options: []
        )

        XCTAssertNil(error)
        XCTAssertEqual(writer.deletedFileIds, ["gone-for-good"], "exactly one files.delete")
        XCTAssertNil(
            try store.item(domainId: UploadFixtures.domainId, fileId: "gone-for-good"),
            "already-trashed is the normal input here, not a no-op — the file is gone now"
        )
    }

    func testANonRecursiveDeleteOfANonEmptyDirectoryIsRejectedWithoutDeletingAnything() async throws
    {
        try seed(storedItem(fileId: "folder-1", name: "Folder", mimeType: DriveMimeType.folder))
        try seed(storedItem(fileId: "child-1", name: "child.txt", parentId: "folder-1"))

        let coordinator = makeCoordinator()
        let error = await coordinator.performDelete(
            identifier: UploadFixtures.identifier("folder-1"),
            baseVersion: NSFileProviderItemVersion(),
            options: []
        )

        XCTAssertEqual((error as NSError?)?.code, NSFileProviderError.directoryNotEmpty.rawValue)
        XCTAssertEqual(writer.deletedFileIds, [], "zero files.delete — it would take the subtree")

        // The positive control: with the recursive option the same delete goes through.
        let recursive = await coordinator.performDelete(
            identifier: UploadFixtures.identifier("folder-1"),
            baseVersion: NSFileProviderItemVersion(),
            options: [.recursive]
        )
        XCTAssertNil(recursive)
        XCTAssertEqual(writer.deletedFileIds, ["folder-1"])
    }

    /// The header's already-deleted-remotely guidance: a `404` means the outcome the caller asked
    /// for holds. This is exactly the path clause 11a warns about — without `supportsAllDrives`
    /// every Shared Drive delete would 404 and be read as success — so the request-shape assertion
    /// in `DriveWriteRequestTests` is the other half of this one.
    func testAnAlreadyAbsentItemCompletesAsSuccess() async throws {
        try seed(storedItem(fileId: "vanished"))
        writer.deleteFailures = [
            DriveWriteFailure(status: 404, reason: "notfound", message: "File not found")
        ]

        let coordinator = makeCoordinator()
        let error = await coordinator.performDelete(
            identifier: UploadFixtures.identifier("vanished"),
            baseVersion: NSFileProviderItemVersion(),
            options: []
        )
        XCTAssertNil(error, "the outcome the caller asked for holds (clause 18)")
        XCTAssertEqual(try rows([.completed]).count, 1)
        XCTAssertNil(try store.item(domainId: UploadFixtures.domainId, fileId: "vanished"))
    }

    /// A rejection that is **not** a 404 is a failure, and the row keeps the raw response. The
    /// test above would pass over an implementation that swallowed every delete failure.
    func testARefusedDeleteIsRejectedAndTheRowKeepsTheResponse() async throws {
        try seed(storedItem(fileId: "not-mine"))
        writer.deleteFailures = [
            DriveWriteFailure(
                status: 403,
                reason: "insufficientfilepermissions",
                message: "The user does not have sufficient permissions for this file."
            )
        ]

        let coordinator = makeCoordinator()
        let error = await coordinator.performDelete(
            identifier: UploadFixtures.identifier("not-mine"),
            baseVersion: NSFileProviderItemVersion(),
            options: []
        )

        XCTAssertEqual(
            (error as NSError?)?.code,
            NSFileProviderError.deletionRejected.rawValue,
            "the system re-creates the item on disk, which is right — it still exists on Drive"
        )
        XCTAssertNotNil(
            try store.item(domainId: UploadFixtures.domainId, fileId: "not-mine"),
            "and the local row survives, because nothing was deleted"
        )
        let row = try XCTUnwrap(rows([.failed]).first)
        XCTAssertEqual(row.failureStatus, 403)
        XCTAssertEqual(row.failureReason, "insufficientfilepermissions")
    }

    // MARK: - AC18 / R25

    func testAFileOverFiveTerabytesFailsItsRowBeforeAnyRequestIsIssued() async throws {
        try seed(storedItem(fileId: "huge", size: DriveUploadLimits.maximumFileBytes + 1))

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performModify(
            item: TestItem(itemIdentifier: UploadFixtures.identifier("huge")),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.contents],
            contents: nil,
            options: []
        )

        XCTAssertNotNil(outcome.error)
        XCTAssertEqual(writer.totalRequestCount, 0, "not one request, let alone hours of them")
        let row = try XCTUnwrap(rows([.failed]).first)
        XCTAssertEqual(row.failureReason, "fileTooLarge")
        XCTAssertTrue(
            (row.failureBody ?? "").contains("5 TB"),
            "the reason names the limit: \(row.failureBody ?? "-")"
        )
    }

    // MARK: - R4's known gap — contents and filename in one request

    /// The header says those two fields "should be synced together" or other devices observe a
    /// name/bytes mismatch, so they ride one request rather than two.
    func testAContentAndNameChangeTravelInOneRequestCarryingBoth() async throws {
        try seed(storedItem(fileId: "both-1"))
        writer.fileToReturn = UploadFixtures.file(id: "both-1", name: "renamed.pdf")
        let payload = try UploadFixtures.makeFile(bytes: 2_048, in: directory)

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performModify(
            item: TestItem(
                itemIdentifier: UploadFixtures.identifier("both-1"),
                filename: "renamed.pdf"
            ),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.contents, .filename],
            contents: payload,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertEqual(writer.uploadCalls.count, 1, "one request, not one for each field")
        XCTAssertEqual(writer.uploadCalls[0].uploadType, "multipart")
        XCTAssertEqual(writer.updateCalls.count, 0, "no separate metadata PATCH")
    }

    // MARK: - R23 — local-only fields

    func testTagsAndExtendedAttributesArePersistedLocallyWithNoDriveWrite() async throws {
        try seed(storedItem(fileId: "tagged-1"))

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performModify(
            item: TestItem(
                itemIdentifier: UploadFixtures.identifier("tagged-1"),
                extendedAttributes: ["com.apple.quarantine": Data("q".utf8)],
                tagData: Data([0x01, 0x02])
            ),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.tagData, .extendedAttributes],
            contents: nil,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertEqual(
            writer.totalRequestCount,
            0,
            "a 50-unit files.update carrying nothing Drive stores is a request with no effect"
        )
        let attributes = try store.itemAttributes(
            domainId: UploadFixtures.domainId,
            fileId: "tagged-1"
        )
        XCTAssertEqual(attributes[ItemAttribute.tagDataKey], Data([0x01, 0x02]))
        XCTAssertEqual(
            attributes[ItemAttribute.extendedAttributePrefix + "com.apple.quarantine"],
            Data("q".utf8)
        )
    }
}

/// A `Sendable` box, so the observation the closure makes is reachable from the test body.
final class RowBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Transfer?
    var value: Transfer? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

/// Wraps a writer and runs a closure the first time a content request arrives, which is how R8's
/// "before the first byte" becomes assertable rather than merely eventual.
final class RowObservingWriter: DriveWriting, @unchecked Sendable {
    private let inner: RecordingDriveWriter
    private let onFirstByte: @Sendable () -> Void
    private let lock = NSLock()
    private var fired = false

    init(inner: RecordingDriveWriter, onFirstByte: @escaping @Sendable () -> Void) {
        self.inner = inner
        self.onFirstByte = onFirstByte
    }

    private func fireOnce() {
        lock.lock()
        let shouldFire = !fired
        fired = true
        lock.unlock()
        if shouldFire { onFirstByte() }
    }

    func generateFileIds(count: Int) async throws -> [String] {
        try await inner.generateFileIds(count: count)
    }

    func createMetadata(_ patch: DriveMetadataPatch) async throws -> DriveFile {
        try await inner.createMetadata(patch)
    }

    func updateMetadata(
        fileId: String,
        patch: DriveMetadataPatch,
        addParents: [String],
        removeParents: [String]
    ) async throws -> DriveFile {
        try await inner.updateMetadata(
            fileId: fileId,
            patch: patch,
            addParents: addParents,
            removeParents: removeParents
        )
    }

    func uploadWholeFile(
        fileId: String?,
        patch: DriveMetadataPatch,
        plan: UploadPlan,
        fileURL: URL,
        contentType: String,
        addParents: [String],
        removeParents: [String]
    ) async throws -> DriveFile {
        fireOnce()
        return try await inner.uploadWholeFile(
            fileId: fileId,
            patch: patch,
            plan: plan,
            fileURL: fileURL,
            contentType: contentType,
            addParents: addParents,
            removeParents: removeParents
        )
    }

    func startResumableSession(
        fileId: String?,
        patch: DriveMetadataPatch,
        totalBytes: Int64,
        contentType: String,
        addParents: [String],
        removeParents: [String]
    ) async throws -> URL {
        fireOnce()
        return try await inner.startResumableSession(
            fileId: fileId,
            patch: patch,
            totalBytes: totalBytes,
            contentType: contentType,
            addParents: addParents,
            removeParents: removeParents
        )
    }

    func putChunk(
        sessionUri: URL,
        fileURL: URL,
        byteRange: Range<Int64>,
        totalBytes: Int64
    ) async throws -> ResumableAnswer {
        fireOnce()
        return try await inner.putChunk(
            sessionUri: sessionUri,
            fileURL: fileURL,
            byteRange: byteRange,
            totalBytes: totalBytes
        )
    }

    func probeSession(sessionUri: URL, totalBytes: Int64) async throws -> ResumableAnswer {
        try await inner.probeSession(sessionUri: sessionUri, totalBytes: totalBytes)
    }

    func deleteFile(fileId: String) async throws {
        try await inner.deleteFile(fileId: fileId)
    }
}
