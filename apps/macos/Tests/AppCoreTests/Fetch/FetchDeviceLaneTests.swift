import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// The criteria that cannot run in this harness, kept present and skipped with their reason
/// named rather than deleted — and the one measurement that can run here but is too expensive for
/// the default gate.
///
/// `docs/TESTING.md` declares XCTest over SPM `AppCore` for `apps/macos`; it hosts neither Finder,
/// nor `cat` against a registered domain, nor a sandboxed third-party app, nor the extension
/// process itself.
final class FetchDeviceLaneTests: XCTestCase {

    /// Acceptance 1's device half.
    func testOpeningACloudOnlyFileFromFinderCatAndASandboxedApp() throws {
        throw XCTSkip(
            """
            Acceptance 1, device-gated. Needs a registered domain, a signed build with the File \
            Provider testing-mode entitlement and a real Google account: open a cloud-only file \
            from Finder, from `cat`, and from a sandboxed app; each must block until the download \
            completes and then return bytes byte-identical to the Drive blob, recorded in the \
            device-test log with the file id and a `shasum` of both sides. The blocking itself is \
            the kernel's dataless pause (WWDC21 10182), not code this feature writes. The \
            automatable half runs in ContentFetcherTests \
            (testTheStagedFileIsByteIdenticalToWhatTheTransportServed).
            """
        )
    }

    /// Acceptance 4 — the footprint is flat in file size.
    ///
    /// **The property under test is the shape, not the number.** Both bounds in the criterion are
    /// declared starting values: `claude-local.md` §6.3 carries `<CONFLICTING_EVIDENCE>` for any
    /// macOS File Provider memory ceiling and `<MISSING_DATA>` for throughput, so 64 MB and ±10%
    /// are to be retuned on first measurement. What is pinned is that streaming 5 GB and
    /// streaming 10 GB cost the same resident memory.
    ///
    /// It measures the harness process hosting `ContentFetcher`. Footprinting the real extension
    /// process is device-only and is not claimed here.
    func testStreamingAMultiGigabyteBodyKeepsResidentMemoryFlat() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SCRIM_FETCH_MEMORY"] == "1",
            """
            Acceptance 4 writes a 5 GB and then a 10 GB body to disk and needs ~16 GB free. Opt in \
            with SCRIM_FETCH_MEMORY=1 swift test --filter FetchDeviceLaneTests and record the \
            printed figures in plan-SCR-0006's checklist. Skipped, not deleted: the criterion is \
            real and only the disk is missing.
            """
        )

        let fiveGB = try measureFootprint(bytes: 5 * 1_024 * 1_024 * 1_024)
        let tenGB = try measureFootprint(bytes: 10 * 1_024 * 1_024 * 1_024)
        print("AC4 held: 5 GB \(fiveGB) B, 10 GB \(tenGB) B")

        let ceiling: Int64 = 64 * 1_024 * 1_024
        XCTAssertLessThanOrEqual(fiveGB, ceiling, "5 GB transfer held \(fiveGB) B over baseline")
        XCTAssertLessThanOrEqual(tenGB, ceiling, "10 GB transfer held \(tenGB) B over baseline")
        let ratio = Double(tenGB) / Double(max(fiveGB, 1))
        XCTAssertLessThanOrEqual(
            abs(ratio - 1),
            0.10,
            """
            the footprint moved \(String(format: "%.2f", ratio))× when the file doubled, so it is \
            a function of file size — which is the buffering clause 4 forbids.
            """
        )
    }

    private func measureFootprint(bytes: Int64) throws -> Int64 {
        let made = try FetchFixtures.makeStore()
        let staging = try FetchFixtures.makeStagingDirectory()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
            try? FileManager.default.removeItem(at: staging)
        }
        let row = FetchFixtures.row(fileId: "big-\(bytes)", size: bytes)
        try made.store.upsertItems([row])

        let transport = ScriptedContentDownloader([
            .synthesised(totalBytes: bytes, chunkBytes: 1_024 * 1_024)
        ])
        let peak = Peak()
        transport.betweenChunks = { _ in peak.observe(MemoryFootprint.residentBytes()) }

        let fetcher = makeContentFetcher(
            store: made.store,
            transport: transport,
            stagingDirectory: staging
        )
        let done = expectation(description: "big fetch")
        let recorder = FetchOutcomeRecorder(expectation: done)
        let baseline = MemoryFootprint.residentBytes()
        peak.observe(baseline)
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        wait(for: [done], timeout: 3_600)
        XCTAssertNil(recorder.error, String(describing: recorder.error))
        return max(0, peak.value - baseline)
    }

    /// Acceptance 11's device half.
    func testConcurrentFetchesRunAtTheConfiguredPipelineDepth() throws {
        throw XCTSkip(
            """
            Acceptance 11's "run at the configured pipeline depth" clause is device-gated: \
            NSExtensionFileProviderDownloadPipelineDepth is read by the system when it hosts the \
            extension, and nothing in this harness hosts one. The plist value is asserted in \
            FetchSourceScanTests and the independence half in ContentFetcherTests \
            (testConcurrentFetchesForDistinctItemsCompleteIndependently).
            """
        )
    }

    /// Clause 12's real trigger.
    func testTheSweepRunsWhenTheSystemConstructsTheExtension() throws {
        throw XCTSkip(
            """
            init(domain:) resolves the staging directory through \
            NSFileProviderManager.temporaryDirectoryURL(), which needs a registered domain. The \
            sweep's behaviour is asserted directly in StagingTests; that it is wired to \
            construction is device work.
            """
        )
    }

    final class Peak: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: Int64 = 0
        func observe(_ sample: Int64) { lock.withLock { storage = max(storage, sample) } }
        var value: Int64 { lock.withLock { storage } }
    }
}
