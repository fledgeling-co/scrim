import Foundation
import XCTest

@testable import PinSpike

#if SCRIM_PIN_SPIKE

    /// R12/AC7/AC8 — the duplicate count, and the instrument it is computed from.
    ///
    /// The log's durability is asserted first, because every assertion after it is worthless if the
    /// log can lose a record: an implementation that buffers reports **zero duplicates** for any
    /// arm, which is the failure mode that looks like a perfect result.
    final class SpikeTransferLogTests: XCTestCase {
        private let epoch = Date(timeIntervalSince1970: 2_000)

        // MARK: - Durability

        /// A second process writes 200 records and then `SIGKILL`s itself — no `deinit`, no close,
        /// no atexit flush. Every record must still be readable.
        func testTheLogSurvivesASIGKILLWithNoCleanClose() throws {
            let probe = Self.probeExecutable
            try XCTSkipIf(
                probe == nil,
                "ScrimPinLogProbe was not built next to the test bundle; the durability claim is "
                    + "unasserted rather than assumed"
            )
            let url = TempDirectory.make(self).appendingPathComponent("transfers.jsonl")

            let process = Process()
            process.executableURL = probe!
            process.arguments = [url.path, "200"]
            try process.run()
            process.waitUntilExit()

            // The probe kills itself, so the exit is by signal rather than by status.
            XCTAssertEqual(process.terminationReason, .uncaughtSignal)
            XCTAssertEqual(process.terminationStatus, SIGKILL)

            let (records, malformed) = try SpikeAppendOnlyLog.read(
                SpikeTransferEvent.self,
                from: url
            )
            XCTAssertEqual(records.count, 200, "a buffering log loses whatever it had not flushed")
            XCTAssertEqual(malformed, 0)
            XCTAssertEqual(records.first?.fileID, "blob-0")
            XCTAssertEqual(records.last?.fileID, "blob-199")
        }

        /// The same property in-process and without a helper: records are on disk before anything
        /// is closed. Kept unskipped so the durability claim still has a gate on a machine where
        /// the probe did not build.
        func testRecordsAreReadableBeforeTheWriterIsEverClosed() throws {
            let url = TempDirectory.make(self).appendingPathComponent("transfers.jsonl")
            let log = try SpikeAppendOnlyLog(url: url)
            for index in 0..<25 {
                try log.append(
                    SpikeTransferEvent(
                        at: epoch.addingTimeInterval(Double(index)),
                        fileID: "blob-\(index)",
                        contentVersion: "v1",
                        bytes: 10,
                        reachedTerminal: true
                    )
                )
            }
            let (records, _) = try SpikeAppendOnlyLog.read(SpikeTransferEvent.self, from: url)
            XCTAssertEqual(records.count, 25)
            withExtendedLifetime(log) {}
        }

        /// A record torn in half by a kill mid-write is dropped and **counted**, not silently
        /// swallowed and not fatal to the read.
        func testATornTrailingRecordIsCountedRatherThanSwallowed() throws {
            let url = TempDirectory.make(self).appendingPathComponent("transfers.jsonl")
            let log = try SpikeAppendOnlyLog(url: url)
            try log.append(
                SpikeTransferEvent(
                    at: epoch,
                    fileID: "blob-0",
                    contentVersion: "v1",
                    bytes: 10,
                    reachedTerminal: true
                )
            )
            withExtendedLifetime(log) {}
            let handle = try FileHandle(forWritingTo: url)
            handle.seekToEndOfFile()
            handle.write(Data("{\"at\":\"2026-".utf8))
            try handle.close()

            let (records, malformed) = try SpikeAppendOnlyLog.read(
                SpikeTransferEvent.self,
                from: url
            )
            XCTAssertEqual(records.count, 1)
            XCTAssertEqual(malformed, 1)
        }

        // MARK: - AC7

        /// A transfer for a `fileId` + content version already terminal before the kill is a
        /// duplicate, and it is itemized.
        func testARetransferOfATerminalItemIsADuplicate() {
            let events = [
                event("blob-1", version: "v1", terminal: true, at: 0),
                event("blob-2", version: "v1", terminal: true, at: 1),
                event("blob-1", version: "v1", terminal: true, at: 60, afterRestart: true),
            ]
            let report = SpikeTransferLog.report(
                events: events,
                terminalAfterRun: ["blob-1", "blob-2"]
            )
            XCTAssertEqual(report.count, 1)
            XCTAssertEqual(report.duplicates.first?.fileID, "blob-1")
            XCTAssertEqual(report.duplicates.first?.occurrences, 1)
            XCTAssertEqual(report.totalDuplicateBytes, 4_096)
        }

        /// A resume that re-fetches a **changed** file is correct work, not a duplicate. Keying on
        /// `fileId` alone would make every arm look worse the more correctly it handled a remote
        /// update, which would invert the thing R12 is trying to measure.
        func testARefetchOfAChangedFileIsNotADuplicate() {
            let events = [
                event("blob-1", version: "v1", terminal: true, at: 0),
                event("blob-1", version: "v2", terminal: true, at: 60, afterRestart: true),
            ]
            let report = SpikeTransferLog.report(events: events, terminalAfterRun: ["blob-1"])
            XCTAssertEqual(report.count, 0)
        }

        /// A partial transfer that never reached terminal, retried after the kill, is the resume
        /// working — not a duplicate.
        func testResumingAnUnfinishedTransferIsNotADuplicate() {
            let events = [
                event("blob-1", version: "v1", terminal: false, at: 0),
                event("blob-1", version: "v1", terminal: true, at: 60, afterRestart: true),
            ]
            let report = SpikeTransferLog.report(events: events, terminalAfterRun: ["blob-1"])
            XCTAssertEqual(report.count, 0)
        }

        // MARK: - AC8

        /// Anything terminal before the kill that the run does not end holding as terminal has
        /// regressed, and is named.
        func testAnItemThatRegressesFromTerminalIsReported() {
            let events = [
                event("blob-1", version: "v1", terminal: true, at: 0),
                event("blob-2", version: "v1", terminal: true, at: 1),
            ]
            let report = SpikeTransferLog.report(events: events, terminalAfterRun: ["blob-1"])
            XCTAssertEqual(report.regressedItems, ["blob-2"])
        }

        func testNothingRegressesWhenEveryTerminalItemStaysTerminal() {
            let events = [
                event("blob-1", version: "v1", terminal: true, at: 0),
                event("blob-2", version: "v1", terminal: true, at: 1),
            ]
            let report = SpikeTransferLog.report(
                events: events,
                terminalAfterRun: ["blob-1", "blob-2", "blob-3"]
            )
            XCTAssertTrue(report.regressedItems.isEmpty)
        }

        /// AC7 and AC8 apply only to the run that performed the kill; on any other run they are
        /// recorded as not applicable rather than as a pass nobody earned.
        func testDuplicateCriteriaApplyOnlyToTheKillRun() throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            func assess(kill: Bool) -> SpikeRunAssessment {
                SpikeRunValidity.assess(
                    SpikeRunObservations(
                        plan: SpikeRunPlan(
                            arm: .imperative,
                            runIndex: 1,
                            manifestDigest: "",
                            performsKill: kill
                        ),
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
                        duplicates: SpikeDuplicateReport(
                            duplicates: [
                                .init(
                                    fileID: "blob-1",
                                    contentVersion: "v1",
                                    bytesRetransferred: 10,
                                    occurrences: 1
                                )
                            ],
                            regressedItems: ["blob-2"]
                        )
                    )
                )
            }
            XCTAssertNil(assess(kill: false).criterion("AC7")?.passed)
            XCTAssertNil(assess(kill: false).criterion("AC8")?.passed)
            XCTAssertEqual(assess(kill: true).criterion("AC7")?.passed, false)
            XCTAssertEqual(assess(kill: true).criterion("AC8")?.passed, false)
            XCTAssertTrue(assess(kill: true).criterion("AC7")?.detail.contains("blob-1") == true)
        }

        // MARK: - Helpers

        private func event(
            _ fileID: String,
            version: String,
            terminal: Bool,
            at offset: TimeInterval,
            afterRestart: Bool = false
        ) -> SpikeTransferEvent {
            SpikeTransferEvent(
                at: epoch.addingTimeInterval(offset),
                fileID: fileID,
                contentVersion: version,
                bytes: 4_096,
                reachedTerminal: terminal,
                afterRestart: afterRestart
            )
        }

        /// SPM puts an executable product next to the test bundle in the same build directory.
        static var probeExecutable: URL? {
            let candidate = Bundle(for: SpikeTransferLogTests.self).bundleURL
                .deletingLastPathComponent()
                .appendingPathComponent("ScrimPinLogProbe")
            return FileManager.default.isExecutableFile(atPath: candidate.path)
                ? candidate : nil
        }
    }

#endif
