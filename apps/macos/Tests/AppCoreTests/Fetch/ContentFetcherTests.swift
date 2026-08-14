import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// The `ContentFetcher` suite — clause 0's seam is what makes any of this runnable, because an
/// app extension cannot be hosted under `swift test` and `temporaryDirectoryURL()` needs a
/// registered domain.
final class ContentFetcherTests: XCTestCase {
    private var made: (store: ExtensionStore, directory: URL)!
    private var staging: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        made = try FetchFixtures.makeStore()
        staging = try FetchFixtures.makeStagingDirectory()
    }

    override func tearDown() {
        made?.store.close()
        if let made { try? FileManager.default.removeItem(at: made.directory) }
        if let staging { try? FileManager.default.removeItem(at: staging) }
        made = nil
        staging = nil
        super.tearDown()
    }

    private func seed(_ row: Item) throws {
        try made.store.upsertItems([row])
    }

    private func stagedFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).sorted()
    }

    // MARK: - Acceptance 1 (automatable half)

    /// The fixture goes in, the same bytes come out of the staging file. This is the half of
    /// acceptance 1 a harness can hold; the Finder / `cat` / sandboxed-app half is device work and
    /// is parked in `FetchDeviceLaneTests`.
    func testTheStagedFileIsByteIdenticalToWhatTheTransportServed() throws {
        let fixture = Data("the quick brown fox jumps over the lazy dog".utf8)
        let row = FetchFixtures.row(size: Int64(fixture.count))
        try seed(row)

        let transport = ScriptedContentDownloader([.body(fixture, chunks: 4)])
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: transport,
            stagingDirectory: staging
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "fetch"))
        let progress = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        recorder.attach(to: progress)
        waitForExpectations(timeout: 5)

        XCTAssertNil(recorder.error, String(describing: recorder.error))
        let url = try XCTUnwrap(recorder.url)
        XCTAssertEqual(url.deletingLastPathComponent().path, staging.path)
        XCTAssertEqual(try Data(contentsOf: url), fixture)

        // Clause 4 — the request shape, asserted on what the transport was actually handed.
        let request = try XCTUnwrap(transport.requests.first)
        let components = try XCTUnwrap(
            URLComponents(url: request.url, resolvingAgainstBaseURL: false)
        )
        XCTAssertTrue(components.path.hasSuffix("/files/\(row.fileId)"), components.path)
        XCTAssertEqual(components.queryItems?.first { $0.name == "alt" }?.value, "media")
        XCTAssertEqual(
            components.queryItems?.first { $0.name == "supportsAllDrives" }?.value,
            "true"
        )
        XCTAssertEqual(request.headers["Authorization"], "Bearer test-token")
    }

    /// Clause 8 — the returned item's `contentVersion` is the value SCR-0005 derived and stored,
    /// read rather than re-derived, and `documentSize` is the staged file's length.
    func testTheReturnedItemCarriesTheRecordsContentVersionAndTheStagedLength() throws {
        let fixture = Data(repeating: 0x41, count: 37)
        let row = FetchFixtures.row(size: 37, contentVersion: "0a1b2c3d")
        try seed(row)

        let fetcher = makeContentFetcher(
            store: made.store,
            transport: ScriptedContentDownloader([.body(fixture, chunks: 2)]),
            stagingDirectory: staging
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "fetch"))
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: true,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)

        let item = try XCTUnwrap(recorder.item)
        XCTAssertEqual(item.itemVersion?.contentVersion, Data(hex: "0a1b2c3d"))
        XCTAssertEqual(item.documentSize, NSNumber(value: 37))
    }

    // MARK: - Acceptance 3

    /// `completedUnitCount` has advanced *before* the completion handler runs.
    ///
    /// **The intermediate-values assertion is the one doing the work**, and it is here because the
    /// obvious assertion is vacuous: with the byte callback deliberately disconnected, the reading
    /// taken inside the completion handler still came back as the full 4,096, because the success
    /// path sets the final count on its way out. Measured by mutation, 2026-08-15. A pie that
    /// jumps from empty to full at the end is exactly the failure this criterion exists to catch,
    /// so the test asserts on the counts KVO saw *during* the transfer.
    func testProgressAdvancesBeforeTheCompletionHandlerIsCalled() throws {
        let fixture = Data(repeating: 0x2E, count: 4_096)
        let row = FetchFixtures.row(size: 4_096)
        try seed(row)

        let transport = ScriptedContentDownloader([.body(fixture, chunks: 8)])
        let observed = ObservedCounts()
        transport.betweenChunks = { _ in Thread.sleep(forTimeInterval: 0.002) }

        let fetcher = makeContentFetcher(
            store: made.store,
            transport: transport,
            stagingDirectory: staging
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "fetch"))
        let progress = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        recorder.attach(to: progress)
        let token = progress.observe(\.completedUnitCount, options: [.new]) { _, change in
            if let value = change.newValue { observed.append(value) }
        }
        defer { token.invalidate() }

        // Clause 5 — the total is the record's Drive size, known before the first byte lands.
        XCTAssertEqual(progress.totalUnitCount, 4_096)
        XCTAssertEqual(progress.kind, .file)
        XCTAssertEqual(progress.fileOperationKind, .downloading)

        waitForExpectations(timeout: 5)

        XCTAssertGreaterThan(
            recorder.completedUnitCountAtCompletion,
            0,
            "the progress had not advanced by the time the completion handler ran"
        )
        let intermediate = observed.values.filter { $0 > 0 && $0 < 4_096 }
        XCTAssertFalse(
            intermediate.isEmpty,
            """
            KVO saw no intermediate byte counts (\(observed.values)) — the progress went straight \
            from 0 to complete, which is a pie that fills in one jump rather than one that moves.
            """
        )
    }

    /// Clause 5's `-1` window — where the record carries no Drive `size`, the total is
    /// indeterminate until the response head arrives, and is adopted from it after.
    func testAnUnknownSizeStartsIndeterminateAndAdoptsTheResponseLength() throws {
        let fixture = Data(repeating: 0x7F, count: 512)
        let row = FetchFixtures.row(size: nil)
        try seed(row)

        let fetcher = makeContentFetcher(
            store: made.store,
            transport: ScriptedContentDownloader([.body(fixture, chunks: 2)]),
            stagingDirectory: staging
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "fetch"))
        let progress = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        XCTAssertEqual(progress.totalUnitCount, -1)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(progress.totalUnitCount, 512)
    }

    // MARK: - Acceptance 5 and 8

    /// Clause 6 — cancelling the `Progress` cancels the transfer, removes the partial file, and
    /// completes with `NSUserCancelledError`.
    func testCancellingTheProgressCancelsTheTransferAndRemovesThePartialFile() throws {
        let row = FetchFixtures.row(size: 1_000_000)
        try seed(row)

        let transport = ScriptedContentDownloader([.stall])
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: transport,
            stagingDirectory: staging
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "cancel"))
        let progress = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        // The staging file exists while the fetch is live — otherwise "the partial file is
        // removed" below would pass on a fetch that never created one.
        XCTAssertEqual(stagedFiles().count, 1, "no staging file was created to begin with")

        progress.cancel()
        waitForExpectations(timeout: 5)

        let error = try XCTUnwrap(recorder.error)
        XCTAssertEqual(error.domain, NSCocoaErrorDomain)
        XCTAssertEqual(error.code, NSUserCancelledError)
        XCTAssertNil(recorder.url)
        XCTAssertTrue(stagedFiles().isEmpty, "the partial file survived cancellation")
    }

    /// Acceptance 8 — the completion handler is called exactly once, including under a
    /// double-cancel race.
    func testTheCompletionHandlerIsCalledExactlyOnceUnderADoubleCancel() throws {
        let row = FetchFixtures.row(size: 1_000_000)
        try seed(row)

        let fetcher = makeContentFetcher(
            store: made.store,
            transport: ScriptedContentDownloader([.stall]),
            stagingDirectory: staging
        )
        let completion = expectation(description: "cancel")
        let recorder = FetchOutcomeRecorder(expectation: completion)
        let progress = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )

        let group = DispatchGroup()
        for _ in 0..<8 {
            group.enter()
            DispatchQueue.global().async {
                progress.cancel()
                group.leave()
            }
        }
        group.wait()
        wait(for: [completion], timeout: 5)
        // Give any second caller a chance to arrive before counting.
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(recorder.callCount, 1)
    }

    /// …and exactly once on the error paths too.
    func testTheCompletionHandlerIsCalledExactlyOnceOnAnErrorRow() throws {
        let row = FetchFixtures.row()
        try seed(row)

        let fetcher = makeContentFetcher(
            store: made.store,
            transport: ScriptedContentDownloader([.status(404, body: Data())]),
            stagingDirectory: staging
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "404"))
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)
        Thread.sleep(forTimeInterval: 0.2)

        XCTAssertEqual(recorder.callCount, 1)
        let error = try XCTUnwrap(recorder.error)
        XCTAssertEqual(error.domain, NSFileProviderErrorDomain)
        XCTAssertEqual(error.code, NSFileProviderError.noSuchItem.rawValue)
        // Clause 11 — the non-success path deletes its own staging file before completing.
        XCTAssertTrue(stagedFiles().isEmpty)
    }

    // MARK: - Acceptance 9

    /// Only assertable through the seam: on a device the system passes `requestedVersion == nil`
    /// (L334), so this row is unreachable there.
    func testANonNilRequestedVersionThatDisagreesFailsWithTheVersionMismatchRow() throws {
        let row = FetchFixtures.row(contentVersion: "aabbccdd")
        try seed(row)

        let transport = ScriptedContentDownloader([.body(Data("x".utf8), chunks: 1)])
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: transport,
            stagingDirectory: staging
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "version"))
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: NSFileProviderItemVersion(
                contentVersion: Data(hex: "99887766")!,
                metadataVersion: Data(hex: "11223344")!
            ),
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)

        let error = try XCTUnwrap(recorder.error)
        XCTAssertEqual(error.domain, NSCocoaErrorDomain)
        XCTAssertEqual(error.code, NSXPCConnectionReplyInvalid)
        XCTAssertNil(recorder.item, "no item may be returned on a version mismatch")
        XCTAssertTrue(stagedFiles().isEmpty, "no staged file may be left behind")
        XCTAssertTrue(transport.requests.isEmpty, "no bytes may be requested on a mismatch")
    }

    /// The matching case still fetches — otherwise the assertion above would pass on an
    /// implementation that refused every non-nil version.
    func testAMatchingRequestedVersionFetchesNormally() throws {
        let row = FetchFixtures.row(size: 1, contentVersion: "aabbccdd")
        try seed(row)

        let fetcher = makeContentFetcher(
            store: made.store,
            transport: ScriptedContentDownloader([.body(Data("x".utf8), chunks: 1)]),
            stagingDirectory: staging
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "version ok"))
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: NSFileProviderItemVersion(
                contentVersion: Data(hex: "aabbccdd")!,
                metadataVersion: Data(hex: "11223344")!
            ),
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)
        XCTAssertNil(recorder.error, String(describing: recorder.error))
    }

    // MARK: - Acceptance 11

    func testConcurrentFetchesForDistinctItemsCompleteIndependently() throws {
        let rows = (0..<8).map { index in
            FetchFixtures.row(
                fileId: "file-\(index)",
                name: "f\(index).bin",
                size: Int64(index + 1)
            )
        }
        try made.store.upsertItems(rows)

        var recorders: [FetchOutcomeRecorder] = []
        var expectations: [XCTestExpectation] = []
        for (index, row) in rows.enumerated() {
            let body = Data(repeating: UInt8(0x30 + index), count: index + 1)
            let perItemFetcher = makeContentFetcher(
                store: made.store,
                transport: ScriptedContentDownloader([.body(body, chunks: 1)]),
                stagingDirectory: staging
            )
            let done = expectation(description: "fetch \(index)")
            let recorder = FetchOutcomeRecorder(expectation: done)
            expectations.append(done)
            recorders.append(recorder)
            DispatchQueue.global().async {
                _ = perItemFetcher.fetch(
                    itemIdentifier: FetchFixtures.identifier(for: row),
                    requestedVersion: nil,
                    isSystemRequest: false,
                    completionHandler: recorder.handler
                )
            }
        }
        wait(for: expectations, timeout: 20)

        var seenPaths = Set<String>()
        for (index, recorder) in recorders.enumerated() {
            XCTAssertNil(recorder.error, "fetch \(index): \(String(describing: recorder.error))")
            let url = try XCTUnwrap(recorder.url, "fetch \(index) produced no file")
            XCTAssertTrue(
                seenPaths.insert(url.path).inserted,
                "two concurrent fetches staged to the same filename"
            )
            XCTAssertEqual(
                try Data(contentsOf: url),
                Data(repeating: UInt8(0x30 + index), count: index + 1)
            )
        }
    }

    // MARK: - Acceptance 12

    func testAWorkspaceNativeItemReachesTheSeamAndRequestsNoBytes() throws {
        let row = FetchFixtures.row(
            fileId: "doc-1",
            name: "Quarterly plan",
            mimeType: "application/vnd.google-apps.document",
            size: nil,
            isWorkspaceDoc: true
        )
        try seed(row)

        let transport = ScriptedContentDownloader([.body(Data("nope".utf8), chunks: 1)])
        let provider = RecordingWorkspaceProvider()
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: transport,
            stagingDirectory: staging,
            workspaceProvider: provider
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "workspace"))
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)

        XCTAssertEqual(provider.reachedFileIds, ["doc-1"])
        XCTAssertTrue(
            transport.requests.isEmpty,
            "a Workspace-native item issued an alt=media request"
        )
        let error = try XCTUnwrap(recorder.error)
        XCTAssertEqual(error.domain, NSCocoaErrorDomain)
        XCTAssertEqual(error.code, NSFileReadNoPermissionError)
    }

    // MARK: - Acceptance 13

    func testOnlyServerUnreachableAndNotAuthenticatedPostToTheRecoveryNotifier() throws {
        let cases: [(name: String, outcome: ScriptedContentDownloader.Outcome, expected: Int)] = [
            (
                "offline",
                .transport(
                    NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
                ),
                1
            ),
            ("401 twice", .status(401, body: Data()), 1),
            ("404", .status(404, body: Data()), 0),
            (
                "403 permission",
                .status(
                    403,
                    body: FetchFixtures.driveErrorBody(reason: "insufficientFilePermissions")
                ),
                0
            ),
            ("500", .status(500, body: Data()), 0),
            ("success", .body(Data("ok".utf8), chunks: 1), 0),
        ]

        for testCase in cases {
            let row = FetchFixtures.row(fileId: "recovery-\(testCase.name.hashValue)", size: 2)
            try seed(row)
            let notifier = InMemoryFetchRecoveryNotifier()
            let fetcher = makeContentFetcher(
                store: made.store,
                transport: ScriptedContentDownloader([testCase.outcome, testCase.outcome]),
                stagingDirectory: staging,
                recoveryNotifier: notifier,
                tuning: ContentFetcher.Tuning(maximumRetries: 0, retryBudget: 0, retryDelays: [])
            )
            let recorder = FetchOutcomeRecorder(
                expectation: expectation(description: testCase.name)
            )
            _ = fetcher.fetch(
                itemIdentifier: FetchFixtures.identifier(for: row),
                requestedVersion: nil,
                isSystemRequest: false,
                completionHandler: recorder.handler
            )
            waitForExpectations(timeout: 5)

            XCTAssertEqual(
                notifier.entries.count,
                testCase.expected,
                "\(testCase.name) posted \(notifier.entries.count) recovery entries"
            )
            if testCase.expected == 1 {
                let entry = try XCTUnwrap(notifier.entries.first)
                XCTAssertTrue(entry.classification.needsRecoverySignal)
                XCTAssertTrue(entry.itemIdentifier.contains(row.fileId))
            }
        }
    }

    // MARK: - Clause 3

    func testAThrowingStagingDirectoryFailsTheFetchWithThatErrorAndNeverNoSuchItem() throws {
        let row = FetchFixtures.row()
        try seed(row)
        let thrown = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteVolumeReadOnlyError,
            userInfo: [NSLocalizedDescriptionKey: "read-only"]
        )
        let transport = ScriptedContentDownloader([.body(Data("x".utf8), chunks: 1)])
        let fetcher = ContentFetcher(
            domainId: FetchFixtures.domainId,
            domainIdentifier: FetchFixtures.domainIdentifier,
            store: made.store,
            transport: transport,
            accessToken: { _ in "test-token" },
            stagingDirectory: { throw thrown },
            log: FetchLog(sink: CapturingLogSink())
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "staging"))
        let progress = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)

        XCTAssertNotNil(progress)
        let error = try XCTUnwrap(recorder.error)
        XCTAssertEqual(error, thrown, "the thrown error was not returned unchanged")
        XCTAssertNotEqual(error.domain, NSFileProviderErrorDomain)
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertTrue(stagedFiles().isEmpty, "the fetch fell back to another directory")
    }

    // MARK: - Clause 14

    /// At most two retries, inside a ten-second budget. The clock steps by hand so the budget is
    /// reached without waiting for it.
    func testTransientFailuresRetryAtMostTwiceInsideTheBudget() throws {
        let row = FetchFixtures.row()
        try seed(row)
        let sleeper = RecordingFetchSleeper()
        let transport = ScriptedContentDownloader([.status(503, body: Data())])
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: transport,
            stagingDirectory: staging,
            sleeper: sleeper
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "retries"))
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)

        XCTAssertEqual(transport.requests.count, 3, "one attempt plus at most two retries")
        XCTAssertEqual(sleeper.slept, [0.5, 1.5])
        XCTAssertEqual(recorder.error?.code, NSXPCConnectionReplyInvalid)
    }

    /// A budget already spent takes no retry at all — the system expects a prompt completion after
    /// it interrupts a stalled fetch (L405–411).
    func testAnExhaustedBudgetTakesNoRetry() throws {
        let row = FetchFixtures.row()
        try seed(row)
        let clock = SteppingClock()
        clock.stepPerRead = 60
        let transport = ScriptedContentDownloader([.status(503, body: Data())])
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: transport,
            stagingDirectory: staging,
            clock: clock
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "no retry"))
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)
        XCTAssertEqual(transport.requests.count, 1)
    }

    /// Clause 9's 401 row reads "after a refresh attempt fails": the first 401 buys exactly one
    /// forced refresh, and only a second one reports `notAuthenticated`.
    func testA401RefreshesOnceAndThenReportsNotAuthenticated() throws {
        let row = FetchFixtures.row()
        try seed(row)
        let refreshFlags = RefreshFlagRecorder()
        let transport = ScriptedContentDownloader([.status(401, body: Data())])
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: transport,
            stagingDirectory: staging,
            accessToken: { forcing in
                refreshFlags.append(forcing)
                return forcing ? "refreshed" : "stale"
            }
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "401"))
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)

        XCTAssertEqual(refreshFlags.values, [false, true])
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(transport.requests.last?.headers["Authorization"], "Bearer refreshed")
        XCTAssertEqual(recorder.error?.domain, NSFileProviderErrorDomain)
        XCTAssertEqual(
            recorder.error?.code,
            NSFileProviderError.notAuthenticated.rawValue
        )
    }

    // MARK: - Clause 16

    func testALengthMismatchIsTransientAndLeavesNoStagedFile() throws {
        let row = FetchFixtures.row(size: 999)
        try seed(row)
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: ScriptedContentDownloader([.body(Data("short".utf8), chunks: 1)]),
            stagingDirectory: staging,
            tuning: ContentFetcher.Tuning(maximumRetries: 0, retryBudget: 0, retryDelays: [])
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "length"))
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)

        XCTAssertEqual(recorder.error?.domain, NSCocoaErrorDomain)
        XCTAssertEqual(recorder.error?.code, NSXPCConnectionReplyInvalid)
        XCTAssertTrue(stagedFiles().isEmpty)
    }

    // MARK: - A record nobody has enumerated

    /// Deliberately **not** `noSuchItem`: SCR-0005's delta removes an item from the domain before
    /// a fetch is issued, so a missing row means the delta has not caught up — and answering
    /// `noSuchItem` on that race deletes the local copy of a file that still exists.
    func testAnUnknownIdentifierIsTransientRatherThanNoSuchItem() throws {
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: ScriptedContentDownloader([.body(Data(), chunks: 1)]),
            stagingDirectory: staging
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "unknown"))
        _ = fetcher.fetch(
            itemIdentifier: NSFileProviderItemIdentifier(
                "gdrive:\(FetchFixtures.domainIdentifier):myDrive:never-enumerated"
            ),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)

        XCTAssertEqual(recorder.error?.domain, NSCocoaErrorDomain)
        XCTAssertEqual(recorder.error?.code, NSXPCConnectionReplyInvalid)
    }

    // MARK: - SCR-0012's count

    /// The scalar SCR-0012's thumbnail scheduler reads. Shipped ahead of its consumer because a
    /// count that does not exist is a scheduler that never yields.
    func testTheInteractiveFetchCountRisesForAUserFetchAndNotForASystemOne() throws {
        let row = FetchFixtures.row(size: 1_000_000)
        try seed(row)
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: ScriptedContentDownloader([.stall]),
            stagingDirectory: staging
        )
        XCTAssertEqual(fetcher.interactiveFetchesInFlight, 0)

        let systemDone = expectation(description: "system")
        let systemRecorder = FetchOutcomeRecorder(expectation: systemDone)
        let systemProgress = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: true,
            completionHandler: systemRecorder.handler
        )
        XCTAssertEqual(
            fetcher.interactiveFetchesInFlight,
            0,
            "a system request must not count as interactive"
        )

        let userDone = expectation(description: "user")
        let userRecorder = FetchOutcomeRecorder(expectation: userDone)
        let userProgress = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: userRecorder.handler
        )
        XCTAssertEqual(fetcher.interactiveFetchesInFlight, 1)

        userProgress.cancel()
        systemProgress.cancel()
        wait(for: [userDone, systemDone], timeout: 5)
        XCTAssertEqual(fetcher.interactiveFetchesInFlight, 0)
    }

    // MARK: - Clause 17

    /// The rule is structural. `FetchLogRecord` has exactly three fields, so a call site that
    /// wanted to log a URL, a header or a body has nowhere to put it.
    func testTheLogRecordCarriesExactlyFileIdBytesAndClassification() {
        let record = FetchLogRecord(fileId: "f", byteCount: 3, classification: .transient)
        let labels = Mirror(reflecting: record).children.compactMap(\.label).sorted()
        XCTAssertEqual(labels, ["byteCount", "classification", "fileId"])
    }

    func testTheFetchPathLogsTheOutcomeAndNothingElse() throws {
        let row = FetchFixtures.row(size: 2)
        try seed(row)
        let sink = CapturingLogSink()
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: ScriptedContentDownloader([.body(Data("ok".utf8), chunks: 1)]),
            stagingDirectory: staging,
            sink: sink,
            accessToken: { _ in "ya29.super-secret-access-token" }
        )
        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "log"))
        _ = fetcher.fetch(
            itemIdentifier: FetchFixtures.identifier(for: row),
            requestedVersion: nil,
            isSystemRequest: false,
            completionHandler: recorder.handler
        )
        waitForExpectations(timeout: 5)

        XCTAssertTrue(sink.joined.contains("fileId=\(row.fileId)"), sink.joined)
        XCTAssertTrue(sink.joined.contains("bytes=2"), sink.joined)
        XCTAssertFalse(sink.joined.contains("ya29."), sink.joined)
        XCTAssertFalse(sink.joined.contains("googleapis.com"), sink.joined)
    }
}

/// KVO's callback can arrive on any thread.
final class ObservedCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int64] = []
    func append(_ value: Int64) { lock.withLock { storage.append(value) } }
    var values: [Int64] { lock.withLock { storage } }
}

final class RefreshFlagRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Bool] = []
    func append(_ value: Bool) { lock.withLock { storage.append(value) } }
    var values: [Bool] { lock.withLock { storage } }
}
