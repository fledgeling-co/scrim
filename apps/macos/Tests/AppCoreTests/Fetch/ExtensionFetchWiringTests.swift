import FileProvider
import FileProviderExtension
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Acceptance 10, and the adapter's two contracts — asserted through the real principal class
/// rather than against the helpers it calls, because "on `init(domain:)`" and "returns a
/// `Progress`" are claims about *this class*.
final class ExtensionFetchWiringTests: XCTestCase {

    /// Acceptance 10 — construction removes an unlocked `fetch-…​.partial`, leaves one a live
    /// fetch holds under an exclusive `flock`, and leaves an `upload-…` file alone. All three are
    /// planted with a current modification date, because clause 12's predicate is the lock and a
    /// date threshold would get this wrong in the dangerous direction.
    func testConstructingTheExtensionSweepsOnlyUnlockedStagingFiles() throws {
        let directory = try FetchFixtures.makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = FileManager.default

        let orphan = directory.appendingPathComponent("fetch-orphan-1.partial")
        let live = directory.appendingPathComponent("fetch-live-2.partial")
        let upload = directory.appendingPathComponent("upload-3.staging")
        for url in [orphan, live, upload] {
            XCTAssertTrue(manager.createFile(atPath: url.path, contents: Data("x".utf8)))
            try manager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        let descriptor = open(live.path, O_RDONLY)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }

        _ = FileProviderExtension(
            domain: NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(FetchFixtures.domainIdentifier),
                displayName: "Scrim test"
            ),
            services: nil,
            contentFetcher: nil,
            stagingDirectory: { directory }
        )

        XCTAssertFalse(manager.fileExists(atPath: orphan.path), "the orphan survived construction")
        XCTAssertTrue(manager.fileExists(atPath: live.path), "a live fetch's file was deleted")
        XCTAssertTrue(manager.fileExists(atPath: upload.path), "SCR-0007's staging was deleted")
    }

    /// Clause 1 — `fetchContents` returns a `Progress` on every path, including the one where no
    /// account has been resolved yet. `notAuthenticated` is one of the four outcomes the system
    /// presents and stops on; a transient answer here would retry forever with nothing to show.
    func testFetchContentsWithoutAFetcherReturnsAProgressAndReportsNotAuthenticated() throws {
        let directory = try FetchFixtures.makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let subject = FileProviderExtension(
            domain: NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(FetchFixtures.domainIdentifier),
                displayName: "Scrim test"
            ),
            services: nil,
            contentFetcher: nil,
            stagingDirectory: { directory }
        )

        var reported: NSError?
        let progress = subject.fetchContents(
            for: NSFileProviderItemIdentifier("gdrive:d:myDrive:f"),
            version: nil,
            request: NSFileProviderRequest(),
            completionHandler: { _, _, error in reported = error as NSError? }
        )
        XCTAssertNotNil(progress)
        XCTAssertEqual(reported?.domain, NSFileProviderErrorDomain)
        XCTAssertEqual(reported?.code, NSFileProviderError.notAuthenticated.rawValue)
    }

    /// Clause 1, the wired path — the adapter hands the fetcher the identifier, the version and
    /// `isSystemRequest`, and returns the fetcher's own `Progress` rather than a fresh one.
    func testFetchContentsForwardsToTheContentFetcher() throws {
        let made = try FetchFixtures.makeStore()
        let staging = try FetchFixtures.makeStagingDirectory()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
            try? FileManager.default.removeItem(at: staging)
        }
        let row = FetchFixtures.row(size: 5)
        try made.store.upsertItems([row])

        let transport = ScriptedContentDownloader([.body(Data("hello".utf8), chunks: 1)])
        let fetcher = makeContentFetcher(
            store: made.store,
            transport: transport,
            stagingDirectory: staging
        )
        let subject = FileProviderExtension(
            domain: NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(FetchFixtures.domainIdentifier),
                displayName: "Scrim test"
            ),
            services: nil,
            contentFetcher: fetcher,
            stagingDirectory: { staging }
        )

        let recorder = FetchOutcomeRecorder(expectation: expectation(description: "forwarded"))
        let progress = subject.fetchContents(
            for: FetchFixtures.identifier(for: row),
            version: nil,
            request: NSFileProviderRequest(),
            completionHandler: recorder.handler
        )
        // The fetcher's progress, not a placeholder: a placeholder would already be complete.
        XCTAssertEqual(progress.totalUnitCount, 5)
        waitForExpectations(timeout: 5)

        XCTAssertNil(recorder.error, String(describing: recorder.error))
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(recorder.url)), Data("hello".utf8))
    }
}
