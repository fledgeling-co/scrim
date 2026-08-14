import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC7, AC9, AC11, AC12 and AC15 — the fill.
///
/// The fill is not a download queue with a progress bar. Its terminal state is owned by the
/// framework, so what these tests assert is the *requests* it made, the order it made them in, and
/// that the durable rows are the whole of its state.
final class FillRunTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private let domainId = PinFixtures.domainId

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try PinFixtures.makeStore()
        store = made.store
        directory = made.directory
    }

    override func tearDownWithError() throws {
        store?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
        store = nil
        directory = nil
        try super.tearDownWithError()
    }

    // MARK: - AC7 — discovery goes through the system

    /// R16 and R18 together. The folder is asked to enumerate before any child is asked for, and
    /// **no identifier the fake manager has not enumerated is ever requested** — the double fails
    /// the test on one rather than returning an error the engine could swallow, because a
    /// swallowed error looks exactly like progress.
    func testTheFolderIsRequestedBeforeItsChildrenAndNothingUnknownIsRequested() async throws {
        // Only the folder exists at first — which is what a dataless subtree looks like. Its
        // children arrive in our catalogue when the system enumerates the folder, and not before.
        try store.upsertItems([PinFixtures.folder("two-level")])
        let requester = RecordingRequester()
        let unknownAsks = UncheckedBox<[String]>([])
        requester.onUnknown = { unknownAsks.value.append($0) }
        requester.known = [PinFixtures.identifier("two-level")]

        let engine = makeEngine(requester: requester)
        _ = try await engine.pinRoot(fileId: "two-level", confirmation: .confirmed)

        XCTAssertEqual(
            requester.requestedIdentifiers,
            [PinFixtures.identifier("two-level")],
            "the first request is the folder, and it is the only one the system knows about"
        )
        XCTAssertEqual(
            requester.requests.first?.kind,
            .folderEnumeration,
            "a folder is asked to enumerate, which the header documents as one level down only"
        )

        // The system enumerated the folder: our enumerator wrote the children, and the system now
        // knows their identifiers. This is the *only* order in which a child can be requested.
        try store.upsertItems([
            PinFixtures.blob("child-1", parentId: "two-level"),
            PinFixtures.blob("child-2", parentId: "two-level"),
        ])
        requester.known.formUnion([
            PinFixtures.identifier("child-1"), PinFixtures.identifier("child-2"),
        ])
        _ = try await engine.pump()

        XCTAssertEqual(
            Set(requester.requestedIdentifiers),
            Set([
                PinFixtures.identifier("two-level"),
                PinFixtures.identifier("child-1"),
                PinFixtures.identifier("child-2"),
            ])
        )
        XCTAssertEqual(
            unknownAsks.value,
            [],
            "not one request for an identifier the system had not enumerated (R18)"
        )
        XCTAssertEqual(
            requester.requests.filter { $0.kind == .fullFile }.map(\.identifier).sorted(),
            [PinFixtures.identifier("child-1"), PinFixtures.identifier("child-2")].sorted(),
            "the blobs are asked for in full, `NSMakeRange(NSNotFound, 0)` (R17)"
        )
    }

    // MARK: - AC9 — durable resume

    /// The engine is torn down without a graceful shutdown and a fresh one is built over the same
    /// **store file**, not the same handle: nothing may be carried in memory across the kill.
    ///
    /// The no-duplicate assertion counts requests per identifier across both lifetimes, because a
    /// resume that re-requested everything would look identical to a correct one from the store's
    /// side alone.
    func testAFreshEngineResumesFromTheRowsAndRepeatsNothing() async throws {
        // Two levels, so the first lifetime genuinely leaves work behind: the blobs under `sub`
        // are not members until `sub` has been asked to enumerate.
        var rows: [Item] = [
            PinFixtures.folder("resume"),
            PinFixtures.folder("sub", parentId: "resume"),
        ]
        rows.append(
            contentsOf: (0..<8).map {
                PinFixtures.blob("r-\($0)", parentId: "sub", size: 1_000)
            }
        )
        try store.upsertItems(rows)

        let requester = RecordingRequester()
        let firstEngine = makeEngine(requester: requester)
        _ = try await firstEngine.pinRoot(fileId: "resume", confirmation: .confirmed)
        _ = try await firstEngine.pump()

        // The root and its subfolder arrive. Only the reconciliation may write `materialized`.
        _ = try await firstEngine.reconcile(observed: ["resume", "sub"])

        let beforeCounts = requester.requestCounts
        let terminalBefore = try members(states: PinMembershipState.terminal)
        XCTAssertGreaterThan(terminalBefore.count, 0, "the fixture must be part-way through")
        XCTAssertLessThan(
            beforeCounts.count,
            10,
            "and must not have already asked for everything, or the resume proves nothing"
        )

        // The kill: the handle goes without a graceful shutdown, and a new one opens the same file.
        store.close()
        let reopened = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        store = reopened
        let secondEngine = makeEngine(requester: requester)
        for _ in 0..<3 { _ = try await secondEngine.pump() }

        XCTAssertGreaterThan(
            try store.pinPage(domainId: domainId, after: nil, limit: 50).count,
            0,
            "the pin set is non-empty at both ends"
        )
        let terminalAfter = try members(states: PinMembershipState.terminal)
        XCTAssertTrue(
            Set(terminalBefore.map(\.fileId)).isSubset(of: Set(terminalAfter.map(\.fileId))),
            "no row regresses from a terminal state"
        )
        let afterCounts = requester.requestCounts
        for (identifier, count) in afterCounts {
            XCTAssertLessThanOrEqual(
                count,
                1,
                "\(identifier) was requested \(count) times across both lifetimes"
            )
        }
        XCTAssertGreaterThan(
            afterCounts.count,
            beforeCounts.count,
            "the second engine picked the remaining work up rather than doing nothing"
        )
    }

    // MARK: - AC11 — the reserve floor

    /// R21 — a run that filled the volume would be a worse outcome than one that waited. The pin
    /// is not cleared by the pause, and the run resumes on its own when space returns.
    func testTheRunPausesBelowTheReserveAndResumesWhenSpaceReturns() async throws {
        // The pin itself happens with room to spare: A5 reuses SCR-0010 A3's block threshold as
        // the reserve deliberately, so a pre-flight run against a nearly-full disk is refused
        // before the fill is reached. What R21 is about is the disk filling up *while a
        // commitment is already in force*, which is this.
        try store.upsertItems([PinFixtures.folder("reserve")])
        let requester = RecordingRequester()
        let free = SettableFreeSpace(900_000_000_000)
        let engine = PinEngine(
            domainId: domainId,
            domainIdentifier: PinFixtures.domainIdentifier,
            accountId: PinFixtures.accountId,
            store: store,
            signalling: RecordingSignaller(),
            requester: requester,
            freeSpace: free,
            sizing: FixedSizing(
                result: PinnableSizeResult(
                    byteCount: 0,
                    itemCount: 1,
                    workspaceDocCount: 0,
                    isExact: true
                )
            )
        )
        _ = try await engine.pinRoot(fileId: "reserve", confirmation: .confirmed)
        let issuedForTheFolder = requester.requestedIdentifiers.count
        XCTAssertEqual(issuedForTheFolder, 1, "the folder is asked to enumerate")

        // The system enumerated it, and a child arrived — with the disk now one byte below the
        // reserve.
        try store.upsertItems([PinFixtures.blob("waiting", parentId: "reserve", size: nil)])
        free.bytes = PinFillBounds.reserveFreeBytes - 1
        let paused = try await engine.pump()
        XCTAssertEqual(paused.state, .pausedInsufficientSpace)
        XCTAssertEqual(paused.requestCount, 0, "below the reserve, the run issues none")
        XCTAssertEqual(
            requester.requestedIdentifiers.count,
            issuedForTheFolder,
            "and nothing further reached the system"
        )
        XCTAssertEqual(
            try store.pinPage(domainId: domainId, after: nil, limit: 50).count,
            1,
            "the pin is not cleared by the pause"
        )
        // A paused run is a **state**, not a fault: `DESIGN.md` forbids badging the system working
        // as designed, and `ErrorClass` has no case for this at all.
        XCTAssertEqual(
            try store.errorPage(domainId: domainId, faultsOnly: false, after: nil, limit: 50)
                .count,
            0,
            "no error row is written for a reserve pause"
        )

        // One byte above it, the same run issues — so the floor is what decided, not the fixture.
        free.bytes = PinFillBounds.reserveFreeBytes + 1
        let resumed = try await engine.pump()
        XCTAssertNotEqual(resumed.state, .pausedInsufficientSpace)
        XCTAssertTrue(
            requester.requestedIdentifiers.contains(PinFixtures.identifier("waiting")),
            "the run resumes automatically when space returns"
        )
    }

    /// The other half of R21's rule, which "one byte above the reserve" alone does not reach: the
    /// item's **own** size is accounted for, so a run does not step over the floor with one large
    /// file.
    func testAKnownSizeIsCountedAgainstTheReserve() async throws {
        try store.upsertItems([
            PinFixtures.folder("big"),
            PinFixtures.blob("large", parentId: "big", size: 8_000_000_000),
        ])
        let requester = RecordingRequester()
        let engine = makeEngine(
            requester: requester,
            // Enough for the folder, not enough for the 8 GB file without breaching the reserve.
            freeSpace: PinFillBounds.reserveFreeBytes + 4_000_000_000
        )
        _ = try await engine.pinRoot(fileId: "big", confirmation: .confirmed)
        for _ in 0..<3 { _ = try await engine.pump() }

        XCTAssertFalse(
            requester.requestedIdentifiers.contains(PinFixtures.identifier("large")),
            "an 8 GB file into 4 GB of headroom must not be requested"
        )
        XCTAssertTrue(
            requester.requestedIdentifiers.contains(PinFixtures.identifier("big")),
            "the positive control: the folder, which has no size, was requested"
        )
    }

    // MARK: - AC12 — Workspace documents leave both sides of the fraction

    /// R20 — counting a Google Doc in the denominator would make any folder containing one
    /// permanently incomplete, which a user reads as a broken pin. The positive control is the
    /// same subtree with the doc replaced by a blob, whose denominator is one larger.
    func testAFolderWithAGoogleDocReachesCompleteAndReportsTheSkipSeparately() async throws {
        try store.upsertItems([
            PinFixtures.folder("mixed"),
            PinFixtures.blob("real", parentId: "mixed"),
            PinFixtures.workspaceDoc("doc", parentId: "mixed"),
        ])
        let requester = RecordingRequester()
        let engine = makeEngine(requester: requester)
        _ = try await engine.pinRoot(fileId: "mixed", confirmation: .confirmed)
        for _ in 0..<3 { _ = try await engine.pump() }
        _ = try await engine.reconcile(observed: ["mixed", "real"])

        let progress = try store.pinRootProgress(domainId: domainId, pinRootId: "mixed")
        XCTAssertEqual(progress.skippedWorkspaceDocCount, 1)
        XCTAssertEqual(progress.knownCount, 2, "the folder and the blob — the doc is not counted")
        XCTAssertEqual(progress.materializedCount, 2)
        XCTAssertTrue(progress.isComplete, "a folder holding one Google Doc must reach Complete")
        XCTAssertEqual(progress.failedCount, 0, "a Workspace doc is never a failure")
        XCTAssertFalse(
            requester.requestedIdentifiers.contains(PinFixtures.identifier("doc")),
            "and zero download requests are issued for it"
        )

        // The positive control: the same shape with a blob in the doc's place has a denominator
        // one larger, so the exclusion above is doing work rather than being vacuous.
        let (other, otherDirectory) = try PinFixtures.makeStore()
        defer {
            other.close()
            try? FileManager.default.removeItem(at: otherDirectory)
        }
        try other.upsertItems([
            PinFixtures.folder("mixed"),
            PinFixtures.blob("real", parentId: "mixed"),
            PinFixtures.blob("also-real", parentId: "mixed"),
        ])
        let otherEngine = PinEngine(
            domainId: domainId,
            domainIdentifier: PinFixtures.domainIdentifier,
            accountId: PinFixtures.accountId,
            store: other,
            signalling: RecordingSignaller(),
            requester: RecordingRequester(),
            freeSpace: SettableFreeSpace(900_000_000_000),
            sizing: FixedSizing(
                result: PinnableSizeResult(
                    byteCount: 0,
                    itemCount: 2,
                    workspaceDocCount: 0,
                    isExact: true
                )
            )
        )
        _ = try await otherEngine.pinRoot(fileId: "mixed", confirmation: .confirmed)
        for _ in 0..<3 { _ = try await otherEngine.pump() }
        let control = try other.pinRootProgress(domainId: domainId, pinRootId: "mixed")
        XCTAssertEqual(control.knownCount, progress.knownCount + 1)
    }

    // MARK: - AC15 — growth after the pin

    /// R15 — a create landing under a pinned root joins it and is filled; a create outside every
    /// pin root adds nothing. Both halves in one test, because the negative alone is satisfied by
    /// an adoption pass that does nothing at all.
    func testACreateUnderAPinnedRootJoinsItAndOneOutsideDoesNot() async throws {
        try store.upsertItems([PinFixtures.folder("watched"), PinFixtures.folder("ignored")])
        let requester = RecordingRequester()
        let engine = makeEngine(requester: requester)
        _ = try await engine.pinRoot(fileId: "watched", confirmation: .confirmed)

        // The delta loop applies two creates.
        try store.upsertItems([
            PinFixtures.blob("arrived", parentId: "watched"),
            PinFixtures.blob("elsewhere", parentId: "ignored"),
        ])
        let adopted = try await engine.adoptChangedItems(["arrived", "elsewhere"])
        XCTAssertEqual(adopted, 1, "one of the two is under a pin root")

        XCTAssertEqual(
            try store.pinRootsCovering(domainId: domainId, fileIds: ["arrived"])["arrived"],
            ["watched"]
        )
        XCTAssertNil(
            try store.pinRootsCovering(domainId: domainId, fileIds: ["elsewhere"])["elsewhere"],
            "a create outside every pin root joins nothing"
        )

        _ = try await engine.pump()
        XCTAssertTrue(
            requester.requestedIdentifiers.contains(PinFixtures.identifier("arrived")),
            "and the new arrival is filled"
        )
        XCTAssertFalse(
            requester.requestedIdentifiers.contains(PinFixtures.identifier("elsewhere"))
        )
    }

    /// R31 — cancel stops requesting and removes nothing. The pin, its membership and every
    /// already-materialized item stay exactly where they are; only `unpinRoot` ends a commitment.
    func testCancelStopsRequestingAndIsNotAnUnpin() async throws {
        try store.upsertItems([
            PinFixtures.folder("cancelled"),
            PinFixtures.blob("waiting", parentId: "cancelled"),
        ])
        let requester = RecordingRequester()
        let engine = makeEngine(requester: requester)
        _ = try await engine.pinRoot(fileId: "cancelled", confirmation: .confirmed)
        let issued = requester.requestedIdentifiers.count
        XCTAssertGreaterThan(issued, 0)

        await engine.cancelFill()
        let outcome = try await engine.pump()
        XCTAssertEqual(outcome.state, .cancelled)
        XCTAssertEqual(requester.requestedIdentifiers.count, issued, "nothing further is requested")
        XCTAssertEqual(
            try store.pinPage(domainId: domainId, after: nil, limit: 50).count,
            1,
            "the pin survives a cancel — only unpinRoot removes the commitment"
        )
        XCTAssertGreaterThan(
            try members(states: []).count,
            0,
            "and so does its membership"
        )
    }

    // MARK: - Helpers

    private func members(states: [PinMembershipState]) throws -> [PinMembership] {
        try store.pinMembershipPage(
            domainId: domainId,
            pinRootId: nil,
            states: states,
            after: nil,
            limit: 500
        )
    }

    private func makeEngine(
        requester: RecordingRequester = RecordingRequester(),
        freeSpace: Int64 = 900_000_000_000
    ) -> PinEngine {
        PinEngine(
            domainId: domainId,
            domainIdentifier: PinFixtures.domainIdentifier,
            accountId: PinFixtures.accountId,
            store: store,
            signalling: RecordingSignaller(),
            requester: requester,
            freeSpace: SettableFreeSpace(freeSpace),
            sizing: FixedSizing(
                result: PinnableSizeResult(
                    byteCount: 1_000,
                    itemCount: 1,
                    workspaceDocCount: 0,
                    isExact: true
                )
            )
        )
    }
}
