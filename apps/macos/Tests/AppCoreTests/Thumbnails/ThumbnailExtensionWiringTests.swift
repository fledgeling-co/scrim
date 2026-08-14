import FileProvider
import FileProviderExtension
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// R1 and AC3 — asserted **through the real principal class**, because "the extension declares the
/// conformance" and "changing only the size produces no new request" are claims about that class.
final class ThumbnailExtensionWiringTests: XCTestCase {

    private func makeExtension(_ service: ThumbnailService?) throws -> FileProviderExtension {
        // A scratch staging directory, not the shared temp root: the principal class sweeps whatever
        // it is handed on construction, and pointing it at `FileManager.temporaryDirectory` makes
        // every construction walk the machine's whole temp tree.
        let staging = try ThumbnailFixtures.makeCacheDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: staging) }
        return FileProviderExtension(
            domain: NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(ThumbnailFixtures.domainIdentifier),
                displayName: "Scrim test"
            ),
            services: nil,
            thumbnails: service,
            stagingDirectory: { staging }
        )
    }

    /// R1 — the conformance exists and is **not** `@available`-gated: the availability macro is
    /// `macos(11.0)`, below the 14.0 deployment target.
    func testThePrincipalClassConformsToThumbnailingWithNoAvailabilityGate() throws {
        let subject: Any = try makeExtension(nil)
        XCTAssertTrue(
            subject is NSFileProviderThumbnailing,
            "the principal class no longer conforms to NSFileProviderThumbnailing"
        )
    }

    /// **AC3 — changing only `requestedSize` produces no new request at all.**
    ///
    /// It is a cache hit, because the size is neither a key component (R7) nor a URL parameter
    /// (R3a). An earlier form of this criterion asserted a *second* request whose URL was
    /// byte-identical to the first — two requests for the same bytes, which would have enforced a
    /// cache that fragments on a value Finder chooses and we cannot influence.
    func testChangingOnlyTheRequestedSizeProducesNoNewRequest() throws {
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "item",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ]
        )
        defer { h.tearDown() }
        let subject = try makeExtension(h.service)
        let identifier = NSFileProviderItemIdentifier(ThumbnailFixtures.identifier("item"))

        for size in [CGSize(width: 32, height: 32), CGSize(width: 512, height: 512)] {
            let done = expectation(description: "batch at \(size.width)")
            var image: Data?
            _ = subject.fetchThumbnails(
                for: [identifier],
                requestedSize: size,
                perThumbnailCompletionHandler: { _, data, _ in image = data },
                completionHandler: { _ in done.fulfill() }
            )
            wait(for: [done], timeout: 10)
            XCTAssertEqual(image, ThumbnailFixtures.pngBytes, "no preview at \(size.width)pt")
        }

        XCTAssertEqual(
            h.transport.requestCount,
            1,
            "a different requestedSize produced a second request for identical bytes"
        )
    }

    /// With no account resolvable there is no credential to fetch a link with, so the batch reports
    /// `notAuthenticated` rather than an empty success — an empty success would be a claim about the
    /// user's files, and a wrong one.
    func testAnUnassembledExtensionReportsNotAuthenticated() throws {
        let subject = try makeExtension(nil)
        let done = expectation(description: "completion")
        var reported: Error?
        let progress = subject.fetchThumbnails(
            for: [NSFileProviderItemIdentifier(ThumbnailFixtures.identifier("x"))],
            requestedSize: CGSize(width: 64, height: 64),
            perThumbnailCompletionHandler: { _, _, _ in XCTFail("a per-item handler ran") },
            completionHandler: { error in
                reported = error
                done.fulfill()
            }
        )
        wait(for: [done], timeout: 5)
        XCTAssertEqual((reported as NSError?)?.domain, NSFileProviderErrorDomain)
        XCTAssertEqual(progress.totalUnitCount, 1)
        XCTAssertEqual(progress.completedUnitCount, 0)
    }
}
