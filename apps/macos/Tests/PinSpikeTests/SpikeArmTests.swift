import Foundation
import XCTest

@testable import PinSpike

#if SCRIM_PIN_SPIKE

    /// The two arms, and the properties that make them different things rather than two versions of
    /// the same thing.
    final class SpikeArmTests: XCTestCase {
        private func makeStore() throws -> SpikeStore {
            try SpikeStore(
                url: TempDirectory.make(self).appendingPathComponent("spike.sqlite")
            )
        }

        // MARK: - Arm A

        /// The whole arm: eager on the pin root, inherited everywhere below.
        func testArmAAnswersEagerOnlyForThePinRoot() throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 20, depth: 8)
            let arm = SpikeArmA(store: try makeStore(), manifest: manifest)

            XCTAssertEqual(
                arm.contentPolicy(for: manifest.rootIdentifier),
                .downloadEagerlyAndKeepDownloaded
            )
            for identifier in manifest.folderIdentifiers.subtracting([manifest.rootIdentifier]) {
                XCTAssertEqual(arm.contentPolicy(for: identifier), .inherited)
            }
            for identifier in manifest.blobIdentifiers {
                XCTAssertEqual(arm.contentPolicy(for: identifier), .inherited)
            }
        }

        /// **Arm A owns no recursion and issues no request.** Asserted as a property of the type:
        /// `SpikeArmA` has no download-requesting seam to call, and the source scan
        /// (`SpikeSourceScanTests`) closes the other half by refusing the symbol in the file. An
        /// arm that issued a request would be Arm B with extra steps, and the comparison would then
        /// measure the same thing twice.
        func testArmAHoldsNoDownloadRequestingSeam() throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 20, depth: 8)
            let arm = SpikeArmA(store: try makeStore(), manifest: manifest)
            try arm.establishPinSet()
            let mirror = Mirror(reflecting: arm)
            for child in mirror.children {
                XCTAssertFalse(
                    child.value is SpikeDownloadRequesting,
                    "SpikeArmA holds \(child.label ?? "?"), which can request a download"
                )
            }
        }

        /// R7 — the pin set exists before the policy does anything, and it records **intent**
        /// (`pending`), not materialization. Writing `materialized` here is the store-witnessed
        /// reset defect in its purest form.
        func testArmAEstablishesThePinSetAsPendingRatherThanMaterialized() throws {
            let manifest = try ManifestFixture.clearingFloors(
                blobs: 20,
                depth: 8,
                workspaceNative: 3
            )
            let store = try makeStore()
            let arm = SpikeArmA(store: store, manifest: manifest)
            try arm.establishPinSet()

            XCTAssertEqual(try store.count(state: .materialized), 0)
            XCTAssertEqual(
                try store.count(state: .pending),
                manifest.blobCount + manifest.folderCount
            )
            // R10 — Workspace-native rows are terminal on arrival and separately counted.
            XCTAssertEqual(try store.count(state: .skippedWorkspaceNative), 3)
            XCTAssertEqual(try store.pinSetByteTotal(), 0, "nothing is materialized yet")
        }

        /// Promotion follows the **system's** account, and only for items the system named.
        func testArmAPromotesOnlyWhatTheSystemMaterialized() throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 20, depth: 8)
            let store = try makeStore()
            let arm = SpikeArmA(store: store, manifest: manifest)
            try arm.establishPinSet()

            let materialized = Set(manifest.blobIdentifiers.sorted().prefix(5))
            try arm.recordMaterialized(materialized)

            XCTAssertEqual(try store.count(state: .materialized), 5)
            XCTAssertEqual(try arm.pinSetByteTotal(), 5 * 4_096)
            // Idempotent: a repeated notification must not throw or double-count.
            try arm.recordMaterialized(materialized)
            XCTAssertEqual(try store.count(state: .materialized), 5)
        }

        /// R14/Q2 — Arm A cannot feed a per-root fraction, and says so rather than being scored on
        /// speed alone (R21).
        func testArmAReportsNoPerRootProgressSignal() throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 20, depth: 8)
            let signals = SpikeArmA(store: try makeStore(), manifest: manifest).progressSignals()
            guard case .no(let reason) = signals.perRootCompletionFraction else {
                return XCTFail("expected no, got \(signals.perRootCompletionFraction)")
            }
            XCTAssertTrue(reason.contains("domain-wide"))
            guard case .notRecorded(let why) = signals.perItemDownloadTransitions else {
                return XCTFail("per-item transitions must be recorded as deliberately not recorded")
            }
            XCTAssertTrue(why.contains("replicated extension"))
        }

        // MARK: - Arm B

        /// R10/AC10 — a Google Doc is **skipped, not errored**, and no export is attempted. It is a
        /// fact about the file, not a failure of the arm, and scoring it as one would make an arm
        /// look worse for a corpus property it did not choose.
        func testArmBSkipsWorkspaceNativeRowsWithoutExporting() async throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            let store = try makeStore()
            let lister = StubLister()
            let requester = RecordingDownloadRequester()
            let log = try SpikeAppendOnlyLog(
                url: TempDirectory.make(self).appendingPathComponent("t.jsonl")
            )

            lister.pages[manifest.rootIdentifier] = [
                SpikeListingPage(items: [
                    SpikeListedItem(
                        identifier: "blob-real",
                        parentIdentifier: manifest.rootIdentifier,
                        isFolder: false,
                        byteSize: 4_096,
                        headRevisionID: "rev-1",
                        md5Checksum: "abc"
                    ),
                    // No md5, no sha256, no headRevisionId — a Workspace-native row.
                    SpikeListedItem(
                        identifier: "google-doc-1",
                        parentIdentifier: manifest.rootIdentifier,
                        isFolder: false
                    ),
                ])
            ]

            let arm = SpikeArmB(
                store: store,
                manifest: manifest,
                plan: SpikeRunPlan(arm: .imperative, runIndex: 1, manifestDigest: ""),
                lister: lister,
                downloadRequester: requester,
                ledger: SpikeQuotaLedger(),
                transfers: log
            )
            try await arm.seed()
            _ = try await arm.drainFolderQueue()

            XCTAssertEqual(try store.item("google-doc-1")?.state, .skippedWorkspaceNative)
            XCTAssertNotEqual(try store.item("google-doc-1")?.state, .errored)
            let skipped = await arm.skippedCount
            let errored = await arm.erroredCount
            XCTAssertEqual(skipped, 1)
            XCTAssertEqual(errored, 0)
            XCTAssertTrue(lister.requestedExports.isEmpty, "no export may be attempted")

            // And it is never enqueued, so no worker can pick it up and try.
            _ = try await arm.drainBlobQueue()
            XCTAssertFalse(requester.requested.contains("google-doc-1"))
            XCTAssertTrue(requester.requested.contains("blob-real"))
        }

        /// R8 — one `requestDownloadForItem` per blob, bounded by the plan's cap.
        func testArmBIssuesOneRequestPerBlobWithinItsCap() async throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            let store = try makeStore()
            let requester = RecordingDownloadRequester()
            let arm = SpikeArmB(
                store: store,
                manifest: manifest,
                plan: SpikeRunPlan(
                    arm: .imperative,
                    runIndex: 1,
                    manifestDigest: "",
                    concurrentBlobDownloads: 4
                ),
                lister: StubLister(),
                downloadRequester: requester,
                ledger: SpikeQuotaLedger(),
                transfers: try SpikeAppendOnlyLog(
                    url: TempDirectory.make(self).appendingPathComponent("t.jsonl")
                )
            )
            try store.enqueueAndPersist(
                .blob,
                items: (0..<10).map {
                    SpikeItemRecord(identifier: "b-\($0)", byteSize: 4_096, state: .pending)
                }
            )

            var issued = try await arm.drainBlobQueue()
            XCTAssertEqual(issued, 4)
            XCTAssertEqual(requester.requested.count, 4)
            issued = try await arm.drainBlobQueue()
            XCTAssertEqual(issued, 4)
            XCTAssertEqual(Set(requester.requested).count, 8, "no blob is requested twice")
        }

        /// A throttled request returns the item to the queue rather than erroring it, and the 403
        /// is recorded as a metric. Erroring here would let an arm "finish" a tree it gave up on.
        func testAThrottledRequestIsRequeuedAndRecorded() async throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            let store = try makeStore()
            let requester = RecordingDownloadRequester()
            requester.failure = { _ in
                SpikeThrottleError(status: 429, reason: "userRateLimitExceeded")
            }
            let ledger = SpikeQuotaLedger()
            let arm = SpikeArmB(
                store: store,
                manifest: manifest,
                plan: SpikeRunPlan(arm: .imperative, runIndex: 1, manifestDigest: ""),
                lister: StubLister(),
                downloadRequester: requester,
                ledger: ledger,
                transfers: try SpikeAppendOnlyLog(
                    url: TempDirectory.make(self).appendingPathComponent("t.jsonl")
                )
            )
            try store.enqueueAndPersist(
                .blob,
                items: [SpikeItemRecord(identifier: "b-1", byteSize: 10, state: .pending)]
            )
            _ = try await arm.drainBlobQueue()

            XCTAssertEqual(try store.item("b-1")?.state, .pending)
            XCTAssertEqual(try store.queueDepth(.blob), 1)
            XCTAssertEqual(ledger.tally().count429, 1)
            let erroredAfterThrottle = await arm.erroredCount
            XCTAssertEqual(erroredAfterThrottle, 0, "a throttle is not an error")
        }

        // MARK: - AC12

        /// A 64 MB fixture through Arm B's real materialization path, with peak resident growth
        /// below 8 MB.
        ///
        /// The measurement is the evidence; the source scan is a regression guard. Both are here
        /// because either alone passes on a broken implementation: a byte-count assertion passes on
        /// a buffering path, and a scan passes when it reads nothing.
        func testArmBStreamsASixtyFourMegabyteFixtureWithoutHoldingIt() async throws {
            let directory = TempDirectory.make(self)
            let source = directory.appendingPathComponent("fixture.bin")
            try Self.writeFixture(at: source, megabytes: 64)
            let destination = directory.appendingPathComponent("out.bin")

            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            let store = try makeStore()
            try store.enqueueAndPersist(
                .blob,
                items: [
                    SpikeItemRecord(
                        identifier: "big",
                        byteSize: 64 * 1_024 * 1_024,
                        state: .pending
                    )
                ]
            )
            try store.transition("big", to: .inFlight)

            let arm = SpikeArmB(
                store: store,
                manifest: manifest,
                plan: SpikeRunPlan(arm: .imperative, runIndex: 1, manifestDigest: ""),
                lister: StubLister(),
                downloadRequester: RecordingDownloadRequester(),
                ledger: SpikeQuotaLedger(),
                transfers: try SpikeAppendOnlyLog(
                    url: directory.appendingPathComponent("t.jsonl")
                )
            )

            // Settle before the baseline: a reading taken mid-allocation understates the growth.
            let baseline = TestFootprint.residentBytes()
            let result = try await arm.materialize(
                identifier: "big",
                contentVersion: "v1",
                from: SpikeStreamRequest(url: source),
                to: destination,
                via: SpikeStreamingDownloader()
            )
            let peak = TestFootprint.residentBytes()

            XCTAssertTrue(result.isSuccess)
            XCTAssertEqual(result.bytesWritten, 64 * 1_024 * 1_024)
            XCTAssertEqual(try store.item("big")?.state, .materialized)

            let growth = peak - baseline
            XCTAssertLessThan(
                growth,
                8 * 1_024 * 1_024,
                "resident growth of \(growth) B over a 64 MB transfer means the body was held"
            )
        }

        /// The positive control for the measurement above: the same instrument, pointed at a path
        /// that *does* hold the body, sees it. Without this the 8 MB bound could be an assertion
        /// that nothing can fail.
        func testTheFootprintInstrumentSeesABufferedSixtyFourMegabyteRead() throws {
            let directory = TempDirectory.make(self)
            let source = directory.appendingPathComponent("fixture.bin")
            try Self.writeFixture(at: source, megabytes: 64)

            let baseline = TestFootprint.residentBytes()
            // Not `.mappedIfSafe` — a genuine resident read, which is what the scan forbids.
            var held = try Data(contentsOf: source, options: [.uncached])
            held[0] = 1  // touch it so nothing can be optimised away
            let peak = TestFootprint.residentBytes()
            XCTAssertGreaterThan(
                peak - baseline,
                8 * 1_024 * 1_024,
                "the instrument cannot see a 64 MB buffer, so the streaming assertion proves nothing"
            )
            withExtendedLifetime(held) {}
        }

        static func writeFixture(at url: URL, megabytes: Int) throws {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            let chunk = Data(repeating: 0x5A, count: 1_024 * 1_024)
            for _ in 0..<megabytes { handle.write(chunk) }
        }
    }

#endif
