import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC4, AC4b and **AC4c** — R6's failure handling, and the bound that is a hard cap rather than a
/// per-class one.
final class ThumbnailRetryBoundTests: XCTestCase {

    private func harness(
        link: String = ThumbnailFixtures.allowedLink,
        responses: [ScriptedThumbnailResponse],
        secondLink: String? = nil,
        secondResponses: [ScriptedThumbnailResponse] = []
    ) throws -> ThumbnailHarness {
        let transport = ScriptedThumbnailTransport()
        var scripted: [String: [ScriptedThumbnailResponse]] = [link: responses]
        if let secondLink { scripted[secondLink] = secondResponses }
        transport.responses = scripted
        return try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "item",
                    thumbnailLink: link,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ],
            transport: transport
        )
    }

    /// AC4 — a 403 buys exactly one `files.get` refresh and one retry; a second 403 ends the item
    /// with an error and issues **no third request**.
    func testTwoForbiddenResponsesCostTwoGetsAndOneFilesGet() throws {
        let refreshed = "https://lh3.googleusercontent.com/d/refreshed=s220"
        let h = try harness(
            responses: [.status(403), .status(403)],
            secondLink: refreshed,
            secondResponses: [.status(403)]
        )
        defer { h.tearDown() }
        h.drive.answers = [
            DriveThumbnailMetadata(
                thumbnailLink: refreshed,
                thumbnailVersion: "2",
                hasThumbnail: true
            )
        ]

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])

        XCTAssertEqual(h.transport.requestCount, 2, "a third image GET was issued")
        XCTAssertEqual(h.drive.requestCount, 1, "the metadata refresh did not happen exactly once")
        XCTAssertEqual(result.itemsWithErrors.count, 1, "R16 — a transient failure is an NSError")
    }

    /// AC4b — a 401 buys exactly one **token** refresh and one retry of the same URL, and issues
    /// **zero** `files.get`. The credential is stale, not the link.
    func testAnUnauthorizedResponseRefreshesTheTokenAndMakesNoFilesGet() throws {
        let h = try harness(responses: [.status(401), .image()])
        defer { h.tearDown() }

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])

        XCTAssertEqual(h.transport.requestCount, 2)
        XCTAssertEqual(h.drive.requestCount, 0, "a 401 issued a files.get")
        XCTAssertEqual(h.tokens.forcedRefreshCount, 1, "the token was not force-refreshed exactly once")
        XCTAssertEqual(result.itemsWithImages.count, 1)
        // The retry carried the refreshed credential, not the stale one.
        XCTAssertEqual(
            h.transport.bearerTokens,
            ["Bearer token-1", "Bearer token-2"]
        )
        XCTAssertEqual(
            h.transport.requestedURLs,
            [ThumbnailFixtures.allowedLink, ThumbnailFixtures.allowedLink],
            "the retry did not use the same URL"
        )
    }

    /// **AC4c — the sequence that separates a hard cap from a per-class one.**
    ///
    /// A 401 followed by a 403 on the retry ends the item: at most **two** image GETs and at most
    /// **one** `files.get`. AC4 and AC4b are each satisfied by a per-class counter, which permits
    /// GET(401) → refresh → GET(403) → `files.get` → GET — three GETs against a cap of two — so
    /// only this mixed sequence tests the rule R6 actually states.
    ///
    /// The cap is tested *before* the metadata refresh is spent, so this issues **zero**
    /// `files.get` rather than one bought for a retry that cannot happen.
    func testAnUnauthorizedThenForbiddenSequenceStopsAtTwoGets() throws {
        let h = try harness(responses: [.status(401), .status(403), .image()])
        defer { h.tearDown() }
        h.drive.answers = [
            DriveThumbnailMetadata(
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "2",
                hasThumbnail: true
            )
        ]

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])

        XCTAssertEqual(
            h.transport.requestCount,
            h.configuration.maximumImageRequestsPerItem,
            "a per-class counter let a third image GET through"
        )
        XCTAssertLessThanOrEqual(h.drive.requestCount, h.configuration.maximumMetadataRequestsPerItem)
        XCTAssertEqual(
            h.drive.requestCount,
            0,
            "a files.get was spent on a retry the cap had already forbidden"
        )
        XCTAssertEqual(result.itemsWithErrors.count, 1)
    }

    /// The cold-row path already spends the one `files.get`, so a later 403 cannot buy a second.
    func testAColdRowAndThenAForbiddenResponseStillMakesOnlyOneFilesGet() throws {
        let transport = ScriptedThumbnailTransport()
        transport.responses = [ThumbnailFixtures.allowedLink: [.status(403), .status(403)]]
        let h = try ThumbnailHarness.make(transport: transport)
        defer { h.tearDown() }
        h.drive.answers = [
            DriveThumbnailMetadata(
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "1",
                hasThumbnail: true
            )
        ]

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("cold")])

        XCTAssertEqual(h.drive.requestCount, 1, "the metadata cap is per item per batch, not per cause")
        XCTAssertLessThanOrEqual(h.transport.requestCount, 2)
        XCTAssertEqual(result.itemsWithErrors.count, 1)
    }

    /// A 404 takes the same row as a 403 — the link expired or the file moved.
    func testANotFoundResponseRefreshesMetadataOnce() throws {
        let refreshed = "https://lh3.googleusercontent.com/d/moved=s220"
        let h = try harness(
            responses: [.status(404)],
            secondLink: refreshed,
            secondResponses: [.image()]
        )
        defer { h.tearDown() }
        h.drive.answers = [
            DriveThumbnailMetadata(
                thumbnailLink: refreshed,
                thumbnailVersion: "5",
                hasThumbnail: true
            )
        ]

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])

        XCTAssertEqual(h.drive.requestCount, 1)
        XCTAssertEqual(h.transport.requestCount, 2)
        XCTAssertEqual(result.itemsWithImages.count, 1)
    }

    /// A refresh that comes back with no link is R15's outcome, not an error — Drive has answered,
    /// and its answer is that there is nothing to show.
    func testARefreshThatReturnsNoLinkCompletesWithNothing() throws {
        let h = try harness(responses: [.status(403)])
        defer { h.tearDown() }
        h.drive.answers = [DriveThumbnailMetadata(hasThumbnail: true)]

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])

        XCTAssertEqual(result.itemsWithNothing.count, 1)
        XCTAssertEqual(h.transport.requestCount, 1)
    }

    /// A 5xx is transient and is **not** retried inside the cap — the cap exists for the two causes
    /// R6 names, and spending it here would leave nothing for an expired link.
    func testAServerErrorCompletesWithAnErrorAndNoRetry() throws {
        let h = try harness(responses: [.status(503), .image()])
        defer { h.tearDown() }

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("item")])

        XCTAssertEqual(h.transport.requestCount, 1)
        XCTAssertEqual(result.itemsWithErrors.count, 1)
    }
}
