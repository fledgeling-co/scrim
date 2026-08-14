import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC5's second half, clause 9 and clause 10 — the two entry points.
final class EvictionEntryPointTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private let domainId = EvictionFixtures.domainId

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try EvictionFixtures.makeStore()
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

    /// A tree whose run is guaranteed to be partial *and* capped, so anything leaking the run's
    /// outcome into the completion handler would be visible there.
    private func seedPartialTree() throws -> (RecordingEvictor, MaterializedSetBox, EvictionCallLog)
    {
        try store.upsertItems([
            EvictionFixtures.folder("root", parentId: nil),
            EvictionFixtures.blob("A", parentId: "root", bytes: 400),
            EvictionFixtures.folder("C", parentId: "root"),
            EvictionFixtures.blob("C1", parentId: "C", bytes: 60),
        ])
        let box = MaterializedSetBox(["A", "C", "C1"])
        let log = EvictionCallLog()
        let evictor = RecordingEvictor(
            log: log,
            box: box,
            subtrees: ["A": ["A"], "C": ["C", "C1"]],
            failures: [
                "C": NSError(
                    domain: EvictionErrorMapper.fileProviderDomain,
                    code: EvictionErrorMapper.Code.nonEvictable
                )
            ]
        )
        return (evictor, box, log)
    }

    private func makeEntryPoints(
        evictor: RecordingEvictor,
        box: MaterializedSetBox,
        log: EvictionCallLog
    ) -> EvictionEntryPoints {
        EvictionEntryPoints(
            domainId: domainId,
            engine: EvictionEngine(
                domainId: domainId,
                domainIdentifier: EvictionFixtures.domainIdentifier,
                store: store,
                evictor: evictor,
                observer: BoxedMaterializedSet(box: box, log: log)
            ),
            store: store
        )
    }

    // MARK: - Clause 9

    /// **The `(Error?)` completion carries `nil` on the success path and nothing else.**
    ///
    /// The run it starts is deliberately one that produces a blocker and a partial byte figure: if
    /// any of the outcome leaked into the completion, Finder would present a run that freed most
    /// of a tree as a failed action. The outcome reaches the user through the run row instead.
    func testThePerformActionCompletionReportsOnlyThatTheRunStarted() async throws {
        let (evictor, box, log) = try seedPartialTree()
        let entry = makeEntryPoints(evictor: evictor, box: box, log: log)

        let reported = UncheckedBox<Error?>(nil)
        let calls = UncheckedBox(0)
        let finished = expectation(description: "completion")
        entry.performFreeUpSpace(
            itemIdentifiers: [EvictionFixtures.identifier("root")]
        ) { error in
            reported.value = error
            calls.value += 1
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)

        XCTAssertNil(reported.value)
        XCTAssertEqual(calls.value, 1)

        // The run itself did produce a blocker and a shortfall — which is what makes the `nil`
        // above an assertion rather than a coincidence of a run that had nothing to report.
        try await waitForRun()
        let stored = try XCTUnwrap(try store.latestEvictionRun(domainId: domainId))
        XCTAssertEqual(stored.blockers.map(\.reason), [.keptOffline])
        XCTAssertLessThan(stored.run.bytesFreed, stored.run.bytesConsidered)
    }

    /// A selection with nothing addressable completes successfully and starts nothing. There is no
    /// run to report and nothing went wrong, so drawing a Finder alert over it would be noise.
    func testAnUnaddressableSelectionCompletesWithoutStartingARun() async throws {
        let (evictor, box, log) = try seedPartialTree()
        let entry = makeEntryPoints(evictor: evictor, box: box, log: log)

        let finished = expectation(description: "completion")
        let reported = UncheckedBox<Error?>(nil)
        entry.performFreeUpSpace(itemIdentifiers: ["not-one-of-ours"]) { error in
            reported.value = error
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)

        XCTAssertNil(reported.value)
        XCTAssertTrue(log.evictions.isEmpty)
    }

    // MARK: - Clause 10

    /// The storage panel's row reaches the **same engine**. Clause 10's "no second implementation"
    /// is structural — there is one caller-facing type — and this asserts the routing.
    func testTheCommandDrainRunsTheSameEngineAndAcknowledgesTheRow() async throws {
        let (evictor, box, log) = try seedPartialTree()
        let entry = makeEntryPoints(evictor: evictor, box: box, log: log)
        let command = try store.enqueue(
            Command(
                domainId: domainId,
                name: .freeUpSpace,
                payload: EvictionEntryPoints.payload(fileIds: ["root"])
            )
        )

        let reports = try await entry.drainCommands()

        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports[0].run.trigger, .storagePanel)
        let acknowledged = try store.commandPage(
            domainId: domainId,
            states: [.acknowledged],
            after: nil,
            limit: 10
        )
        XCTAssertEqual(acknowledged.map(\.id), [command.id])
        // The acknowledgement points at the record rather than summarising it, so nothing a
        // caller reads can disagree with the row.
        XCTAssertEqual(acknowledged[0].acknowledgement, reports[0].run.runId)
    }

    /// A row with no targets is **acknowledged as failed**, not left pending: an unacknowledged row
    /// is retried forever by a queue that has no way to learn better.
    func testARowWithNoTargetsIsAcknowledgedRatherThanRetriedForever() async throws {
        let (evictor, box, log) = try seedPartialTree()
        let entry = makeEntryPoints(evictor: evictor, box: box, log: log)
        _ = try store.enqueue(
            Command(domainId: domainId, name: .freeUpSpace, payload: "{}")
        )

        let reports = try await entry.drainCommands()

        XCTAssertTrue(reports.isEmpty)
        XCTAssertTrue(log.evictions.isEmpty)
        let failed = try store.commandPage(
            domainId: domainId,
            states: [.failed],
            after: nil,
            limit: 10
        )
        XCTAssertEqual(failed.count, 1)
        XCTAssertTrue(
            try store.commandPage(domainId: domainId, states: [.pending], after: nil, limit: 10)
                .isEmpty
        )
    }

    /// The drain ignores rows belonging to other features. `CommandName` is one closed enum shared
    /// by every feature, so a drain that took every pending row would execute SCR-0019's pins.
    func testTheDrainIgnoresOtherFeaturesRows() async throws {
        let (evictor, box, log) = try seedPartialTree()
        let entry = makeEntryPoints(evictor: evictor, box: box, log: log)
        _ = try store.enqueue(Command(domainId: domainId, name: .pinRoot, payload: "{}"))

        _ = try await entry.drainCommands()

        XCTAssertEqual(
            try store.commandPage(domainId: domainId, states: [.pending], after: nil, limit: 10)
                .count,
            1,
            "the pin row is left for its own drain"
        )
    }

    /// `performFreeUpSpace` returns before the run does, so the run row lands a moment later.
    private func waitForRun() async throws {
        for _ in 0..<200 {
            if try store.latestEvictionRun(domainId: domainId) != nil { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("the run never recorded")
    }
}
