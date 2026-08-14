import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC7, AC8 and clauses 12, 15, 16, 17 — the cache ceiling.
///
/// Every "nothing happened" assertion here reads off the **evictor's own recorder**, so a zero is a
/// positive statement about a double that does record, rather than the silence of a fake that
/// never could.
final class CeilingEnforcerTests: XCTestCase {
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

    private func makeEnforcer(
        evictor: RecordingEvictor,
        box: MaterializedSetBox,
        log: EvictionCallLog,
        clock: StoreClock = EvictionWallClock()
    ) -> CeilingEnforcer {
        CeilingEnforcer(
            domainId: domainId,
            engine: EvictionEngine(
                domainId: domainId,
                domainIdentifier: EvictionFixtures.domainIdentifier,
                store: store,
                evictor: evictor,
                observer: BoxedMaterializedSet(box: box, log: log),
                clock: clock
            ),
            store: store,
            clock: clock
        )
    }

    /// Materialized: `cold` (1,000 B, oldest access), `warm` (1,000 B, newest).
    private func seedCacheOnly() throws {
        try store.upsertItems([
            EvictionFixtures.folder("root", parentId: nil),
            EvictionFixtures.blob("cold", parentId: "root", bytes: 1_000),
            EvictionFixtures.blob("warm", parentId: "root", bytes: 1_000),
        ])
        try store.recordItemAccess(domainId: domainId, fileIds: ["cold"], at: Date(timeIntervalSince1970: 1_000))
        try store.recordItemAccess(domainId: domainId, fileIds: ["warm"], at: Date(timeIntervalSince1970: 9_000))
    }

    // MARK: - AC8

    /// The default performs no proactive eviction **whatsoever**, however far over any plausible
    /// ceiling the materialized set is.
    func testTheDefaultCeilingIssuesNoEvictionAtAll() async throws {
        try seedCacheOnly()
        let box = MaterializedSetBox(["cold", "warm"])
        let log = EvictionCallLog()
        let evictor = RecordingEvictor(
            log: log,
            box: box,
            subtrees: ["cold": ["cold"], "warm": ["warm"]]
        )
        let enforcer = makeEnforcer(evictor: evictor, box: box, log: log)

        let outcome = try await enforcer.enforce(ceiling: .systemManaged)

        XCTAssertEqual(outcome, .systemManaged)
        XCTAssertTrue(log.evictions.isEmpty)
        XCTAssertTrue(
            try store.evictionRunPage(domainId: domainId, limit: 10).isEmpty,
            "no run is recorded either — the pass did not happen"
        )

        // The positive control on the recorder: the same double **does** record when a ceiling is
        // set, so the zero above is a fact about the enforcer rather than about the fake.
        let enforced = try await enforcer.enforce(ceiling: .bytes(1_200))
        guard case .enforced = enforced else {
            return XCTFail("expected an enforced pass, got \(enforced)")
        }
        XCTAssertFalse(log.evictions.isEmpty)
    }

    // MARK: - AC7

    /// Pinned bytes over the ceiling ⇒ zero `evictItem` calls and the pinned-exceeds state.
    ///
    /// Evicting cached items could not get under the limit and would cost the user their cache
    /// for nothing, so the honest outcome is a state the user can act on (clause 17).
    func testPinnedBytesOverTheCeilingEvictNothingAndReportTheState() async throws {
        try store.upsertItems([
            EvictionFixtures.folder("root", parentId: nil),
            EvictionFixtures.blob("pinned", parentId: "root", bytes: 5_000),
            EvictionFixtures.blob("cache", parentId: "root", bytes: 1_000),
        ])
        try store.applyPinRoot(
            Pin(fileId: "pinned", domainId: domainId, accountId: EvictionFixtures.accountId),
            rootState: .materialized,
            rootByteSize: 5_000
        )
        let box = MaterializedSetBox(["pinned", "cache"])
        let log = EvictionCallLog()
        let evictor = RecordingEvictor(
            log: log,
            box: box,
            subtrees: ["pinned": ["pinned"], "cache": ["cache"]]
        )
        let enforcer = makeEnforcer(evictor: evictor, box: box, log: log)

        let outcome = try await enforcer.enforce(ceiling: .bytes(4_000))

        XCTAssertEqual(outcome, .pinnedExceedsCeiling(pinnedBytes: 5_000, ceiling: 4_000))
        XCTAssertTrue(log.evictions.isEmpty, "zero evictItem calls, off a recorder that does record")
    }

    /// Pinned bytes under the ceiling ⇒ eviction in ascending last-access order, stopping on the
    /// first pass that brings the total under.
    func testAPassEvictsLeastRecentlyUsedFirstAndStopsUnderTheCeiling() async throws {
        try seedCacheOnly()
        let box = MaterializedSetBox(["cold", "warm"])
        let log = EvictionCallLog()
        let evictor = RecordingEvictor(
            log: log,
            box: box,
            subtrees: ["cold": ["cold"], "warm": ["warm"]]
        )
        let enforcer = makeEnforcer(evictor: evictor, box: box, log: log)

        // 2,000 B materialized, 1,200 B ceiling: one item has to go, and it must be the cold one.
        let outcome = try await enforcer.enforce(ceiling: .bytes(1_200))

        guard case .enforced(let report) = outcome else {
            return XCTFail("expected an enforced pass, got \(outcome)")
        }
        XCTAssertEqual(log.evictions, ["cold"], "least recently used first, and only as many as needed")
        XCTAssertEqual(report.run.trigger, .cacheCeiling)
        XCTAssertEqual(report.run.bytesFreed, 1_000)
    }

    // MARK: - Clause 12

    /// **Pinned rows are excluded by the query, not filtered afterwards.**
    ///
    /// The fixture is the one where the two differ: the pinned item *is* the least recently used
    /// candidate. An implementation that selected first and filtered second would return an empty
    /// page here where the correct one returns the cache item — and a fixture with the pinned item
    /// anywhere else in the order cannot tell them apart.
    func testThePinnedItemIsNotACandidateEvenWhenItIsTheLeastRecentlyUsed() async throws {
        try store.upsertItems([
            EvictionFixtures.folder("root", parentId: nil),
            EvictionFixtures.blob("pinned", parentId: "root", bytes: 1_000),
            EvictionFixtures.blob("cache", parentId: "root", bytes: 1_000),
        ])
        try store.applyPinRoot(
            Pin(fileId: "pinned", domainId: domainId, accountId: EvictionFixtures.accountId),
            rootState: .materialized,
            rootByteSize: 1_000
        )
        // The pinned item is the oldest by a wide margin.
        try store.recordItemAccess(
            domainId: domainId,
            fileIds: ["pinned"],
            at: Date(timeIntervalSince1970: 1)
        )
        try store.recordItemAccess(
            domainId: domainId,
            fileIds: ["cache"],
            at: Date(timeIntervalSince1970: 9_000)
        )

        let candidates = try store.evictionLRUCandidates(domainId: domainId, limit: 10)

        XCTAssertEqual(candidates.map(\.fileId), ["cache"])
    }

    /// Clause 16 — an item whose upload Drive has not accepted is never a target. Evicting it is
    /// how unsynced bytes are lost.
    func testAnItemWithAnUnfinishedUploadIsNeverACandidate() async throws {
        try seedCacheOnly()
        _ = try store.enqueueTransfer(
            Transfer(
                domainId: domainId,
                fileId: "cold",
                direction: .upload,
                requestedVersion: "v1",
                state: .pending
            )
        )

        let candidates = try store.evictionLRUCandidates(domainId: domainId, limit: 10)

        XCTAssertEqual(candidates.map(\.fileId), ["warm"], "the cold item is carrying an upload")
    }

    /// The LRU order falls back to `last_materialized_at` for an item nobody has opened since it
    /// arrived, and that column is stamped on the **transition into** materialized rather than on
    /// every reconciliation pass. Stamping it every pass would make every item equally recent,
    /// which is not an order at all.
    func testTheLRUFallsBackToWhenTheBytesArrived() throws {
        try store.upsertItems([
            EvictionFixtures.folder("root", parentId: nil),
            EvictionFixtures.blob("early", parentId: "root", bytes: 1_000, materialized: false),
            EvictionFixtures.blob("later", parentId: "root", bytes: 1_000, materialized: false),
        ])
        try store.setLocalState(
            domainId: domainId,
            fileId: "early",
            isMaterialized: true,
            localBytes: 1_000
        )
        Thread.sleep(forTimeInterval: 0.01)
        try store.setLocalState(
            domainId: domainId,
            fileId: "later",
            isMaterialized: true,
            localBytes: 1_000
        )
        // A second call on an item that is already materialized must not re-stamp it.
        try store.setLocalState(
            domainId: domainId,
            fileId: "early",
            isMaterialized: true,
            localBytes: 1_000
        )

        XCTAssertEqual(
            try store.evictionLRUCandidates(domainId: domainId, limit: 10).map(\.fileId),
            ["early", "later"]
        )
        // The control: an explicit access stamp overrides the arrival time, because
        // `last_access_at` is the first term of the ordering.
        try store.recordItemAccess(domainId: domainId, fileIds: ["early"], at: Date())
        XCTAssertEqual(
            try store.evictionLRUCandidates(domainId: domainId, limit: 10).map(\.fileId),
            ["later", "early"]
        )
    }

    // MARK: - Clause 16's floor

    /// Five minutes between passes. A proactive pass that fought the OS's own policy every few
    /// seconds is R4's failure, and the floor is the guard.
    func testASecondPassInsideFiveMinutesIsThrottled() async throws {
        try seedCacheOnly()
        let box = MaterializedSetBox(["cold", "warm"])
        let log = EvictionCallLog()
        let clock = MutableClock(Date(timeIntervalSince1970: 100_000))
        let enforcer = makeEnforcer(
            evictor: RecordingEvictor(
                log: log,
                box: box,
                subtrees: ["cold": ["cold"], "warm": ["warm"]]
            ),
            box: box,
            log: log,
            clock: clock
        )

        _ = try await enforcer.enforce(ceiling: .bytes(1_200))
        let evictionsAfterFirst = log.evictions.count

        clock.advance(by: 60)
        let second = try await enforcer.enforce(ceiling: .bytes(0))
        guard case .throttled = second else {
            return XCTFail("expected the five-minute floor, got \(second)")
        }
        XCTAssertEqual(log.evictions.count, evictionsAfterFirst)

        // The control: past the floor, the same call runs.
        clock.advance(by: 301)
        let third = try await enforcer.enforce(ceiling: .bytes(0))
        if case .throttled = third { XCTFail("the floor should have expired") }
    }
}
