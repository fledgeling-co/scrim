import AppCore
import SyncStore
import XCTest

/// Clause 16's row shape, clause 17's routing, and clause 18's guarantee expressed as a type.
final class ConflictRowModelTests: XCTestCase {
    private func record(id: Int64, resolution: ConflictResolution = .bothPresented) -> Conflict {
        var conflict = Conflict(
            domainId: "d",
            localFileId: "copy",
            localDisplayName: "Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf",
            remoteFileId: "original",
            remoteDisplayName: "Quarterly plan.pdf",
            resolution: resolution,
            cause: .contentDivergence
        )
        conflict.id = id
        return conflict
    }

    /// **The naming trap.** `local*` holds this Mac's bytes — the conflict copy — and `remote*` is
    /// the original. A row that read them the natural way round would show the user the file they
    /// did not create as the one that conflicted.
    func testTheRowShowsTheOriginalAsTheNameAndTheCopyInMono() {
        let rows = ConflictRowModel.rows(open: [record(id: 3)], closedUnacknowledged: [])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].originalName, "Quarterly plan.pdf")
        XCTAssertEqual(
            rows[0].conflictCopyName,
            "Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf"
        )
        XCTAssertEqual(rows[0].id, 3)
    }

    func testAnOpenRowOffersTheMocksThreeActionsInItsOrder() {
        let row = ConflictRowModel.rows(open: [record(id: 1)], closedUnacknowledged: [])[0]
        XCTAssertEqual(row.actions, [.compare, .keepMine, .keepTheirs])
    }

    /// Clause 20a — a record that closed because a file was deleted is still shown once, and offers
    /// nothing: there is nothing left to resolve, and a `Keep mine` on a record whose other file is
    /// gone would be a button that cannot do what it says.
    func testAClosedByDeletionRowIsListedAndOffersNoActions() {
        let rows = ConflictRowModel.rows(
            open: [],
            closedUnacknowledged: [record(id: 5, resolution: .closedByDeletion)]
        )
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].kind, .closedByDeletion)
        XCTAssertEqual(rows[0].actions, [])
    }

    func testOpenRowsComeBeforeTheClosuresAwaitingTheirShowing() {
        let rows = ConflictRowModel.rows(
            open: [record(id: 1), record(id: 2)],
            closedUnacknowledged: [record(id: 9, resolution: .closedByDeletion)]
        )
        XCTAssertEqual(rows.map(\.id), [1, 2, 9])
    }

    func testARecordWithNoIdIsDroppedRatherThanRenderedWithoutOne() {
        let unsaved = Conflict(
            domainId: "d",
            localFileId: "copy",
            localDisplayName: "copy.pdf",
            remoteFileId: "original",
            remoteDisplayName: "plan.pdf"
        )
        XCTAssertEqual(ConflictRowModel.rows(open: [unsaved], closedUnacknowledged: []), [])
    }

    // MARK: - Clause 17's routing

    /// The host cannot resolve a conflict itself: `HostStoring` vends `enqueue(_:)` and no
    /// sync-state write at all, and `ExtensionStoring` is the sole writer of conflict rows. So two
    /// of the three actions are commands and one is purely local.
    func testKeepMineAndKeepTheirsAreCommandsAndCompareIsNot() {
        XCTAssertEqual(ConflictAction.keepMine.commandName, .keepMine)
        XCTAssertEqual(ConflictAction.keepTheirs.commandName, .keepTheirs)
        XCTAssertNil(
            ConflictAction.compare.commandName,
            "Compare reveals both files in Finder; it changes nothing and needs no extension"
        )
    }

    func testTheCommandCarriesTheRecordIdAndNothingElse() throws {
        let row = ConflictRowModel.rows(open: [record(id: 42)], closedUnacknowledged: [])[0]
        let command = try XCTUnwrap(
            ConflictRowModel.command(for: .keepMine, row: row, domainId: "d")
        )
        XCTAssertEqual(command.name, .keepMine)
        XCTAssertEqual(command.domainId, "d")
        XCTAssertEqual(ConflictRowModel.conflictId(fromPayload: command.payload), 42)
        // R16 — a payload never carries credential material, and here it carries no file content
        // or name either.
        XCTAssertFalse(command.payload.contains("Quarterly"))
    }

    func testAnUnreadablePayloadYieldsNilRatherThanCrashingTheExtension() {
        XCTAssertNil(ConflictRowModel.conflictId(fromPayload: "not json"))
        XCTAssertNil(ConflictRowModel.conflictId(fromPayload: "{}"))
        XCTAssertNil(ConflictRowModel.conflictId(fromPayload: "{\"conflictId\":\"seven\"}"))
    }

    /// `HostIntent` and `ConflictRowModel` must agree on the payload shape, or the menu bar writes
    /// a command the extension cannot read.
    func testTheHostIntentPayloadIsReadableByTheExtensionsParser() {
        XCTAssertEqual(
            ConflictRowModel.conflictId(fromPayload: HostIntent.keepMine(conflictID: 11).payload),
            11
        )
        XCTAssertEqual(
            ConflictRowModel.conflictId(fromPayload: HostIntent.keepTheirs(conflictID: 12).payload),
            12
        )
        XCTAssertEqual(HostIntent.keepMine(conflictID: 11).commandName, .keepMine)
    }
}

/// Clause 17's extension half, and clause 18 asserted on the wire.
final class ConflictCommandExecutorTests: XCTestCase {
    private var directory: URL!
    private var store: ExtensionStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("scr17-cmd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.test.\(UUID().uuidString)"
        )
    }

    override func tearDownWithError() throws {
        store?.close()
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func seedConflict() throws -> Conflict {
        try store.recordConflict(
            Conflict(
                domainId: "d",
                localFileId: "copy",
                localDisplayName: "plan (conflicted copy — MacBook — 14 Aug).pdf",
                remoteFileId: "original",
                remoteDisplayName: "plan.pdf",
                resolution: .bothPresented
            )
        )
    }

    private func executor(drive: DriveWriting) -> ConflictCommandExecutor {
        ConflictCommandExecutor(
            domainId: "d",
            store: store,
            records: StoreConflictRecords(domainId: "d", store: store),
            drive: drive
        )
    }

    /// `Keep theirs` closes the record and **sends nothing**. Both files keep their names and both
    /// still exist.
    func testKeepTheirsClosesTheRecordAndIssuesNoDriveRequest() async throws {
        let stored = try seedConflict()
        let drive = RecordingDrive()

        let result = await executor(drive: drive).execute(
            Command(domainId: "d", name: .keepTheirs, payload: "{\"conflictId\":\(stored.id!)}")
        )

        XCTAssertEqual(result, .resolved)
        XCTAssertEqual(drive.verbs, [], "nothing on the wire")
        let after = try XCTUnwrap(store.conflictPage(domainId: "d").first)
        XCTAssertEqual(after.resolution, .userResolved)
        XCTAssertNotNil(after.closedAt)
    }

    /// `Keep mine` runs the three renames and closes the record — and issues **no delete**, on any
    /// path (clause 18).
    func testKeepMineSwapsTheNamesWithThreeRenamesAndNoDelete() async throws {
        let stored = try seedConflict()
        let drive = RecordingDrive()

        let result = await executor(drive: drive).execute(
            Command(domainId: "d", name: .keepMine, payload: "{\"conflictId\":\(stored.id!)}")
        )

        XCTAssertEqual(result, .resolved)
        XCTAssertEqual(
            drive.verbs,
            ["files.update", "files.update", "files.update"],
            "three renames — the temporary-name route is unconditional (A4 is not load-bearing)"
        )
        XCTAssertFalse(drive.verbs.contains("files.delete"))
        XCTAssertEqual(
            try XCTUnwrap(store.conflictPage(domainId: "d").first).resolution,
            .userResolved
        )
    }

    /// A command for a record that is already closed, or that never existed, is acknowledged rather
    /// than retried forever: it will never succeed.
    func testACommandForAMissingRecordIsAcknowledgedRatherThanRetried() async throws {
        let drive = RecordingDrive()
        let command = Command(domainId: "d", name: .keepMine, payload: "{\"conflictId\":999}")
        let result = await executor(drive: drive).execute(command)
        XCTAssertEqual(result, .noSuchConflict)
        XCTAssertEqual(drive.verbs, [])
    }

    func testTheExecutorClaimsOnlyItsOwnTwoCommands() {
        XCTAssertTrue(ConflictCommandExecutor.handles(.keepMine))
        XCTAssertTrue(ConflictCommandExecutor.handles(.keepTheirs))
        for other in CommandName.allCases where other != .keepMine && other != .keepTheirs {
            XCTAssertFalse(ConflictCommandExecutor.handles(other), other.rawValue)
        }
    }
}
