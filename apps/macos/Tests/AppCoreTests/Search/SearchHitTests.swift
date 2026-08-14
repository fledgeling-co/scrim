import Foundation
import UniformTypeIdentifiers
import XCTest

@testable import AppCore

/// AC11 and R9 — the mapping onto `NSFileProviderSearchResult`'s nullability.
final class SearchHitTests: XCTestCase {
    func testARowWithNoSizeMapsToANilDocumentSize() throws {
        // A folder, per the criterion's corrected fixture. Google's current File schema says
        // `size` is populated for blobs *and* Workspace editor files, and "won't be populated for
        // files that have no size, like shortcuts and folders" — so a Google Doc is the wrong
        // fixture for "no size", which is what the research corpus this spec followed said.
        let folder = SearchFixtures.file(
            id: "folder-1",
            name: "Quarterlies",
            mimeType: DriveMimeType.folder,
            size: nil
        )
        let hit = try XCTUnwrap(
            SearchHit.make(from: folder, domainIdentifier: SearchFixtures.domainIdentifier)
        )
        XCTAssertNil(
            hit.documentSize,
            "a nil size must stay nil rather than becoming zero — zero is a claim that the file is empty"
        )
        XCTAssertEqual(hit.contentType, .folder)

        let shortcut = SearchFixtures.file(
            id: "shortcut-1",
            mimeType: DriveMimeType.shortcut,
            size: nil
        )
        XCTAssertNil(
            SearchHit.make(from: shortcut, domainIdentifier: SearchFixtures.domainIdentifier)?
                .documentSize
        )
    }

    func testAbsentDatesAreNilRatherThanSubstituted() throws {
        let file = SearchFixtures.file(
            id: "f1",
            createdTime: nil,
            modifiedTime: nil,
            viewedByMeTime: nil
        )
        let hit = try XCTUnwrap(
            SearchHit.make(from: file, domainIdentifier: SearchFixtures.domainIdentifier)
        )
        XCTAssertNil(hit.creationDate, "a substituted creation date is a claim about the user's file")
        XCTAssertNil(hit.contentModificationDate)
        XCTAssertNil(hit.lastUsedDate)
    }

    func testPresentDatesMapFromTheThreeDriveFieldsTheMaskCarries() throws {
        let hit = try XCTUnwrap(
            SearchHit.make(
                from: SearchFixtures.file(id: "f1"),
                domainIdentifier: SearchFixtures.domainIdentifier
            )
        )
        XCTAssertEqual(hit.creationDate, DriveTimestamp.parse("2026-08-01T09:00:00.000Z"))
        XCTAssertEqual(hit.contentModificationDate, DriveTimestamp.parse("2026-08-15T10:00:00.000Z"))
        XCTAssertEqual(
            hit.lastUsedDate,
            DriveTimestamp.parse("2026-08-14T18:30:00.000Z"),
            "lastUsedDate comes from viewedByMeTime; without it in the mask every hit reads as never opened"
        )
        XCTAssertEqual(hit.documentSize, 1_024)
        XCTAssertEqual(hit.filename, "f1.bin")
    }

    /// The mapping runs against the shared field mask rather than Drive's default field set, which
    /// returns only `kind, id, name, mimeType, resourceKey`. A test that built its fixture by hand
    /// would pass whatever the request asked for.
    func testTheMappingReadsFieldsTheSharedMaskActuallyRequests() throws {
        for field in ["createdTime", "modifiedTime", "viewedByMeTime", "size", "driveId"] {
            XCTAssertTrue(
                DriveFieldMask.filesList.contains(field),
                "`\(field)` feeds a NSFileProviderSearchResult property and must be in the mask"
            )
        }
    }

    func testAnUnmappableMimeTypeFallsBackToDataRatherThanDroppingTheRow() throws {
        let doc = SearchFixtures.file(
            id: "doc-1",
            name: "Roadmap",
            mimeType: "application/vnd.google-apps.document"
        )
        let hit = try XCTUnwrap(
            SearchHit.make(from: doc, domainIdentifier: SearchFixtures.domainIdentifier)
        )
        XCTAssertEqual(
            hit.contentType,
            .data,
            """
            `contentType` is non-null in the protocol. `UTType(mimeType:)` does not answer nil for \
            a type the system does not know — it synthesises a `dyn.` type that is declared \
            nowhere and has no icon — so a `?? .data` fallback never fires and every Workspace \
            document reaches the system as an opaque identifier.
            """
        )
        XCTAssertEqual(SearchHit.contentType(for: "text/plain"), .plainText)
        XCTAssertEqual(SearchHit.contentType(for: "image/png"), .png)
        XCTAssertEqual(SearchHit.contentType(for: "not/a-real-type"), .data)
        // The control: the thing being filtered really is what `UTType(mimeType:)` returns here,
        // so the assertions above are the filter's doing and not a coincidence.
        XCTAssertEqual(
            UTType(mimeType: "application/vnd.google-apps.document")?.isDynamic,
            true,
            "if the system ever declares Google's types this filter stops being necessary"
        )
    }

    func testTheIdentifierIsTheSCR0005FormAndCarriesTheDriveScope() throws {
        let myDrive = try XCTUnwrap(
            SearchHit.make(
                from: SearchFixtures.file(id: "f1"),
                domainIdentifier: SearchFixtures.domainIdentifier
            )
        )
        XCTAssertEqual(
            myDrive.identifier.rawValue,
            "gdrive:\(SearchFixtures.domainIdentifier):myDrive:f1"
        )

        let shared = try XCTUnwrap(
            SearchHit.make(
                from: SearchFixtures.file(id: "f2", driveId: "drive-a"),
                domainIdentifier: SearchFixtures.domainIdentifier
            )
        )
        XCTAssertEqual(
            shared.identifier.rawValue,
            "gdrive:\(SearchFixtures.domainIdentifier):drive-a:f2",
            "a raw Drive id is not usable — item(for:) and fetchContents key the store by this form"
        )
    }

    func testARowWhoseIdentifierWouldNotRoundTripIsDroppedRatherThanDelivered() {
        // `:` is the identifier's separator. A component carrying one parses back into different
        // components than it was built from, silently.
        XCTAssertNil(
            SearchHit.make(
                from: SearchFixtures.file(id: "bad:id"),
                domainIdentifier: SearchFixtures.domainIdentifier
            )
        )
    }
}
