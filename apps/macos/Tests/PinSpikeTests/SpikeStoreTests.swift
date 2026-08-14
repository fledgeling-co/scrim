import Foundation
import XCTest

@testable import PinSpike

#if SCRIM_PIN_SPIKE

    /// The store's three load-bearing properties: the pin-set total is a query and not a walk
    /// (AC9), enqueue-and-persist is atomic (AC11), and terminal is terminal (AC8's precondition).
    final class SpikeStoreTests: XCTestCase {
        private func makeStore() throws -> SpikeStore {
            try SpikeStore(
                url: TempDirectory.make(self).appendingPathComponent("spike.sqlite")
            )
        }

        // MARK: - AC9

        /// The pin-set byte total returns a value **while no file exists on disk at all**.
        ///
        /// That is the assertion, rather than counting calls into an injected probe: an
        /// implementation that walked the filesystem would return 0 here and fail, whereas a probe
        /// the store holds no reference to records zero calls no matter what the store does. The
        /// walking control below is what proves the two answers differ.
        func testThePinSetTotalIsAQueryAndNotAWalk() throws {
            let store = try makeStore()
            let directory = TempDirectory.make(self)
            for index in 0..<50 {
                try store.upsert(
                    SpikeItemRecord(
                        identifier: "blob-\(index)",
                        isFolder: false,
                        byteSize: 1_024,
                        state: .materialized
                    )
                )
            }
            // Folders and non-terminal rows are not pinned bytes.
            try store.upsert(
                SpikeItemRecord(identifier: "folder-1", isFolder: true, state: .materialized)
            )
            try store.upsert(
                SpikeItemRecord(identifier: "blob-pending", byteSize: 9_999, state: .pending)
            )

            XCTAssertEqual(try store.pinSetByteTotal(), 51_200)

            // The control: the same question answered by walking, over the same (empty) tree.
            XCTAssertEqual(
                Self.walkedByteTotal(of: directory),
                0,
                "the corpus is not on this disk, so a walking implementation would answer 0 — "
                    + "which is what makes the query above a real assertion"
            )
        }

        /// AC9 as the run reports it: a byte total present with a filesystem-probe count of zero.
        func testTheAssessmentScoresAProbedPinSetAsAFailure() throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            func assess(probes: Int, total: Int64?) -> SpikeCriterionOutcome? {
                SpikeRunValidity.assess(
                    SpikeRunObservations(
                        plan: SpikeRunPlan(arm: .imperative, runIndex: 1, manifestDigest: ""),
                        manifest: manifest,
                        startState: startState(
                            folders: manifest.folderCount,
                            blobs: 0,
                            expectedFolders: manifest.folderCount
                        ),
                        armStartedAt: Date(),
                        completion: .running(observedBlobs: 1),
                        quota: SpikeQuotaTally(),
                        footprint: denseFootprint(),
                        duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: []),
                        pinSetByteTotal: total,
                        pinSetFilesystemProbes: probes
                    )
                ).criterion("AC9")
            }
            XCTAssertEqual(assess(probes: 0, total: 4_096)?.passed, true)
            XCTAssertEqual(assess(probes: 1, total: 4_096)?.passed, false)
            XCTAssertEqual(assess(probes: 0, total: nil)?.passed, false)
        }

        // MARK: - AC11

        /// A failure between the enqueue and the persist leaves the store with **neither a lost nor
        /// a duplicated item**: the whole transaction rolls back.
        func testEnqueueAndPersistIsAtomic() throws {
            let store = try makeStore()
            struct Injected: Error {}

            let records = (0..<5).map {
                SpikeItemRecord(identifier: "blob-\($0)", byteSize: 100, state: .pending)
            }
            XCTAssertThrowsError(
                try store.enqueueAndPersist(
                    .blob,
                    items: records,
                    cursorScope: "folder:root",
                    cursorToken: "page-2",
                    willCommit: { throw Injected() }
                )
            )

            XCTAssertEqual(try store.queueDepth(.blob), 0, "nothing enqueued")
            XCTAssertNil(try store.item("blob-0"), "no item row survived")
            XCTAssertNil(try store.cursor(scope: "folder:root"), "no cursor advanced")

            // The positive control: the same call without the injected failure lands all three.
            try store.enqueueAndPersist(
                .blob,
                items: records,
                cursorScope: "folder:root",
                cursorToken: "page-2"
            )
            XCTAssertEqual(try store.queueDepth(.blob), 5)
            XCTAssertNotNil(try store.item("blob-0"))
            XCTAssertEqual(try store.cursor(scope: "folder:root"), "page-2")
        }

        /// A re-enqueue of the same identifier does not double it. A relaunch replaying the last
        /// page is normal; two queue rows for one file is a duplicate transfer waiting to happen.
        func testReenqueueingAnIdentifierDoesNotDuplicateIt() throws {
            let store = try makeStore()
            let record = SpikeItemRecord(identifier: "blob-1", byteSize: 10, state: .pending)
            try store.enqueueAndPersist(.blob, items: [record])
            try store.enqueueAndPersist(.blob, items: [record])
            XCTAssertEqual(try store.queueDepth(.blob), 1)
        }

        /// The two queues are separately bounded (A4). A claim against one must not consume the
        /// other's budget, or the cheap queue starves the expensive one.
        func testTheTwoQueuesClaimIndependently() throws {
            let store = try makeStore()
            try store.enqueueAndPersist(
                .folder,
                items: (0..<10).map {
                    SpikeItemRecord(identifier: "f-\($0)", isFolder: true, state: .pending)
                }
            )
            try store.enqueueAndPersist(
                .blob,
                items: (0..<10).map { SpikeItemRecord(identifier: "b-\($0)", state: .pending) }
            )
            XCTAssertEqual(try store.claim(.folder, limit: 2).count, 2)
            XCTAssertEqual(try store.claim(.blob, limit: 4).count, 4)
            XCTAssertEqual(try store.claim(.folder, limit: 2).count, 2)
        }

        // MARK: - The state machine

        /// Terminal is terminal. A resume that "retries" a materialized item is the duplicate
        /// transfer R12 counts, so it fails here rather than costing 200 units and being noticed
        /// afterwards.
        func testATerminalItemCannotBeRestarted() throws {
            let store = try makeStore()
            try store.upsert(SpikeItemRecord(identifier: "blob-1", state: .pending))
            try store.transition("blob-1", to: .inFlight)
            try store.transition("blob-1", to: .materialized)

            XCTAssertThrowsError(try store.transition("blob-1", to: .inFlight)) { error in
                XCTAssertEqual(
                    error as? SpikeStateError,
                    .illegalTransition(identifier: "blob-1", from: .materialized, to: .inFlight)
                )
            }
            XCTAssertThrowsError(try store.transition("blob-1", to: .pending))
        }

        /// An in-flight item may return to pending — that is a retry of work that never finished,
        /// and it is the transition a throttled download takes.
        func testAnInFlightItemMayReturnToPending() throws {
            let store = try makeStore()
            try store.upsert(SpikeItemRecord(identifier: "blob-1", state: .pending))
            try store.transition("blob-1", to: .inFlight)
            try store.transition("blob-1", to: .pending)
            XCTAssertEqual(try store.item("blob-1")?.state, .pending)
        }

        func testTerminalIdentifiersCoverEveryTerminalState() throws {
            let store = try makeStore()
            try store.upsert(SpikeItemRecord(identifier: "done", state: .materialized))
            try store.upsert(SpikeItemRecord(identifier: "doc", state: .skippedWorkspaceNative))
            try store.upsert(SpikeItemRecord(identifier: "bad", state: .errored))
            try store.upsert(SpikeItemRecord(identifier: "waiting", state: .pending))
            XCTAssertEqual(try store.terminalIdentifiers(), ["done", "doc", "bad"])
        }

        /// The spike's database is its own file with its own tables. A spike table in the shipping
        /// store would be a migration that ships, which no `#if` around Swift can undo.
        func testTheSpikeDatabaseCarriesOnlySpikeTables() throws {
            let store = try makeStore()
            let names = try Self.tableNames(at: store.url)
            XCTAssertEqual(
                names.filter { !$0.hasPrefix("grdb_") && !$0.hasPrefix("sqlite_") }.sorted(),
                ["spike_blob_queue", "spike_cursor", "spike_folder_queue", "spike_item"]
            )
        }

        // MARK: - Helpers

        /// The control for AC9: what a walking implementation would answer.
        static func walkedByteTotal(of directory: URL) -> Int64 {
            var total: Int64 = 0
            guard
                let walker = FileManager.default.enumerator(
                    at: directory,
                    includingPropertiesForKeys: [.fileSizeKey]
                )
            else { return 0 }
            for case let url as URL in walker {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                total += Int64(size)
            }
            return total
        }

        static func tableNames(at url: URL) throws -> [String] {
            // Read through a second connection rather than through the store's own API: asking the
            // store what tables it made would be asking it to mark its own homework.
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            process.arguments = [url.path, ".tables"]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
                .split(whereSeparator: { $0 == " " || $0 == "\n" })
                .map(String.init)
        }
    }

#endif
