import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC9 — clause 1's gate, twice, plus clause 13's negative and AC5's signature half.
///
/// **The literal shim AC9(a) describes is the weaker of the two forms available, and this uses the
/// stronger one.** A shim only catches calls that go *through* the shim: an engine that reached
/// `FileManager.default` directly would satisfy it while deleting a user's files. So AC9(a) is
/// implemented as a survival test over real files on disk — the engine runs a full pass against a
/// directory of real bytes, and every file and every byte length has to be there afterwards. That
/// fails on a removal by **any** route, including one no shim would see. AC9(b)'s source scan is
/// the second gate and catches the symbols before they can run at all.
final class EvictionSafetyGateTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private let domainId = EvictionFixtures.domainId

    /// The four APIs clause 1 forbids on this path, matched **as calls**.
    ///
    /// A bare substring match is not usable here and finding that out was the point of running it:
    /// the engine's own `scopeTruncated` flag contains "truncate", so the first form of this gate
    /// failed on an honest variable name. A rule that has to be exempted stops being read, so the
    /// pattern names the call shape instead — which is the thing clause 1 actually forbids. The
    /// residual gap (a function *reference* taken without calling it) is what the filesystem
    /// survival test above closes, and it closes it for any removal route rather than these four.
    static let forbiddenCallPattern = #"\b(removeItem|unlink|ftruncate|truncate)\s*\("#

    static func forbiddenCalls(in code: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: forbiddenCallPattern) else { return [] }
        let range = NSRange(code.startIndex..<code.endIndex, in: code)
        return regex.matches(in: code, range: range).compactMap { match in
            Range(match.range(at: 1), in: code).map { String(code[$0]) }
        }
    }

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

    // MARK: - AC9(a) — nothing on disk is touched by a run

    func testARunRemovesNothingFromTheFilesystem() async throws {
        let storagePath = directory.appendingPathComponent("storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storagePath, withIntermediateDirectories: true)
        var expected: [String: Int] = [:]
        for name in ["A.bin", "B.bin", "C1.bin", "C2.bin"] {
            let url = storagePath.appendingPathComponent(name)
            let bytes = Data(count: 4_096)
            try bytes.write(to: url)
            expected[name] = bytes.count
        }

        try store.upsertItems([
            EvictionFixtures.folder("root", parentId: nil),
            EvictionFixtures.blob("A", parentId: "root", bytes: 400),
            EvictionFixtures.blob("B", parentId: "root", bytes: 500),
            EvictionFixtures.folder("C", parentId: "root"),
            EvictionFixtures.blob("C1", parentId: "C", bytes: 60),
            EvictionFixtures.blob("C2", parentId: "C", bytes: 40),
        ])
        let box = MaterializedSetBox(["A", "B", "C", "C1", "C2"])
        let log = EvictionCallLog()
        let engine = EvictionEngine(
            domainId: domainId,
            domainIdentifier: EvictionFixtures.domainIdentifier,
            store: store,
            evictor: RecordingEvictor(
                log: log,
                box: box,
                subtrees: ["A": ["A"], "B": ["B"], "C": ["C", "C1", "C2"]]
            ),
            observer: BoxedMaterializedSet(box: box, log: log)
        )

        let report = try await engine.freeUpSpace(targets: ["root"], trigger: .finderAction)

        // The positive control: the run genuinely did the work, so the survival below is a
        // statement about a run that happened rather than about one that no-oped.
        XCTAssertEqual(report.run.itemsEvicted, 5)
        XCTAssertFalse(log.evictions.isEmpty)

        var observed: [String: Int] = [:]
        for url in try FileManager.default.contentsOfDirectory(
            at: storagePath,
            includingPropertiesForKeys: nil
        ) {
            observed[url.lastPathComponent] = try Data(contentsOf: url).count
        }
        XCTAssertEqual(
            observed,
            expected,
            "every file and every byte length survives — eviction goes through evictItem alone"
        )
    }

    // MARK: - AC9(b) — the module's own source

    /// A scan over the eviction module for the four forbidden symbols.
    ///
    /// **Scoped to this module deliberately**: `removeItem`, `unlink`, `truncate` and `ftruncate`
    /// stay legitimate elsewhere in `apps/macos` — user-initiated delete, temporary files, domain
    /// teardown — so a repo-wide ban would have to be exempted rather than obeyed, and an
    /// exempted rule stops being read.
    ///
    /// Comments are stripped before matching, because every file on this path *documents* the APIs
    /// it must not use, and a raw-text scan would fail on its own explanation of why it passes.
    func testTheEvictionModuleNamesNoneOfTheForbiddenAPIs() throws {
        let files = try scannedFiles()
        // The positive control first: the failure mode of a grep gate is that it reads nothing and
        // reports a clean tree.
        XCTAssertGreaterThan(files.count, 5, "the source scan found almost nothing — check the path")

        var findings: [String] = []
        for url in files {
            let code = FetchSourceScanTests.code(in: try String(contentsOf: url, encoding: .utf8))
            for symbol in Self.forbiddenCalls(in: code) {
                findings.append("\(url.lastPathComponent): \(symbol)")
            }
        }
        XCTAssertEqual(findings, [], "clause 1: the only reclamation call is evictItem")

        // The control on the *matcher*: it does fire on each of the four, as calls.
        XCTAssertEqual(
            Self.forbiddenCalls(
                in: """
                    try FileManager.default.removeItem(at: url)
                    unlink(path)
                    truncate(path, 0)
                    ftruncate(fd, 0)
                    """
            ),
            ["removeItem", "unlink", "truncate", "ftruncate"]
        )
        // And it does not fire on an identifier that merely contains one of the words, which is
        // what made the substring form unusable.
        XCTAssertEqual(Self.forbiddenCalls(in: "if scopeTruncated { return }"), [])
        // And the control on the comment stripper: a symbol in a comment is not a finding, which
        // is what lets these files explain themselves.
        XCTAssertEqual(
            Self.forbiddenCalls(
                in: FetchSourceScanTests.code(in: "// never call removeItem(at:) here")
            ),
            []
        )
    }

    /// Clause 13 — the negative this feature can actually assert.
    ///
    /// It cannot prove `isUploaded` is reported honestly; that is set at the item-construction site
    /// in SCR-0005 and SCR-0007 and is R3's escalation. It proves only that *we* never write it to
    /// make an item eligible for eviction or to enlarge reported purgeable space.
    func testTheEvictionModuleNeverWritesIsUploaded() throws {
        let files = try scannedFiles()
        XCTAssertGreaterThan(files.count, 5, "the source scan found almost nothing — check the path")

        var findings: [String] = []
        for url in files {
            let code = FetchSourceScanTests.code(in: try String(contentsOf: url, encoding: .utf8))
            if code.contains("isUploaded") {
                findings.append(url.lastPathComponent)
            }
        }
        XCTAssertEqual(findings, [])
    }

    private func scannedFiles() throws -> [URL] {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Eviction
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Sources", isDirectory: true)
        let roots = [
            sources.appendingPathComponent("AppCore/Eviction", isDirectory: true),
            sources.appendingPathComponent("AppUI/Eviction", isDirectory: true),
        ]
        var files: [URL] = []
        for root in roots {
            files += try FileManager.default
                .contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
        }
        files += [
            sources.appendingPathComponent("SyncStore/EvictionModels.swift"),
            sources.appendingPathComponent("SyncStore/EvictionStore.swift"),
        ]
        return files.sorted { $0.path < $1.path }
    }
}

/// AC5's signature half — over the eviction module's own API surface.
///
/// **Not** over `NSFileProviderCustomAction.performAction`, whose `(Error?)` completion Apple
/// fixes; clause 9's rule about what that completion may carry is asserted behaviourally in
/// `EvictionEntryPointTests`.
///
/// A signature test rather than a source scan because the shape is what matters: an entry point
/// that returned `Bool` or `Result<Void, Error>` could express "it worked" over a run that freed
/// 890 MB of 1.1 GB and named two blockers, and that claim is the one this whole feature exists to
/// refuse to make.
final class EvictionSurfaceShapeTests: XCTestCase {
    func testEveryEngineEntryPointYieldsARunRecord() {
        // The compiler is the assertion: each binding below only type-checks because the member
        // returns what it says it does. A member changed to `Bool` fails to build here, which is
        // an earlier and louder failure than a runtime check on a reflected signature.
        let free: (EvictionEngine) -> ([String], EvictionTrigger) async throws -> EvictionRunReport =
            { engine in { try await engine.freeUpSpace(targets: $0, trigger: $1) } }
        let drain: (EvictionEntryPoints) -> (Int) async throws -> [EvictionRunReport] =
            { entry in { try await entry.drainCommands(limit: $0) } }
        let enforce: (CeilingEnforcer) -> (CacheCeiling) async throws -> CeilingEnforcer.Outcome =
            { enforcer in { try await enforcer.enforce(ceiling: $0) } }
        XCTAssertNotNil(free)
        XCTAssertNotNil(drain)
        XCTAssertNotNil(enforce)

        // The ceiling's outcome is the one type here that is not an `EvictionRunReport`, and it
        // still cannot express a verdict: every case names a state, and the case that ran carries
        // the run itself.
        let outcomes: [CeilingEnforcer.Outcome] = [
            .systemManaged,
            .throttled(nextEligibleAt: Date()),
            .alreadyUnderCeiling(materializedBytes: 0, ceiling: 0),
            .pinnedExceedsCeiling(pinnedBytes: 0, ceiling: 0),
            .noEvictableCandidates(materializedBytes: 0, ceiling: 0),
        ]
        XCTAssertEqual(outcomes.count, 5)
    }

    /// Clause 3 — the record itself carries no boolean verdict. `isPartial` is derived from the
    /// two byte figures and the termination reason rather than stored, so nothing can write a
    /// "success" that disagrees with the numbers beside it.
    func testTheRunRecordCarriesNoStoredVerdict() {
        let complete = EvictionRun(
            domainId: "d",
            targets: ["t"],
            trigger: .finderAction,
            bytesConsidered: 100,
            bytesFreed: 100,
            startedAt: Date()
        )
        let partial = EvictionRun(
            domainId: "d",
            targets: ["t"],
            trigger: .finderAction,
            bytesConsidered: 100,
            bytesFreed: 40,
            startedAt: Date()
        )
        let capped = EvictionRun(
            domainId: "d",
            targets: ["t"],
            trigger: .finderAction,
            bytesConsidered: 100,
            bytesFreed: 100,
            terminationReason: .capped,
            startedAt: Date()
        )
        XCTAssertFalse(complete.isPartial)
        XCTAssertTrue(partial.isPartial)
        XCTAssertTrue(capped.isPartial, "a capped run that freed everything it saw is still partial")
    }
}
