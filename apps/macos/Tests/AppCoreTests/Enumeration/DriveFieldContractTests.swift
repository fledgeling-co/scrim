import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// The field mask and the item row are one contract, and this is the test that keeps them one.
///
/// The pattern this guards against has produced three separate defects already: a downstream spec
/// assumes a Drive field, the enumerator does not request it, the schema has no column for it, and
/// the downstream spec's own acceptance criteria cannot see the gap — because "field absent" and
/// "feature has nothing to show" are indistinguishable from inside that spec. SCR-0012's thumbnail
/// fallback is the sharpest case: it fires only on a *missing row*, and after enumeration every row
/// exists, so Finder would have shown no previews at all with every criterion green.
final class DriveFieldContractTests: XCTestCase {
    /// Every field `spec-SCR-0001`'s consolidated table names, with the spec that needs it. A
    /// removal from the mask fails here rather than downstream, where it would be invisible.
    private static let required: [(field: String, neededBy: String)] = [
        ("id", "SCR-0005 clause 3 — the item identifier"),
        ("name", "SCR-0005 clause 6"),
        ("mimeType", "SCR-0005 clause 5, SCR-0011"),
        ("parents", "SCR-0005 clause 7 — the canonical parent"),
        ("trashed", "SCR-0005 clause 16 — trash is a re-parent"),
        ("driveId", "SCR-0005 clause 3 — the identifier is not reconstructible without it"),
        ("version", "SCR-0005 clause 5 — metadataVersion, never contentVersion"),
        ("md5Checksum", "SCR-0005 clause 5 — contentVersion"),
        ("headRevisionId", "SCR-0005 clause 5 — contentVersion where there is no md5"),
        ("resourceKey", "SCR-0011 c18/c22 — link-shared export and shortcut resolution"),
        ("webViewLink", "SCR-0010 R9, SCR-0011 c22 — Copy Drive Link with no network call"),
        ("thumbnailLink", "SCR-0012 R3"),
        ("thumbnailVersion", "SCR-0012 R3 — thumbnail cache invalidation"),
        ("hasThumbnail", "SCR-0012 R3 — otherwise every item reads as 'no thumbnail'"),
        ("shared", "SCR-0009 Q1 — the Sharing decoration"),
        ("ownedByMe", "SCR-0009 Q1 — shared-by-me, not shared-with-me"),
        ("shortcutDetails", "SCR-0005 clause 7 — symlinkTargetPath"),
        ("capabilities", "SCR-0005 clause 5 — the metadataVersion subset"),
        ("createdTime", "SCR-0013 R9 — NSFileProviderSearchResult.creationDate"),
        ("viewedByMeTime", "SCR-0013 R9 — NSFileProviderSearchResult.lastUsedDate"),
    ]

    func testTheFileMaskRequestsEveryFieldADownstreamSpecDependsOn() {
        for entry in Self.required {
            XCTAssertTrue(
                DriveFieldMask.filesList.contains(entry.field),
                """
                `files.list` does not request `\(entry.field)`, needed by \(entry.neededBy). \
                Widening the mask does not change the call's 100-unit cost, so the only reason a \
                field is ever missing is that nobody wrote it down.
                """
            )
            XCTAssertTrue(
                DriveFieldMask.changesList.contains(entry.field),
                "`changes.list` does not request `\(entry.field)`, needed by \(entry.neededBy)"
            )
        }
    }

    /// A field mask without its envelope keys strands the loop on one page — `nextPageToken` — or
    /// leaves it re-reading the same history forever — `newStartPageToken`, which Drive sends only
    /// on the final page.
    func testTheMasksCarryTheEnvelopeKeysPaginationDependsOn() {
        XCTAssertTrue(DriveFieldMask.filesList.contains("nextPageToken"))
        XCTAssertTrue(DriveFieldMask.changesList.contains("nextPageToken"))
        XCTAssertTrue(DriveFieldMask.changesList.contains("newStartPageToken"))
        XCTAssertTrue(DriveFieldMask.changesList.contains("removed"), "clause 16's delete path")
        XCTAssertTrue(DriveFieldMask.drivesList.contains("drives(id,name)"))
    }

    /// Every requested field must have somewhere to land. A mask that asks for a field the row
    /// cannot hold is the same defect one step later.
    func testEveryCapturedFieldSurvivesTheRoundTripIntoAStoreRow() throws {
        var file = EnumerationFixtures.file(id: "f1", name: "f1.bin", driveId: "drive-a")
        file.resourceKey = "rk-1"
        file.webViewLink = "https://drive.google.com/file/d/f1/view?resourcekey=rk-1"
        file.thumbnailLink = "https://lh3.googleusercontent.com/thumb"
        file.thumbnailVersion = "tv-9"
        file.hasThumbnail = true
        file.shared = true
        file.ownedByMe = false
        file.shortcutDetails = DriveShortcutDetails(targetId: "target-1")

        let made = try EnumerationFixtures.makeStore()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
        }
        let row = ItemMapping.item(
            from: file,
            domainId: EnumerationFixtures.domainId,
            emittedName: "f1.bin",
            driveId: "drive-a"
        )
        try made.store.applyEnumerationDelta(
            EnumerationDelta(domainId: EnumerationFixtures.domainId, upserts: [row])
        )

        let stored = try XCTUnwrap(
            try made.store.item(domainId: EnumerationFixtures.domainId, fileId: "f1")
        )
        XCTAssertEqual(stored.driveId, "drive-a")
        XCTAssertEqual(stored.resourceKey, "rk-1")
        XCTAssertEqual(stored.webViewLink, file.webViewLink)
        XCTAssertEqual(stored.thumbnailLink, file.thumbnailLink)
        XCTAssertEqual(stored.thumbnailVersion, "tv-9")
        XCTAssertTrue(stored.hasThumbnail)
        XCTAssertTrue(stored.isShared)
        XCTAssertFalse(stored.isOwnedByMe)
        XCTAssertEqual(stored.shortcutTargetId, "target-1")
        XCTAssertFalse(stored.contentVersion.isEmpty)
        XCTAssertFalse(stored.metadataVersion.isEmpty)
    }

    /// Drive serialises `version` and `size` as JSON **strings**, not numbers. Decoding them as
    /// integers fails on every real response, and a boundary type that threw on the whole page
    /// would lose every file in it.
    func testInt64FieldsDecodeFromDrivesStringEncoding() throws {
        let json = Data(
            """
            {"files":[{"id":"f1","name":"a.bin","mimeType":"application/octet-stream",
              "parents":["root"],"version":"1234567890123","size":"4096","trashed":false,
              "shared":true,"ownedByMe":false,"hasThumbnail":true,"thumbnailVersion":"7",
              "capabilities":{"canEdit":false,"canDelete":false}}],
             "nextPageToken":"next-1"}
            """.utf8
        )
        let page = try DriveClient.decodeFileListPage(json)
        let file = try XCTUnwrap(page.files.first)
        XCTAssertEqual(file.version, 1_234_567_890_123)
        XCTAssertEqual(file.size, 4_096)
        XCTAssertEqual(page.nextPageToken, "next-1")
        XCTAssertTrue(file.shared)
        XCTAssertFalse(file.ownedByMe)
        XCTAssertEqual(file.capabilities?.canEdit, false)
        XCTAssertEqual(
            file.capabilities?.canRename,
            true,
            "an omitted capability defaults to permitted rather than to a decode failure"
        )
    }

    func testWorkspaceNativeIsDetectedByMimeTypeRatherThanByAnAbsentChecksum() {
        let folder = EnumerationFixtures.file(
            id: "d",
            name: "dir",
            mimeType: DriveMimeType.folder,
            md5: nil
        )
        let shortcut = EnumerationFixtures.file(
            id: "s",
            name: "link",
            mimeType: DriveMimeType.shortcut,
            md5: nil
        )
        let doc = EnumerationFixtures.file(
            id: "g",
            name: "Doc",
            mimeType: "application/vnd.google-apps.document",
            md5: nil
        )
        XCTAssertFalse(
            folder.isWorkspaceNative,
            "a folder has no checksum either; detecting on the absent checksum would catch it"
        )
        XCTAssertFalse(shortcut.isWorkspaceNative)
        XCTAssertTrue(doc.isWorkspaceNative)
    }

    /// `q` is a quoted-string grammar. An unescaped `'` either fails the query or silently changes
    /// what it matches.
    func testFolderIdsAreEscapedIntoTheDriveQueryGrammar() {
        XCTAssertEqual(DriveClient.escapeQueryLiteral("a'b"), #"a\'b"#)
        XCTAssertEqual(DriveClient.escapeQueryLiteral(#"a\b"#), #"a\\b"#)
    }
}
