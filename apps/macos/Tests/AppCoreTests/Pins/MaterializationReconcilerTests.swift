import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC8 — `materialized` is unreachable from a transfer's success, and reachable in both
/// directions from the system's own set.
///
/// This is the criterion that would pass trivially if written the obvious way round, so the first
/// test is written as the negative: drive a fill to completion with every request succeeding and
/// an **empty** system materialized set, and assert that no row claims local bytes.
final class MaterializationReconcilerTests: XCTestCase {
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

    /// R13 — what the system holds is the authority for what is kept offline; a transfer we
    /// believe succeeded is a belief.
    func testAReportedSuccessWithNoMaterializedEntryLeavesTheRowAtRequested() async throws {
        try store.upsertItems([
            PinFixtures.folder("root"), PinFixtures.blob("file", parentId: "root"),
        ])
        let requester = RecordingRequester()
        let engine = makeEngine(requester: requester)
        _ = try await engine.pinRoot(fileId: "root", confirmation: .confirmed)
        for _ in 0..<3 { _ = try await engine.pump() }

        XCTAssertTrue(
            requester.requestedIdentifiers.contains(PinFixtures.identifier("file")),
            "every request succeeded — the fixture is only meaningful if the fill ran"
        )
        let states = try memberStates()
        XCTAssertEqual(states["file"], .requested)
        XCTAssertFalse(
            states.values.contains(.materialized),
            "no row may reach `materialized` from a transfer's own reported success"
        )

        // The system reports it. Now — and only now — the row moves.
        let outcome = try await engine.reconcile(observing: FixedMaterializedSet(fileIds: ["file"]))
        XCTAssertEqual(outcome.materialized, ["file"])
        XCTAssertEqual(try memberStates()["file"], .materialized)
    }

    /// The transition is refused at the store, not merely avoided by the caller, so the rule holds
    /// however the engine is rearranged later.
    func testTheFillOriginCannotWriteMaterializedAtAll() throws {
        try store.upsertItems([PinFixtures.blob("solo")])
        try store.applyPinRoot(
            Pin(fileId: "solo", domainId: domainId, accountId: PinFixtures.accountId),
            rootState: .pendingDownload,
            rootByteSize: nil
        )
        XCTAssertThrowsError(
            try store.advancePinMembership(
                domainId: domainId,
                pinRootId: "solo",
                fileId: "solo",
                to: .materialized,
                origin: .fill,
                byteSize: nil
            )
        ) { error in
            guard case .illegalPinTransition = error as? StoreError else {
                return XCTFail("expected an illegal-transition error, got \(error)")
            }
        }
        // The positive control: the reconciliation origin may make exactly this move.
        XCTAssertNoThrow(
            try store.advancePinMembership(
                domainId: domainId,
                pinRootId: "solo",
                fileId: "solo",
                to: .materialized,
                origin: .reconciliation,
                byteSize: nil
            )
        )
    }

    /// R14 — the path that survives macOS evicting under urgent disk need. The item returns to the
    /// queue, is requested again, and **no error record is written**: automatic eviction is normal
    /// operation (`DESIGN.md`), and `ErrorClass` groups it with rate limiting and offline as a
    /// non-fault.
    ///
    /// The positive control is in the same test: the error table does record a genuine failure, so
    /// "zero rows" is not simply a table nobody writes to.
    func testAnEvictedItemReturnsToTheQueueWithNoErrorRecord() async throws {
        try store.upsertItems([
            PinFixtures.folder("root"), PinFixtures.blob("file", parentId: "root"),
        ])
        let requester = RecordingRequester()
        let engine = makeEngine(requester: requester)
        _ = try await engine.pinRoot(fileId: "root", confirmation: .confirmed)
        for _ in 0..<3 { _ = try await engine.pump() }
        _ = try await engine.reconcile(observing: FixedMaterializedSet(fileIds: ["root", "file"]))
        XCTAssertEqual(try memberStates()["file"], .materialized)
        let requestsBefore = requester.requestedIdentifiers.count

        // The system evicted it while the pin still stands.
        let outcome = try await engine.reconcile(observing: FixedMaterializedSet(fileIds: ["root"]))
        XCTAssertEqual(outcome.returnedToQueue, ["file"])
        XCTAssertEqual(try memberStates()["file"], .pendingDownload)
        XCTAssertEqual(
            try store.errorPage(domainId: domainId, faultsOnly: false, after: nil, limit: 50)
                .count,
            0,
            "automatic eviction writes no error record"
        )

        _ = try await engine.pump()
        XCTAssertGreaterThan(
            requester.requestedIdentifiers.count,
            requestsBefore,
            "and it is requested again"
        )

        // Positive control: the table does record a genuine failure.
        _ = try store.recordError(
            domainId: domainId,
            errorClass: .transferFailed,
            fileId: "file",
            message: "a real one"
        )
        XCTAssertEqual(
            try store.errorPage(domainId: domainId, faultsOnly: true, after: nil, limit: 50).count,
            1,
            "the zero above is a fact about eviction, not about the table"
        )
    }

    // MARK: - Helpers

    private func memberStates() throws -> [String: PinMembershipState] {
        let members = try store.pinMembershipPage(
            domainId: domainId,
            pinRootId: nil,
            states: [],
            after: nil,
            limit: 500
        )
        return Dictionary(members.map { ($0.fileId, $0.state) }, uniquingKeysWith: { first, _ in
            first
        })
    }

    private func makeEngine(requester: RecordingRequester) -> PinEngine {
        PinEngine(
            domainId: domainId,
            domainIdentifier: PinFixtures.domainIdentifier,
            accountId: PinFixtures.accountId,
            store: store,
            signalling: RecordingSignaller(),
            requester: requester,
            freeSpace: SettableFreeSpace(900_000_000_000),
            sizing: FixedSizing(
                result: PinnableSizeResult(
                    byteCount: 1_024,
                    itemCount: 1,
                    workspaceDocCount: 0,
                    isExact: true
                )
            )
        )
    }
}
