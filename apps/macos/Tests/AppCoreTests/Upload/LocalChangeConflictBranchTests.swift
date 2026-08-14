import FileProvider
import Foundation
import SyncStore
import UniformTypeIdentifiers
import XCTest

@testable import AppCore

/// SCR-0017's branch **inside** the SCR-0007 callback: how each `ConflictOutcome` becomes a
/// completion, and the two properties the ordering rests on.
final class LocalChangeConflictBranchTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private var writer: RecordingDriveWriter!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try UploadFixtures.makeStore()
        store = made.store
        directory = made.directory
        writer = RecordingDriveWriter()
    }

    override func tearDownWithError() throws {
        store?.close()
        store = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        try super.tearDownWithError()
    }

    /// A gate that answers whatever the test says, and records what it was asked.
    final class ScriptedGate: ConflictResolving, @unchecked Sendable {
        private let lock = NSLock()
        private let outcome: ConflictOutcome
        private(set) var requests: [ConflictRequest] = []
        /// The clone's bytes **as the gate saw them**. Read here rather than after the callback
        /// returns, because a clone belonging to a completed transfer is discarded on the way out —
        /// which is correct behaviour and would make a later read look like a missing clone.
        private(set) var cloneBytes: [Data] = []

        init(_ outcome: ConflictOutcome) { self.outcome = outcome }

        func evaluate(_ request: ConflictRequest) async -> ConflictOutcome {
            let bytes = request.cloneURL.flatMap { try? Data(contentsOf: $0) }
            lock.lock()
            requests.append(request)
            if let bytes { cloneBytes.append(bytes) }
            lock.unlock()
            return outcome
        }
    }

    private func coordinator(gate: ConflictResolving?) -> LocalChangeCoordinator {
        LocalChangeCoordinator(
            services: LocalChangeServices(
                domainId: UploadFixtures.domainId,
                domainIdentifier: UploadFixtures.domainIdentifier,
                store: store,
                drive: writer,
                clones: DirectoryCloneStore(
                    directory: directory.appendingPathComponent("clones", isDirectory: true)
                ),
                owner: "test-owner",
                conflicts: gate
            )
        )
    }

    private func seedItem(fileId: String = "file-1") throws {
        try store.upsertItems([
            Item(
                fileId: fileId,
                domainId: UploadFixtures.domainId,
                parentId: EnumerationContainer.myDriveFileId,
                name: "report.pdf",
                mimeType: DriveMimeType.binary,
                remoteSize: 12,
                contentVersion: "stored-cv",
                metadataVersion: "stored-mv"
            )
        ])
    }

    private func contents() throws -> URL {
        let url = directory.appendingPathComponent("incoming-\(UUID().uuidString).bin")
        try Data("local bytes".utf8).write(to: url)
        return url
    }

    private func receipt() -> ConflictCopyReceipt {
        ConflictCopyReceipt.confirmed(
            driveFile: DriveFile(id: "copy-1", name: "report (conflicted copy).pdf", size: 11),
            parentFileId: "parent"
        )!
    }

    private func modify(gate: ConflictResolving?) async throws -> WriteOutcome {
        try seedItem()
        let url = try contents()
        return await coordinator(gate: gate).performModify(
            item: TestItem(itemIdentifier: UploadFixtures.identifier("file-1")),
            baseVersion: NSFileProviderItemVersion(
                contentVersion: Data("base".utf8),
                metadataVersion: Data("mv".utf8)
            ),
            changedFields: [.contents],
            contents: url,
            options: []
        )
    }

    // MARK: - The success arm

    /// Clause 9 — the **server's** item, with `shouldFetchContent` set. The header's own
    /// instruction for exactly this case: "If the content of the item as described by createdItem
    /// does not match the content from url, the provider should set shouldFetchContent … The
    /// content from the provider will then be fetched and propagated to disk."
    func testAResolvedConflictReturnsTheServerItemAndAsksForARefetch() async throws {
        let outcome = try await modify(
            gate: ScriptedGate(
                .conflictResolved(
                    receipt: receipt(),
                    record: Conflict(
                        domainId: UploadFixtures.domainId,
                        localFileId: "copy-1",
                        localDisplayName: "report (conflicted copy).pdf",
                        remoteFileId: "file-1",
                        remoteDisplayName: "report.pdf"
                    )
                )
            )
        )

        XCTAssertNil(outcome.error)
        XCTAssertNotNil(outcome.item, "the server item is the final state for the original id")
        XCTAssertEqual(outcome.item?.itemVersion?.contentVersion, Data("stored-cv".utf8))
        XCTAssertTrue(outcome.shouldFetchContent)
        // Clause 9's other half: **the original Drive file is not written to.**
        XCTAssertTrue(
            writer.wroteNothing,
            "the conflict path must not also PATCH the original: \(writer.updateCalls)"
        )
    }

    // MARK: - The failure arm (AC5, at the callback)

    /// Clause 8 — **no item**, and an error the system treats as transient so it keeps the local
    /// copy and retries. This is the same guard as the sequencer's, asserted where the completion
    /// handler actually is.
    func testAFailedCopyReturnsNoItemAndNeverTouchesTheOriginal() async throws {
        let outcome = try await modify(gate: ScriptedGate(.copyFailed(reason: "upload refused")))

        XCTAssertNil(outcome.item, "R2 — returning the server item here is what destroys the bytes")
        XCTAssertNotNil(outcome.error)
        XCTAssertTrue(
            writer.wroteNothing,
            "and nothing was written to the original either"
        )

        // The three codes the header says make the system **back off** rather than retry — and
        // `excludedFromSync` specifically has it download the item and then call `deleteItem`.
        let error = try XCTUnwrap(outcome.error)
        if error.domain == NSFileProviderErrorDomain {
            for banned: NSFileProviderError.Code in [
                .excludedFromSync, .notAuthenticated, .cannotSynchronize,
            ] {
                XCTAssertNotEqual(error.code, banned.rawValue, "\(banned) makes the system back off")
            }
        } else {
            XCTAssertEqual(
                error.domain,
                NSCocoaErrorDomain,
                "errors must be in NSCocoaErrorDomain or NSFileProviderErrorDomain"
            )
        }
    }

    /// A clone is a **full copy of the file**, so one orphaned per failed attempt is unbounded
    /// growth in the App Group container — and the conflict path clones before any queue row
    /// exists, so nothing else would ever remove it. The system keeps its own copy of the local
    /// bytes and the retry arrives with a fresh `contents` URL, so ours buys nothing.
    func testAFailedCopyLeavesNoOrphanCloneBehind() async throws {
        _ = try await modify(gate: ScriptedGate(.copyFailed(reason: "upload refused")))
        XCTAssertEqual(clonesOnDisk(), [], "an unowned clone must not outlive the attempt")
    }

    /// The mirror of it: once a row owns the clone, the clone stays — SCR-0007's rule is that a
    /// `failed` row keeps its clone for the retry to resume from, and dropping it there would
    /// delete the bytes the resume needs.
    func testAnOwnedCloneSurvivesTheAttemptItBelongsTo() async throws {
        writer.uploadFailures = [DriveWriteFailure(status: 500, message: "refused")]
        _ = try await modify(gate: ScriptedGate(.proceedNormally))
        XCTAssertFalse(
            clonesOnDisk().isEmpty,
            "a failed row's clone is what the retry resumes from"
        )
    }

    private func clonesOnDisk() -> [String] {
        let clones = directory.appendingPathComponent("clones", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(atPath: clones.path)) ?? []).sorted()
    }

    // MARK: - The pass-through arms

    func testProceedNormallyFallsThroughToTheOrdinarySCR0007Upload() async throws {
        let outcome = try await modify(gate: ScriptedGate(.proceedNormally))
        XCTAssertNil(outcome.error)
        XCTAssertFalse(
            writer.uploadCalls.isEmpty,
            "the normal upload path runs untouched when there is no conflict"
        )
    }

    /// Clause 2 — nothing is uploaded and no record is opened; the item completes as it stood.
    func testAMetadataOnlyReconciliationUploadsNothing() async throws {
        let outcome = try await modify(gate: ScriptedGate(.metadataOnlyReconciliation))
        XCTAssertNil(outcome.error)
        XCTAssertNotNil(outcome.item)
        XCTAssertTrue(writer.wroteNothing)
    }

    func testWorkspaceNativeExclusionFallsThroughRatherThanShortCircuiting() async throws {
        let outcome = try await modify(gate: ScriptedGate(.workspaceNativeExcluded))
        XCTAssertNil(outcome.error)
    }

    // MARK: - The gate is only consulted where it can help

    /// A build with the gate unwired takes byte-for-byte the SCR-0007 path it always took. Without
    /// this, "SCR-0017 is optional" would be a claim rather than a property.
    func testAnUnwiredGateLeavesTheUploadPathUnchanged() async throws {
        let outcome = try await modify(gate: nil)
        XCTAssertNil(outcome.error)
        XCTAssertFalse(writer.uploadCalls.isEmpty)
    }

    /// The clone is taken **before** the gate runs, because the conflict path has to hash it and
    /// then upload it and the system unlinks the URL the moment the handler returns. Asserted by
    /// the gate receiving a clone URL that is not the system's own.
    func testTheGateReceivesOurOwnCloneRatherThanTheSystemsURL() async throws {
        try seedItem()
        let url = try contents()
        let gate = ScriptedGate(.proceedNormally)

        _ = await coordinator(gate: gate).performModify(
            item: TestItem(itemIdentifier: UploadFixtures.identifier("file-1")),
            baseVersion: NSFileProviderItemVersion(
                contentVersion: Data("base".utf8),
                metadataVersion: Data("mv".utf8)
            ),
            changedFields: [.contents],
            contents: url,
            options: []
        )

        let request = try XCTUnwrap(gate.requests.first)
        let clone = try XCTUnwrap(request.cloneURL)
        XCTAssertNotEqual(clone, url, "the gate must not be handed the system-owned URL")
        XCTAssertTrue(clone.path.contains("clones"))
        XCTAssertEqual(gate.cloneBytes, [Data("local bytes".utf8)])
        // And the base version travels as hex, so it is comparable with a stored `contentVersion`.
        XCTAssertEqual(request.baseContentComponentHex, ItemMapping.hex(Data("base".utf8)))
    }

    /// A metadata-only modification never reaches the conflict path: there are no local bytes to
    /// preserve, and running detection would cost a `files.get` on every rename.
    func testAMetadataOnlyModificationDoesNotConsultTheGate() async throws {
        try seedItem()
        let gate = ScriptedGate(.copyFailed(reason: "should never be asked"))

        let outcome = await coordinator(gate: gate).performModify(
            item: TestItem(
                itemIdentifier: UploadFixtures.identifier("file-1"),
                filename: "renamed.pdf"
            ),
            baseVersion: NSFileProviderItemVersion(
                contentVersion: Data("base".utf8),
                metadataVersion: Data("mv".utf8)
            ),
            changedFields: [.filename],
            contents: nil,
            options: []
        )

        XCTAssertEqual(gate.requests.count, 0)
        XCTAssertNil(outcome.error)
    }
}

extension RecordingDriveWriter {
    /// Nothing reached Drive at all — no create, no update, no content, no delete. AC5's assertion
    /// is about what survives rather than about what was sent, and this is the "was sent" half of
    /// clause 9's "the original Drive file shall not be written to".
    var wroteNothing: Bool {
        createCalls.isEmpty && updateCalls.isEmpty && uploadCalls.isEmpty
            && sessionStarts.isEmpty && deletedFileIds.isEmpty
    }
}
