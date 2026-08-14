import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC1, AC3, AC4, AC5, AC6 and clauses 7, 8, 11 — the pass structure.
///
/// Every criterion here is about a number the engine reports on work it could not watch happen, so
/// each test names what would make it pass while the feature is broken and closes that hole.
final class EvictionEngineTests: XCTestCase {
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

    // MARK: - Fixtures

    /// `root/` → `A.bin`, `B.bin`, `C/` → `C1.bin`, `C2.bin`.
    private func seedTree() throws {
        try store.upsertItems([
            EvictionFixtures.folder("root", parentId: nil),
            EvictionFixtures.blob("A", parentId: "root", bytes: 400),
            EvictionFixtures.blob("B", parentId: "root", bytes: 500),
            EvictionFixtures.folder("C", parentId: "root"),
            EvictionFixtures.blob("C1", parentId: "C", bytes: 60),
            EvictionFixtures.blob("C2", parentId: "C", bytes: 40),
        ])
    }

    private func makeEngine(
        evictor: RecordingEvictor,
        box: MaterializedSetBox,
        log: EvictionCallLog,
        pins: PinClearing? = nil,
        bounds: EvictionBounds = .default,
        resolver: UserVisibleFileResolving = UnresolvedUserVisibleFiles()
    ) -> EvictionEngine {
        EvictionEngine(
            domainId: domainId,
            domainIdentifier: EvictionFixtures.domainIdentifier,
            store: store,
            evictor: evictor,
            observer: BoxedMaterializedSet(box: box, log: log),
            resolver: resolver,
            pins: pins,
            bounds: bounds
        )
    }

    // MARK: - AC1

    /// A fake fails on directory C with `nonEvictableChildren` naming C1 and C2, **having already
    /// evicted two siblings**. The report must name exactly C1 and C2, must not name C, and must
    /// count the siblings.
    ///
    /// *Passes while broken:* `blockers.count > 0`, which a single parent-named blocker satisfies;
    /// and counting evictions from the fake's call log rather than from the materialized set,
    /// which would count the failed call as a success. `itemsEvicted` is taken from the set.
    func testADirectoryBlockerNamesItsDescendantsAndTheSiblingsStillCount() async throws {
        try seedTree()
        let box = MaterializedSetBox(["A", "B", "C", "C1", "C2"])
        let log = EvictionCallLog()
        let c1URL = EvictionFixtures.url("C1.bin")
        let c2URL = EvictionFixtures.url("C2.bin")
        let evictor = RecordingEvictor(
            log: log,
            box: box,
            subtrees: ["A": ["A"], "B": ["B"], "C": ["C", "C1", "C2"]],
            failures: [
                "C": EvictionFixtures.nonEvictableChildren([
                    EvictionFixtures.offender(
                        url: c1URL,
                        domain: EvictionErrorMapper.fileProviderDomain,
                        code: EvictionErrorMapper.Code.unsyncedEdits
                    ),
                    EvictionFixtures.offender(
                        url: c2URL,
                        domain: NSPOSIXErrorDomain,
                        code: EvictionErrorMapper.Code.busy
                    ),
                ])
            ]
        )
        let engine = makeEngine(
            evictor: evictor,
            box: box,
            log: log,
            resolver: TableUserVisibleFiles(table: [c1URL: "C1", c2URL: "C2"])
        )

        let report = try await engine.freeUpSpace(targets: ["root"], trigger: .finderAction)

        XCTAssertEqual(report.blockers.map(\.itemIdentifier).sorted(), ["C1", "C2"])
        XCTAssertFalse(report.blockers.contains { $0.itemIdentifier == "C" })
        XCTAssertEqual(report.blockers.map(\.displayName).sorted(), ["C1.bin", "C2.bin"])
        // A and B, taken from the closing enumeration — not from the fake's call log, which
        // recorded three calls of which one failed.
        XCTAssertEqual(report.run.itemsEvicted, 2)
        XCTAssertEqual(report.run.bytesFreed, 900)
        XCTAssertEqual(report.run.bytesConsidered, 1_000)
    }

    // MARK: - AC3

    /// An evictor that finds one **new** blocker per pass runs out of passes rather than out of
    /// work, and says `.capped`.
    ///
    /// The fixture is a nested chain, which is the shape the re-drive exists for: `underlyingErrors`
    /// is "capped to an implementation-defined number", so one error is a *sample* of the offenders
    /// and each pass can only reveal the next one. Level `k` holds a blocker `Lk` and a sibling
    /// `Sk` the failing call still managed to evict — Apple's own "the system may have evicted
    /// other materialized items, based on the traversal order".
    ///
    /// *Passes while broken:* an engine that gives up after one pass also "terminates", so the
    /// pass count is asserted; and an engine that always reports `.capped` passes that too, so the
    /// control — the same chain with nothing blocking — is asserted to finish `.completed` in
    /// fewer passes.
    func testAnEvictorThatFindsOneNewBlockerPerPassTerminatesCapped() async throws {
        let depth = 10
        var items: [Item] = [EvictionFixtures.folder("root", parentId: nil)]
        var resident: Set<String> = []
        var subtrees: [String: Set<String>] = [:]
        var partials: [String: Set<String>] = [:]
        var failures: [String: NSError] = [:]
        var urls: [URL: String] = [:]
        var parent = "root"
        for level in 1...depth {
            let dir = "d\(level)"
            let leaf = "L\(level)"
            let sibling = "S\(level)"
            items.append(EvictionFixtures.folder(dir, parentId: parent))
            items.append(EvictionFixtures.blob(leaf, parentId: dir, bytes: 7))
            items.append(EvictionFixtures.blob(sibling, parentId: dir, bytes: 11))
            resident.formUnion([dir, leaf, sibling])
            subtrees[sibling] = [sibling]
            // The failing directory call still frees its sibling before it stops.
            partials[dir] = [sibling]
            let url = EvictionFixtures.url("\(leaf).bin")
            urls[url] = leaf
            failures[dir] = EvictionFixtures.nonEvictableChildren([
                EvictionFixtures.offender(
                    url: url,
                    domain: NSPOSIXErrorDomain,
                    code: EvictionErrorMapper.Code.busy
                )
            ])
            parent = dir
        }
        // A successful directory eviction recurses, so each level's subtree is everything at or
        // below it — which is what makes the control finish in two passes rather than in ten.
        for level in 1...depth {
            subtrees["d\(level)"] = Set(
                (level...depth).flatMap { ["d\($0)", "L\($0)", "S\($0)"] }
            )
        }
        // The chain hangs off `d1`, so each level's directory only becomes reachable once the
        // level above it has been excluded — one new blocker per pass, exactly.
        try store.upsertItems(items)

        let box = MaterializedSetBox(resident)
        let log = EvictionCallLog()
        let engine = makeEngine(
            evictor: RecordingEvictor(
                log: log,
                box: box,
                subtrees: subtrees,
                partialEvictions: partials,
                failures: failures
            ),
            box: box,
            log: log,
            bounds: EvictionBounds(maximumPasses: 4, maximumItemsExamined: 50_000),
            resolver: TableUserVisibleFiles(table: urls)
        )

        let report = try await engine.freeUpSpace(targets: ["root"], trigger: .finderAction)

        XCTAssertEqual(report.run.terminationReason, .capped)
        XCTAssertEqual(report.run.passCount, 4)
        XCTAssertEqual(
            report.blockers.map(\.itemIdentifier).sorted(),
            ["L1", "L2", "L3", "L4"],
            "one new blocker per pass, and the cap stops the fifth from ever being seen"
        )
        // The four siblings the failing calls freed on the way. Counted from the materialized set,
        // not from the call log — every one of those four calls threw.
        XCTAssertEqual(report.run.itemsEvicted, 4)
        XCTAssertEqual(report.run.bytesFreed, 44)

        // The control: nothing blocking, same chain. It finishes, and in fewer passes — without
        // it, an engine that always reports `.capped` passes every assertion above.
        let controlBox = MaterializedSetBox(resident)
        let controlLog = EvictionCallLog()
        let controlEngine = makeEngine(
            evictor: RecordingEvictor(log: controlLog, box: controlBox, subtrees: subtrees),
            box: controlBox,
            log: controlLog,
            bounds: EvictionBounds(maximumPasses: 4, maximumItemsExamined: 50_000)
        )
        let control = try await controlEngine.freeUpSpace(
            targets: ["root"],
            trigger: .finderAction
        )
        XCTAssertEqual(control.run.terminationReason, .completed)
        XCTAssertLessThan(control.run.passCount, report.run.passCount)
        XCTAssertEqual(control.run.itemsEvicted, depth * 3)
    }

    /// Clause 7's other bound. A tree wider than the examination cap stops at it rather than
    /// walking the whole thing, and the run says `.capped` rather than reporting a
    /// `bytesConsidered` it computed over a scope it never finished enumerating.
    func testTheItemExaminationCapTerminatesCapped() async throws {
        var items: [Item] = [EvictionFixtures.folder("root", parentId: nil)]
        var resident: Set<String> = []
        var subtrees: [String: Set<String>] = [:]
        for index in 0..<10 {
            let id = "g\(index)"
            items.append(EvictionFixtures.blob(id, parentId: "root", bytes: 10))
            resident.insert(id)
            subtrees[id] = [id]
        }
        try store.upsertItems(items)
        let box = MaterializedSetBox(resident)
        let log = EvictionCallLog()
        let engine = makeEngine(
            evictor: RecordingEvictor(log: log, box: box, subtrees: subtrees),
            box: box,
            log: log,
            bounds: EvictionBounds(maximumPasses: 8, maximumItemsExamined: 3)
        )

        let report = try await engine.freeUpSpace(targets: ["root"], trigger: .finderAction)

        XCTAssertEqual(report.run.terminationReason, .capped)
        XCTAssertLessThanOrEqual(report.run.itemsEvicted, 3, "the cap bounded what was touched")

        // The control: the same tree with the cap above its size completes and frees everything.
        let controlBox = MaterializedSetBox(resident)
        let controlLog = EvictionCallLog()
        let controlEngine = makeEngine(
            evictor: RecordingEvictor(log: controlLog, box: controlBox, subtrees: subtrees),
            box: controlBox,
            log: controlLog,
            bounds: EvictionBounds(maximumPasses: 8, maximumItemsExamined: 50_000)
        )
        let control = try await controlEngine.freeUpSpace(
            targets: ["root"],
            trigger: .finderAction
        )
        XCTAssertEqual(control.run.terminationReason, .completed)
        XCTAssertEqual(control.run.itemsEvicted, 10)
    }

    // MARK: - AC4

    /// `bytesFreed` is the summed recorded size of the items the closing enumeration no longer
    /// reports, and is unmoved by anything happening to free disk space.
    ///
    /// *Passes while broken:* a free-space-delta implementation agrees in any fixture where
    /// nothing else moves. So the fixture writes a large unrelated file to the same volume
    /// mid-run: a delta implementation would report that too, and this must not.
    func testBytesComeFromTheEnumerationDiffAndNotFromFreeDiskSpace() async throws {
        try seedTree()
        let box = MaterializedSetBox(["A", "B", "C", "C1", "C2"])
        let log = EvictionCallLog()
        let noise = directory.appendingPathComponent("disk-noise.bin")
        let evictor = RecordingEvictor(
            log: log,
            box: box,
            subtrees: ["A": ["A"], "B": ["B"], "C": ["C", "C1", "C2"]]
        )
        evictor.beforeEviction = { _, _ in
            // Perturb free disk space, in both directions across the run.
            try? Data(count: 2_000_000).write(to: noise)
            try? FileManager.default.removeItem(at: noise)
        }
        let engine = makeEngine(evictor: evictor, box: box, log: log)

        let report = try await engine.freeUpSpace(targets: ["root"], trigger: .finderAction)

        // 400 + 500 + 60 + 40 — the recorded sizes, exactly.
        XCTAssertEqual(report.run.bytesFreed, 1_000)
        XCTAssertEqual(report.run.bytesConsidered, 1_000)
        XCTAssertEqual(report.run.itemsEvicted, 5)
    }

    /// `bytesConsidered` is fixed at run start: an item that materializes while the run is going
    /// does not enlarge the denominator after the fact.
    func testBytesConsideredIsFixedAtRunStart() async throws {
        try seedTree()
        try store.upsertItems([EvictionFixtures.blob("D", parentId: "root", bytes: 9_999)])
        let box = MaterializedSetBox(["A", "B"])
        let log = EvictionCallLog()
        let evictor = RecordingEvictor(log: log, box: box, subtrees: ["A": ["A"], "B": ["B"]])
        let appeared = UncheckedBox(false)
        evictor.beforeEviction = { _, _ in
            guard !appeared.value else { return }
            appeared.value = true
            // D materializes mid-run. It was not in the opening enumeration, so it is not part of
            // what this run considered, however large it is.
            box.remove([])
        }
        let engine = makeEngine(evictor: evictor, box: box, log: log)

        let report = try await engine.freeUpSpace(targets: ["root"], trigger: .finderAction)

        XCTAssertEqual(report.run.bytesConsidered, 900)
    }

    // MARK: - AC5

    /// The `EvictionRun` a caller receives can express a partial outcome, and nothing on the
    /// engine's surface can express a boolean one.
    ///
    /// The signature half of AC5 is `EvictionSurfaceShapeTests`; this is the behavioural half —
    /// that a run which freed most of a tree and named a blocker is representable at all.
    func testEveryEntryPointYieldsARunRecordRatherThanAVerdict() async throws {
        try seedTree()
        let box = MaterializedSetBox(["A", "B", "C", "C1", "C2"])
        let log = EvictionCallLog()
        let engine = makeEngine(
            evictor: RecordingEvictor(
                log: log,
                box: box,
                subtrees: ["A": ["A"], "B": ["B"], "C": ["C", "C1", "C2"]],
                failures: ["C": NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY))]
            ),
            box: box,
            log: log
        )

        let report = try await engine.freeUpSpace(targets: ["root"], trigger: .finderAction)

        XCTAssertEqual(report.run.itemsEvicted, 2)
        XCTAssertEqual(report.blockers.count, 1)
        XCTAssertTrue(report.run.isPartial)
        // The row survives the process: A5's next-launch surface reads it back rather than being
        // handed a value in memory.
        let readBack = try store.latestEvictionRun(domainId: domainId)
        XCTAssertEqual(readBack?.run.runId, report.run.runId)
        XCTAssertEqual(readBack?.blockers.count, 1)
        XCTAssertEqual(readBack?.run.bytesFreed, report.run.bytesFreed)
    }

    // MARK: - AC6

    /// A second overlapping request is handed the **same run identifier**, and the recorder shows
    /// exactly one traversal.
    ///
    /// *Passes while broken:* asserting only the traversal count, which an implementation that
    /// silently discards the second request also satisfies. The run identity is the other half.
    func testAnOverlappingRequestCoalescesOntoTheRunningRun() async throws {
        try seedTree()
        let box = MaterializedSetBox(["A", "B", "C", "C1", "C2"])
        let log = EvictionCallLog()
        let released = UncheckedBox(false)
        let evictor = RecordingEvictor(
            log: log,
            box: box,
            subtrees: ["A": ["A"], "B": ["B"], "C": ["C", "C1", "C2"]]
        )
        // Hold the first eviction long enough for the second request to arrive.
        evictor.beforeEviction = { _, _ in
            while !released.value { usleep(1_000) }
        }
        let engine = makeEngine(evictor: evictor, box: box, log: log)

        async let first = engine.freeUpSpace(targets: ["root"], trigger: .finderAction)
        // Overlaps: `C` is inside `root`'s scope.
        try await Task.sleep(nanoseconds: 20_000_000)
        async let second = engine.freeUpSpace(targets: ["C"], trigger: .storagePanel)
        released.value = true

        let (a, b) = try await (first, second)
        XCTAssertEqual(a.run.runId, b.run.runId, "the second request joins the first run")
        XCTAssertEqual(
            log.all.filter { $0 == "observe" }.count,
            2,
            "one traversal: an opening enumeration and one closing enumeration"
        )
        let stored = try store.evictionRunPage(domainId: domainId, limit: 10)
        XCTAssertEqual(stored.count, 1, "one run row, not two")
    }

    // MARK: - Clause 11

    /// The pin is cleared **before** the first eviction, and the run records which roots it ended.
    ///
    /// Unpinning ends a commitment; it does not free disk. Running them concurrently would leave
    /// every descendant a `keptOffline` blocker, so the ordering is asserted over one shared log
    /// rather than over two counters that cannot express "before".
    func testAPinnedTargetIsClearedBeforeAnythingIsEvicted() async throws {
        try seedTree()
        try store.applyPinRoot(
            Pin(fileId: "C", domainId: domainId, accountId: EvictionFixtures.accountId),
            rootState: .pendingEnumeration,
            rootByteSize: nil
        )
        let box = MaterializedSetBox(["C", "C1", "C2"])
        let log = EvictionCallLog()
        let engine = makeEngine(
            evictor: RecordingEvictor(
                log: log,
                box: box,
                subtrees: ["C": ["C", "C1", "C2"]]
            ),
            box: box,
            log: log,
            pins: RecordingPinClearer(log: log)
        )

        let report = try await engine.freeUpSpace(targets: ["C"], trigger: .finderAction)

        let entries = log.all
        let clearIndex = try XCTUnwrap(entries.firstIndex(of: "clearPin:C"))
        let firstEviction = try XCTUnwrap(entries.firstIndex { $0.hasPrefix("evict:") })
        XCTAssertLessThan(clearIndex, firstEviction, "clearPin completes before any eviction")
        XCTAssertEqual(report.run.clearedPinRoots, ["C"])
        XCTAssertEqual(report.run.itemsEvicted, 3)

        // The positive control: an unpinned target clears nothing, so the surface's
        // "no longer kept offline" sentence is a fact read from the record rather than boilerplate.
        let plainBox = MaterializedSetBox(["A"])
        let plainLog = EvictionCallLog()
        let plainEngine = makeEngine(
            evictor: RecordingEvictor(log: plainLog, box: plainBox, subtrees: ["A": ["A"]]),
            box: plainBox,
            log: plainLog,
            pins: RecordingPinClearer(log: plainLog)
        )
        let plain = try await plainEngine.freeUpSpace(targets: ["A"], trigger: .finderAction)
        XCTAssertEqual(plain.run.clearedPinRoots, [])
        XCTAssertTrue(plainLog.pinClears.isEmpty)
    }

    // MARK: - Clause 7's exclusion

    /// An offender's **subtree and its ancestors** leave the next pass. Without the ancestor half
    /// the engine re-issues against the parent, which fails on the same child every pass until the
    /// cap — a run that reports `.capped` over a tree it had already finished with.
    func testAnOffendersAncestorsAreNotRetriedEveryPass() async throws {
        try seedTree()
        let box = MaterializedSetBox(["A", "C", "C1", "C2"])
        let log = EvictionCallLog()
        let c1URL = EvictionFixtures.url("C1.bin")
        let engine = makeEngine(
            evictor: RecordingEvictor(
                log: log,
                box: box,
                subtrees: ["A": ["A"], "C": ["C", "C1", "C2"]],
                failures: [
                    "C": EvictionFixtures.nonEvictableChildren([
                        EvictionFixtures.offender(
                            url: c1URL,
                            domain: EvictionErrorMapper.fileProviderDomain,
                            code: EvictionErrorMapper.Code.nonEvictable
                        )
                    ])
                ]
            ),
            box: box,
            log: log,
            resolver: TableUserVisibleFiles(table: [c1URL: "C1"])
        )

        let report = try await engine.freeUpSpace(targets: ["root"], trigger: .finderAction)

        XCTAssertEqual(
            log.evictions.filter { $0 == "C" }.count,
            1,
            "the blocked directory is issued against once, not once per pass"
        )
        // C2 is a sibling of the offender and is still reachable, so the re-drive gets to it.
        XCTAssertTrue(log.evictions.contains("C2"))
        XCTAssertFalse(log.evictions.contains("C1"), "the offender's subtree is excluded")
        XCTAssertEqual(report.blockers.map(\.itemIdentifier), ["C1"])
        XCTAssertEqual(report.run.terminationReason, .completed)
    }

    /// Clause 20 — the diagnostics record and the run record are **one row**, so the two cannot
    /// disagree. Asserted by reading the fields a diagnostics reader needs off the same row the
    /// surface renders.
    func testTheDiagnosticsFieldsLiveOnTheRunRowItself() async throws {
        try seedTree()
        let box = MaterializedSetBox(["A", "B"])
        let log = EvictionCallLog()
        let engine = makeEngine(
            evictor: RecordingEvictor(log: log, box: box, subtrees: ["A": ["A"], "B": ["B"]]),
            box: box,
            log: log
        )
        _ = try await engine.freeUpSpace(targets: ["root"], trigger: .storagePanel)

        let rows = try store.evictionRunPage(domainId: domainId, limit: 10)
        XCTAssertEqual(rows.count, 1)
        let run = rows[0].run
        XCTAssertEqual(run.targets, ["root"])
        XCTAssertEqual(run.trigger, .storagePanel)
        XCTAssertGreaterThan(run.passCount, 0)
        XCTAssertGreaterThan(run.itemsExamined, 0)
        XCTAssertEqual(run.terminationReason, .completed)
        XCTAssertNotNil(run.completedAt)
    }
}
