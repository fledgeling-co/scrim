import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC3b, AC2, AC3c and the R3 correction — **decided from the store row**.
///
/// This is the seam where the feature previously read as complete while showing nothing. The old
/// clause fired the `files.get` fallback only where an identifier had "no cached metadata", but
/// after enumeration every identifier Finder can ask about *has* a row, and the row carried no
/// thumbnail fields — so the fallback never fired, every item was treated as having no thumbnail,
/// and the criteria stayed green over a Finder window with no previews in it at all.
///
/// AC1 and AC2 as originally written are the ones that would pass while broken: a Drive fake that
/// supplies links never touches the store, and AC2's `hasThumbnail: true, thumbnailLink: nil`
/// fixture is the shape of every enumerated row today, so asserting `(nil, nil)` on it freezes the
/// blank Finder as correct.
final class ThumbnailRowDecisionTests: XCTestCase {

    /// AC3b — an identifier with **no row at all** is *unknown*: exactly one `files.get`, then an
    /// image request. Not `(nil, nil)` — the delta may simply not have caught up.
    func testAnIdentifierWithNoRowIssuesOneFilesGetThenFetches() throws {
        let harness = try ThumbnailHarness.make()
        defer { harness.tearDown() }
        harness.drive.answers = [
            DriveThumbnailMetadata(
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "7",
                hasThumbnail: true
            )
        ]

        let (_, result) = runBatch(
            harness.service,
            identifiers: [ThumbnailFixtures.identifier("cold")]
        )

        XCTAssertEqual(harness.drive.requestCount, 1, "the files.get fallback did not fire")
        XCTAssertEqual(harness.transport.requestCount, 1)
        XCTAssertEqual(result.itemsWithImages.count, 1)
        XCTAssertEqual(result.itemsWithImages.first?.data, ThumbnailFixtures.pngBytes)
    }

    /// R3's other unknown — a row that *has* a thumbnail but whose stored link is gone. Drive
    /// documents `thumbnailLink` as short-lived, so an absent link means "the one we stored
    /// expired", not "there is no preview". One `files.get`, then a fetch.
    func testARowWithAThumbnailButNoStoredLinkRefreshesItsMetadata() throws {
        let harness = try ThumbnailHarness.make(
            rows: [ThumbnailFixtures.row(fileId: "expired", hasThumbnail: true)]
        )
        defer { harness.tearDown() }
        harness.drive.answers = [
            DriveThumbnailMetadata(
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "4",
                hasThumbnail: true
            )
        ]

        let (_, result) = runBatch(
            harness.service,
            identifiers: [ThumbnailFixtures.identifier("expired")]
        )

        XCTAssertEqual(harness.drive.requestCount, 1)
        XCTAssertEqual(harness.transport.requestCount, 1)
        XCTAssertEqual(result.itemsWithImages.count, 1)
    }

    /// **The contract that makes the two tests above honest, and the one the R3 correction is
    /// actually about.**
    ///
    /// `items.has_thumbnail` is `NOT NULL DEFAULT 0`, so a row that was never told about thumbnails
    /// and a row Drive said has none are the *same row*. There is no third state to read. The
    /// protection is therefore upstream: SCR-0005's field mask must request all three fields and
    /// `ItemMapping` must persist them — otherwise every enumerated row reads `has_thumbnail = 0`,
    /// every item takes the `(nil, nil)` path, and Finder is blank at zero quota cost with every
    /// criterion in this file green.
    ///
    /// `DriveFieldContractTests` holds the mask half. This is the mapping half, and the
    /// `changes.list` half — a mask on `files.list` alone leaves `thumbnail_version` frozen at its
    /// first value, and the disk cache then serves the stale image forever.
    func testEnumerationPersistsAllThreeThumbnailColumns() throws {
        let file = DriveFile(
            id: "mapped",
            name: "photo.jpg",
            parents: ["root"],
            version: 1,
            thumbnailLink: ThumbnailFixtures.allowedLink,
            thumbnailVersion: "12",
            hasThumbnail: true
        )
        let mapped = ItemMapping.item(
            from: file,
            domainId: ThumbnailFixtures.domainId,
            emittedName: "photo.jpg",
            driveId: nil
        )
        XCTAssertEqual(mapped.thumbnailLink, ThumbnailFixtures.allowedLink)
        XCTAssertEqual(mapped.thumbnailVersion, "12")
        XCTAssertTrue(mapped.hasThumbnail)

        for field in ["thumbnailLink", "thumbnailVersion", "hasThumbnail"] {
            XCTAssertTrue(
                DriveFieldMask.changesList.contains(field),
                "\(field) missing from the changes.list mask — thumbnail_version would freeze"
            )
        }
    }

    /// AC3b's negative half — `hasThumbnail == false` is the only row-level "no". **Zero Drive
    /// calls and zero HTTP.**
    func testARowSayingHasThumbnailFalseCompletesWithNothingAndMakesNoCall() throws {
        let harness = try ThumbnailHarness.make(
            rows: [ThumbnailFixtures.row(fileId: "none", hasThumbnail: false)]
        )
        defer { harness.tearDown() }

        let (_, result) = runBatch(
            harness.service,
            identifiers: [ThumbnailFixtures.identifier("none")]
        )

        XCTAssertEqual(harness.drive.requestCount, 0)
        XCTAssertEqual(harness.transport.requestCount, 0)
        XCTAssertEqual(result.itemsWithNothing.count, 1, "expected (nil, nil)")
        XCTAssertTrue(result.itemsWithErrors.isEmpty)
    }

    /// A populated link fetches without a `files.get` — the ordinary steady state once SCR-0005's
    /// field mask is doing its job.
    func testAPopulatedRowFetchesWithNoFilesGet() throws {
        let harness = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "warm",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "3",
                    hasThumbnail: true
                )
            ]
        )
        defer { harness.tearDown() }

        let (_, result) = runBatch(
            harness.service,
            identifiers: [ThumbnailFixtures.identifier("warm")]
        )

        XCTAssertEqual(harness.drive.requestCount, 0)
        XCTAssertEqual(harness.transport.requestCount, 1)
        XCTAssertEqual(result.itemsWithImages.count, 1)
    }

    /// AC2 / R4 — **access is presence of `thumbnailLink`, never `hasThumbnail`.** A `files.get`
    /// that answers `hasThumbnail: true, thumbnailLink: nil` is terminal: Drive's own reference says
    /// `hasThumbnail` does not indicate whether the requesting app can reach the thumbnail.
    func testMetadataWithHasThumbnailButNoLinkCompletesWithNothingAndNoRequest() throws {
        let harness = try ThumbnailHarness.make(
            rows: [ThumbnailFixtures.row(fileId: "opaque", hasThumbnail: true)]
        )
        defer { harness.tearDown() }
        harness.drive.answers = [
            DriveThumbnailMetadata(thumbnailLink: nil, thumbnailVersion: "9", hasThumbnail: true)
        ]

        let (_, result) = runBatch(
            harness.service,
            identifiers: [ThumbnailFixtures.identifier("opaque")]
        )

        XCTAssertEqual(harness.drive.requestCount, 1)
        XCTAssertEqual(harness.transport.requestCount, 0, "an image request was made with no link")
        XCTAssertEqual(result.itemsWithNothing.count, 1)
    }

    /// R3 — the negative result is memoised, so a gallery scroll does not re-ask per keystroke.
    func testANegativeFilesGetIsNotRepeatedOnALaterBatch() throws {
        let harness = try ThumbnailHarness.make(
            rows: [ThumbnailFixtures.row(fileId: "opaque", hasThumbnail: true)]
        )
        defer { harness.tearDown() }
        harness.drive.answers = [DriveThumbnailMetadata(hasThumbnail: true)]

        runBatch(harness.service, identifiers: [ThumbnailFixtures.identifier("opaque")])
        runBatch(harness.service, identifiers: [ThumbnailFixtures.identifier("opaque")])

        XCTAssertEqual(harness.drive.requestCount, 1, "the files.get repeated on the second batch")
    }

    /// AC3c — bytes that fail R9's validation write **no** cache entry and leave the store's
    /// thumbnail columns as they were, and the item reports the failure.
    ///
    /// The positive control is in the same batch: a valid image writes both. Without it this passes
    /// over an empty batch.
    func testInvalidBytesWriteNoCacheEntryAndNoStoreColumnsWithAPositiveControl() throws {
        let goodLink = ThumbnailFixtures.allowedLink
        let badLink = "https://lh3.googleusercontent.com/d/bad=s220"
        let harness = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "good",
                    thumbnailLink: goodLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                ),
                ThumbnailFixtures.row(
                    fileId: "bad",
                    thumbnailLink: badLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                ),
            ]
        )
        defer { harness.tearDown() }
        harness.transport.responses = [
            goodLink: [.image()],
            // Declares image/png in spirit; the bytes are HTML. `Content-Type` is never consulted.
            badLink: [ScriptedThumbnailResponse(status: 200, body: ThumbnailFixtures.htmlBytes)],
        ]

        let (_, result) = runBatch(
            harness.service,
            identifiers: [
                ThumbnailFixtures.identifier("good"), ThumbnailFixtures.identifier("bad"),
            ]
        )

        let bad = result.perItem.first { $0.identifier.hasSuffix(":bad") }
        let good = result.perItem.first { $0.identifier.hasSuffix(":good") }
        XCTAssertNotNil(bad?.error, "invalid bytes did not report a failure")
        XCTAssertNil(bad?.data)
        XCTAssertNotNil(good?.data, "positive control: the valid image did not land")

        // The store columns: written for the good item, untouched for the bad one.
        let written = harness.recorder.records.map(\.fileId)
        XCTAssertEqual(written, ["good"], "the invalid item wrote thumbnail columns")

        // The cache: one entry, and it is the good one.
        XCTAssertEqual(try harness.cache.entryCount(domainId: ThumbnailFixtures.domainId), 1)
        let badKey = ThumbnailKey(fileId: "bad", thumbnailVersion: "1")!
        XCTAssertNil(harness.cache.openForReading(badKey, domainId: ThumbnailFixtures.domainId))
    }

    /// R23 / AC13 — a Workspace item takes the same path with **no** `files.export`. There is no
    /// export collaborator in this module at all, which is what makes the zero structural: the
    /// fixture asserts the same path produces the image.
    func testAGoogleDocFollowsTheSamePath() throws {
        let harness = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "doc",
                    name: "Notes",
                    mimeType: "application/vnd.google-apps.document",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "2",
                    hasThumbnail: true
                )
            ]
        )
        defer { harness.tearDown() }

        let (_, result) = runBatch(
            harness.service,
            identifiers: [ThumbnailFixtures.identifier("doc")]
        )

        XCTAssertEqual(result.itemsWithImages.count, 1)
        XCTAssertEqual(harness.transport.requestCount, 1)
    }

    /// An identifier with no row, and one for another domain, are failures rather than silent
    /// `(nil, nil)`s — the system must not read either as "this file has no preview".
    func testAnUnresolvableIdentifierFails() throws {
        let harness = try ThumbnailHarness.make()
        defer { harness.tearDown() }

        let (_, result) = runBatch(harness.service, identifiers: ["not-an-identifier"])

        XCTAssertEqual(result.itemsWithErrors.count, 1)
    }
}
