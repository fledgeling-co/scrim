import AppComposition
import FileProvider
@testable import SyncStore
import XCTest

@testable import AppCore
@testable import FileProviderExtension

/// SCR-0020 AC5 — the queue is drained, and a row this build cannot execute survives.
///
/// The handler set under test is the **production** one, assembled by `ExtensionAssembly`, not a
/// set of doubles: the criterion is that a row reaches the executor the shipping extension wires,
/// and a test that built its own handlers would be asserting about itself.
final class CommandDrainTests: CompositionTestCase {
    private var store: ExtensionStore!
    private var host: HostStore!
    private let domainId = ExtensionAssemblyFixtures.domainIdentifier

    override func setUpWithError() throws {
        try super.setUpWithError()
        let locator = DirectoryAppGroupLocator(directory: directory)
        host = try HostStore.open(locator: locator)
        store = try ExtensionStore.open(locator: locator)
        try StoreAccountRecords(reader: host, writer: host)
            .upsert(ExtensionAssemblyFixtures.record)
    }

    override func tearDownWithError() throws {
        store?.close()
        host?.close()
        store = nil
        host = nil
        try super.tearDownWithError()
    }

    private func makeDrain() throws -> CommandDrain {
        let assembled = try XCTUnwrap(
            ExtensionAssembly.assemble(
                domain: ExtensionAssemblyFixtures.domain,
                store: store,
                clientID: ExtensionAssemblyFixtures.clientID,
                containerURL: directory,
                stagingDirectory: { self.directory }
            )
        )
        return assembled.commandDrain
    }

    @discardableResult
    private func enqueue(_ name: CommandName, payload: String = "{}") throws -> Command {
        try host.enqueue(Command(domainId: domainId, name: name, payload: payload))
    }

    /// Writes a row whose `name` is not a `CommandName` this build knows — the shape a newer
    /// build's row has. It goes in as raw SQL because `Command` cannot express it, which is the
    /// point.
    private func enqueueUnknownName(_ name: String) throws {
        try host.store.writeCommandQueue("test.enqueueUnknown") { db in
            try db.execute(
                sql: """
                    INSERT INTO commands (domain_id, name, payload, enqueued_at, state)
                    VALUES (?, ?, '{}', ?, 'pending')
                    """,
                arguments: [self.domainId, name, Date()]
            )
        }
    }

    private func state(of id: Int64) throws -> CommandState? {
        try host.store.read { db in
            try String.fetchOne(db, sql: "SELECT state FROM commands WHERE id = ?", arguments: [id])
        }
        .flatMap(CommandState.init(rawValue:))
    }

    // MARK: - The rows that are executed

    /// `keepTheirs` closes the record and changes no names, so the whole path runs offline —
    /// which makes it the one conflict command that can be asserted end to end in this lane.
    func testAConflictCommandReachesTheExecutorAndClosesTheRecord() async throws {
        let conflict = try store.recordConflict(
            Conflict(
                domainId: domainId,
                localFileId: "file-local",
                localDisplayName: "Notes (conflict).txt",
                remoteFileId: "file-remote",
                remoteDisplayName: "Notes.txt"
            )
        )
        let conflictId = try XCTUnwrap(conflict.id)
        let row = try enqueue(.keepTheirs, payload: "{\"conflictId\":\(conflictId)}")

        try await makeDrain().drainOnce()

        XCTAssertEqual(try state(of: XCTUnwrap(row.id)), .acknowledged)
        XCTAssertEqual(
            try store.openConflictPage(domainId: domainId, after: nil, limit: 10).count,
            0,
            "the record is still open, so the command never reached ConflictCommandExecutor"
        )
    }

    /// `keepMine` for a record that no longer exists. It is acknowledged rather than retried
    /// forever — a command for a conflict that is gone will never succeed — and the point here is
    /// that the row **reached the executor**, which is what AC5 asks.
    func testAKeepMineRowIsMarkedDone() async throws {
        let row = try enqueue(.keepMine, payload: "{\"conflictId\":424242}")
        try await makeDrain().drainOnce()
        XCTAssertEqual(try state(of: XCTUnwrap(row.id)), .acknowledged)
    }

    /// SCR-0019's two names and SCR-0016's one, each reaching its own drain. The payloads name
    /// nothing, so each feature's "this command cannot be carried out" arm runs — no network, and
    /// still a row that is consumed by the right executor.
    func testPinAndEvictionRowsReachTheirOwnDrains() async throws {
        let pin = try enqueue(.pinRoot)
        let unpin = try enqueue(.unpinRoot)
        let free = try enqueue(.freeUpSpace)

        try await makeDrain().drainOnce()

        XCTAssertEqual(try state(of: XCTUnwrap(pin.id)), .failed)
        XCTAssertEqual(try state(of: XCTUnwrap(unpin.id)), .failed)
        XCTAssertEqual(try state(of: XCTUnwrap(free.id)), .failed)
    }

    // MARK: - The rows that are left alone

    /// The one that matters most. Both processes share this table and an older build must not
    /// destroy a newer build's row: it stays `pending`, is reported by name, and is executed by
    /// the next build that understands it.
    func testAnUnknownCommandNameIsLeftAloneRatherThanConsumed() async throws {
        try enqueueUnknownName("archiveEverything")
        let known = try enqueue(.keepMine, payload: "{\"conflictId\":1}")

        let outcome = try await makeDrain().drainOnce()

        XCTAssertEqual(outcome.unknownNames, ["archiveEverything"])
        XCTAssertEqual(
            try host.store.read { db in
                try String.fetchOne(
                    db,
                    sql: "SELECT state FROM commands WHERE name = 'archiveEverything'"
                )
            },
            "pending",
            "an older build consumed a newer build's row, destroying the user's intent"
        )
        // The pass still did its work — a tolerant drain, not a stalled one.
        XCTAssertEqual(try state(of: XCTUnwrap(known.id)), .acknowledged)
    }

    /// A name this build spells but has no executor for. `retryTransfer` belongs to SCR-0007's
    /// queue; acknowledging it here because the name happens to be spellable would be the same
    /// destruction with a nicer spelling.
    func testARecognisedNameWithNoExecutorIsLeftPending() async throws {
        let row = try enqueue(.retryTransfer, payload: "{\"transferId\":1}")

        let outcome = try await makeDrain().drainOnce()

        XCTAssertEqual(outcome.unhandledNames, [.retryTransfer])
        XCTAssertEqual(try state(of: XCTUnwrap(row.id)), .pending)
    }

    /// The positive control on the counting: an empty queue is a real state and must not look
    /// like a drain that read nothing.
    func testAnEmptyQueueIsReportedAsEmpty() async throws {
        let outcome = try await makeDrain().drainOnce()
        XCTAssertEqual(outcome.rowsSeen, 0)
        XCTAssertEqual(outcome.rowsDispatched, 0)
        XCTAssertTrue(outcome.unknownNames.isEmpty)
    }

    /// Every feature drain reads only its own names now, so a newer build's row cannot make
    /// another feature's page throw. Without this, one unrecognised row stops pins draining.
    func testAFeatureDrainIsNotStoppedByAnotherFeaturesUnknownRow() async throws {
        try enqueueUnknownName("somethingFromNextYear")
        let pin = try enqueue(.pinRoot)

        try await makeDrain().drainOnce()

        XCTAssertEqual(try state(of: XCTUnwrap(pin.id)), .failed)
    }
}
