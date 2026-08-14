import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Clause 9 — the `WorkspaceContentProviding` implementation SCR-0006 reserved, and the three
/// properties that keep Finder from drawing a download it will never finish.
final class WorkspaceStubProviderTests: XCTestCase {
    /// The acceptance criterion, all three halves.
    ///
    /// The old form of it asserted the method "returns no `Progress` object", which the
    /// non-nullable signature makes impossible — so a correct implementation failed the criterion
    /// and no implementation could pass it.
    func testFetchStagesTheStubWithNoNetworkAndFinishesBeforeItReturns() throws {
        let staging = try WorkspaceFixtures.makeDirectory("staging")
        let row = WorkspaceFixtures.row()
        let provider = WorkspaceStubProvider(canExport: { _ in true })

        // Captured *inside* the handler and read at the point the method returns. A recorder that
        // only checked "the handler ran eventually" would pass on an implementation that called
        // it from a background queue a second later — which is the shape that draws the pie.
        var handlerRanBeforeReturn = false
        var stagedURL: URL?
        var stagedItem: NSFileProviderItem?
        var reportedError: Error?

        let progress = provider.fetchWorkspaceContents(
            WorkspaceContentRequest(
                itemIdentifier: WorkspaceFixtures.identifier(for: row),
                domainIdentifier: WorkspaceFixtures.domainIdentifier,
                row: row,
                stagingDirectory: staging
            ),
            completionHandler: { url, item, error in
                handlerRanBeforeReturn = true
                stagedURL = url
                stagedItem = item
                reportedError = error
            }
        )

        XCTAssertTrue(
            handlerRanBeforeReturn,
            """
            the completion handler must already have run when `fetchWorkspaceContents` returns — \
            that, and the finished progress, is what suppresses Finder's download pie.
            """
        )
        XCTAssertNil(reportedError)

        // **`isFinished`, never the equality.** Measured on this machine, Swift 6.3.x,
        // 2026-08-15: `Progress(totalUnitCount: 0)` reports `isFinished == false` and
        // `fractionCompleted == 0.0`, so a 0/0 progress satisfies
        // `totalUnitCount == completedUnitCount` while being an unfinished, 0% progress — the
        // exact object a progress-reading UI would draw a pie from.
        XCTAssertTrue(progress.isFinished)
        XCTAssertEqual(progress.fractionCompleted, 1.0)
        XCTAssertEqual(progress.totalUnitCount, 1)

        let url = try XCTUnwrap(stagedURL)
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(
            bytes,
            WorkspaceStub.bytes(url: row.webViewLink!, documentId: row.fileId)
        )
        XCTAssertTrue(
            StagingLocation.isStagingFilename(url.lastPathComponent),
            "the stub stages through SCR-0006's naming so its sweeper covers our file too"
        )
        XCTAssertEqual(stagedItem?.documentSize??.int64Value, Int64(bytes.count))
        XCTAssertEqual(
            ((stagedItem?.userInfo ?? nil)?[WorkspaceItemShape.canExportKey] as? NSNumber)?.boolValue,
            true
        )
    }

    /// The structural half of "zero outbound HTTP requests": the type holds no transport, no token
    /// provider and no Drive client, so there is nothing it *could* call. Asserting a recorded
    /// request count of zero would pass on an implementation that made a request and dropped the
    /// answer.
    func testTheProviderIsConstructedWithNothingThatCouldReachTheNetwork() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/AppCore/Workspace/WorkspaceStubProvider.swift"),
            encoding: .utf8
        )
        let code = FetchSourceScanTests.code(in: source)
        for needle in [
            "URLSession", "ContentDownloading", "DriveListing", "DriveClient", "HTTPPerforming",
            "accessToken",
        ] {
            XCTAssertFalse(
                code.contains(needle),
                "\(needle) on the stub path — clause 9 issues no network request at all"
            )
        }
        // Positive control on the scan: it read a real file with real code in it.
        XCTAssertTrue(code.contains("WorkspaceStubProvider"))
        XCTAssertTrue(code.contains("StagingLocation.create"))
    }

    /// `ContentFetcher` routes a Workspace row here **before** a byte is requested, and the
    /// shipped default is now this provider rather than SCR-0006's refusing placeholder.
    func testTheFetcherRoutesAWorkspaceRowToTheStubProviderByDefault() throws {
        let (store, _) = try WorkspaceFixtures.makeStore()
        defer { store.close() }
        let staging = try WorkspaceFixtures.makeDirectory("fetcher")
        let row = WorkspaceFixtures.row()
        try store.upsertItems([row])

        let transport = ScriptedExportDownloader(.body(totalBytes: 4, chunkBytes: 4))
        let fetcher = ContentFetcher(
            domainId: WorkspaceFixtures.domainId,
            domainIdentifier: WorkspaceFixtures.domainIdentifier,
            store: store,
            transport: transport,
            accessToken: { _ in "token" },
            stagingDirectory: { staging },
            log: FetchLog(sink: CapturingLogSink())
        )

        let finished = expectation(description: "workspace fetch")
        var stagedURL: URL?
        var reportedError: Error?
        let progress = fetcher.fetch(
            itemIdentifier: WorkspaceFixtures.identifier(for: row),
            requestedVersion: NSFileProviderItemVersion?.none,
            isSystemRequest: false,
            completionHandler: { url, _, error in
                stagedURL = url
                reportedError = error
                finished.fulfill()
            }
        )
        wait(for: [finished], timeout: 2)

        XCTAssertNil(reportedError)
        XCTAssertTrue(progress.isFinished)
        XCTAssertEqual(
            transport.requests.count,
            0,
            "a Workspace-native item must issue no alt=media request at all"
        )
        XCTAssertNotNil(stagedURL)
    }

    /// Clause 3 makes `url` required, so a row with no `webViewLink` has no honest stub. The
    /// answer is one of the four outcomes the system presents and **stops** on — the transient
    /// class would put the item into a silent retry loop no enumeration can end — and the message
    /// names the actual state rather than telling the user to open a link we do not have.
    func testARowWithNoWebViewLinkFailsPermanentlyAndSaysWhy() throws {
        let staging = try WorkspaceFixtures.makeDirectory("nolink")
        let row = WorkspaceFixtures.row(webViewLink: nil)

        var reportedError: NSError?
        let progress = WorkspaceStubProvider().fetchWorkspaceContents(
            WorkspaceContentRequest(
                itemIdentifier: WorkspaceFixtures.identifier(for: row),
                domainIdentifier: WorkspaceFixtures.domainIdentifier,
                row: row,
                stagingDirectory: staging
            ),
            completionHandler: { _, _, error in reportedError = error as NSError? }
        )

        XCTAssertTrue(progress.isFinished)
        let error = try XCTUnwrap(reportedError)
        XCTAssertEqual(error.domain, NSCocoaErrorDomain)
        XCTAssertEqual(error.code, NSFileReadNoPermissionError)
        XCTAssertTrue(error.localizedDescription.contains("still in your Drive"))
        // And it staged nothing — a half-written stub would be worse than none.
        let staged = try FileManager.default.contentsOfDirectory(atPath: staging.path)
        XCTAssertEqual(staged, [])
    }
}
