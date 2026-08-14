import FileProvider
import Foundation
import SyncStore
import UniformTypeIdentifiers
import XCTest

@testable import AppCore

/// Clauses 1, 3, 4, 7, 8, 10 and 12 — the classification, the stub, the versions and the shape.
final class WorkspaceItemTests: XCTestCase {
    // MARK: - Clause 1 and 4

    func testClassificationCoversEveryWorkspaceTypeAndExcludesFoldersAndShortcuts() {
        let table: [(String, WorkspaceKind?, String?)] = [
            (WorkspaceFixtures.documentMime, .document, "gdoc"),
            (WorkspaceFixtures.spreadsheetMime, .spreadsheet, "gsheet"),
            (WorkspaceFixtures.presentationMime, .presentation, "gslides"),
            (WorkspaceFixtures.drawingMime, .drawing, "gdraw"),
            ("application/vnd.google-apps.form", .other, "glink"),
            ("application/vnd.google-apps.script", .other, "glink"),
            ("application/vnd.google-apps.site", .other, "glink"),
            ("application/vnd.google-apps.jam", .other, "glink"),
            (WorkspaceFixtures.videoMime, .other, "glink"),
            // The two exclusions. They are what keep the binary fetch path and the shortcut path
            // out of this feature entirely.
            (DriveMimeType.folder, nil, nil),
            (DriveMimeType.shortcut, nil, nil),
            // And every binary type.
            ("application/pdf", nil, nil),
            ("image/png", nil, nil),
            ("application/octet-stream", nil, nil),
        ]
        for (mime, expected, fileExtension) in table {
            let kind = WorkspaceKind.kind(forMimeType: mime)
            XCTAssertEqual(kind, expected, "classification of \(mime)")
            XCTAssertEqual(kind?.fileExtension, fileExtension, "extension for \(mime)")
        }
    }

    /// Clause 4's extension lands on the emitted name, and a document Drive already named
    /// `Plan.gdoc` does not become `Plan.gdoc.gdoc`.
    func testTheEmittedNameCarriesTheExtensionExactlyOnce() {
        let file = WorkspaceFixtures.file(name: "Quarterly plan")
        let item = ItemMapping.item(
            from: file,
            domainId: WorkspaceFixtures.domainId,
            emittedName: "Quarterly plan",
            driveId: nil
        )
        XCTAssertEqual(item.name, "Quarterly plan.gdoc")

        let already = ItemMapping.item(
            from: file,
            domainId: WorkspaceFixtures.domainId,
            emittedName: "Quarterly plan.gdoc",
            driveId: nil
        )
        XCTAssertEqual(already.name, "Quarterly plan.gdoc")

        // A binary file is untouched — the mapping must not put an extension on a PDF.
        let pdf = WorkspaceFixtures.file(id: "p1", name: "report.pdf", mimeType: "application/pdf")
        let pdfItem = ItemMapping.item(
            from: pdf,
            domainId: WorkspaceFixtures.domainId,
            emittedName: "report.pdf",
            driveId: nil
        )
        XCTAssertEqual(pdfItem.name, "report.pdf")
    }

    // MARK: - Clause 3

    /// The bytes are fixed, ordered and the same on every run. They are the input to clause 10's
    /// digest, so an unstable encoding would move every Doc's `contentVersion` on every launch.
    func testTheStubIsUrlThenDocIdAndNothingElse() throws {
        let bytes = WorkspaceStub.bytes(
            url: "https://docs.google.com/document/d/abc/edit",
            documentId: "abc"
        )
        XCTAssertEqual(
            String(decoding: bytes, as: UTF8.self),
            "{\"url\":\"https://docs.google.com/document/d/abc/edit\",\"doc_id\":\"abc\"}"
        )

        // It parses, and it carries exactly the two keys clause 3 permits. `resource_key` and
        // `email` are deferred (Q6) — `email` would put an account identifier inside a file body
        // that is itself uploaded to Drive.
        let parsed = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: bytes) as? [String: String]
        )
        XCTAssertEqual(Set(parsed.keys), ["url", "doc_id"])

        // Byte-stable across repeated encodings, which a dictionary-ordered encoder is not.
        for _ in 0..<20 {
            XCTAssertEqual(
                WorkspaceStub.bytes(url: "https://a/b", documentId: "abc"),
                WorkspaceStub.bytes(url: "https://a/b", documentId: "abc")
            )
        }
    }

    func testTheStubEscapesAUrlThatWouldOtherwiseBreakTheJson() throws {
        let bytes = WorkspaceStub.bytes(url: "https://a/\"b\\c", documentId: "d\ne")
        let parsed = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: bytes) as? [String: String]
        )
        XCTAssertEqual(parsed["url"], "https://a/\"b\\c")
        XCTAssertEqual(parsed["doc_id"], "d\ne")
    }

    // MARK: - Clause 10

    /// The acceptance criterion, plus the two holes a stability-only assertion leaves open.
    func testContentVersionIsStableAcrossAMetadataOnlyDeltaAndMovesOnThumbnailVersion() {
        let before = WorkspaceFixtures.file(version: 7, modifiedTime: "2026-08-15T10:00:00.000Z")
        var after = before
        after.version = 900
        after.modifiedTime = "2026-08-16T23:59:00.000Z"

        XCTAssertEqual(
            ItemMapping.contentVersion(for: before),
            ItemMapping.contentVersion(for: after),
            """
            `contentVersion` moved on a delta that changed only `modifiedTime` and `version` — \
            every stub in the domain would be refetched on every browser edit.
            """
        )
        XCTAssertNotEqual(
            ItemMapping.metadataVersion(for: before),
            ItemMapping.metadataVersion(for: after),
            "clause 11 — `metadataVersion` must move when Drive's `version` does"
        )

        // **Stability alone passes on an implementation that returns a constant**, which would
        // freeze every Doc's preview forever — the exact defect clause 10's `thumbnailVersion`
        // addition exists to prevent, because the system's thumbnail cache invalidates on
        // `contentVersion` alone.
        var newThumbnail = before
        newThumbnail.thumbnailVersion = "tv-2"
        XCTAssertNotEqual(
            ItemMapping.contentVersion(for: before),
            ItemMapping.contentVersion(for: newThumbnail)
        )

        // And it must move when the stub's own bytes move.
        var relinked = before
        relinked.webViewLink = "https://docs.google.com/document/d/doc-1/edit?usp=sharing"
        XCTAssertNotEqual(
            ItemMapping.contentVersion(for: before),
            ItemMapping.contentVersion(for: relinked)
        )
    }

    /// `NSFileProviderItemVersion` documents that "components are limited to 128 bytes in size"
    /// and says nothing about what happens past that. A `webViewLink` carrying a resource key is
    /// frequently past 128 bytes on its own, so the digest is what makes the width a constant.
    func testTheVersionComponentStaysInsideTheHeadersHundredAndTwentyEightByteLimit() {
        var file = WorkspaceFixtures.file()
        file.webViewLink = "https://docs.google.com/document/d/" + String(repeating: "x", count: 4_096)
        file.thumbnailVersion = String(repeating: "y", count: 4_096)

        let content = ItemMapping.contentVersion(for: file)
        let metadata = ItemMapping.metadataVersion(for: file)
        XCTAssertEqual(content.count, 32)
        XCTAssertLessThanOrEqual(content.count, 128)
        XCTAssertLessThanOrEqual(metadata.count, 128)

        // The raw link is what an implementation would reach for, and it is over the limit — which
        // is why this assertion is here rather than only the one above.
        XCTAssertGreaterThan(Data(file.webViewLink!.utf8).count, 128)
    }

    // MARK: - Clause 12, 7, 8, 16 — the item the system sees

    func testAWorkspaceItemOmitsWritingAndUserWritableAndKeepsEverythingElse() {
        let item = EnumeratedItem(
            row: WorkspaceFixtures.row(),
            domainIdentifier: WorkspaceFixtures.domainIdentifier,
            canExport: true
        )

        // **Positive half first.** Without it an all-zero bitmask passes every "must not contain"
        // assertion below.
        for capability in [
            NSFileProviderItemCapabilities.allowsReading, .allowsRenaming, .allowsReparenting,
            .allowsTrashing, .allowsDeleting,
        ] {
            XCTAssertTrue(
                item.capabilities.contains(capability),
                "a Workspace stub must still allow \(capability)"
            )
        }
        XCTAssertFalse(
            item.capabilities.contains(.allowsWriting),
            """
            clause 12a — capabilities "control the list of actions that the UI will allow", so \
            `.allowsWriting` here is what lets the write happen in the first place.
            """
        )
        XCTAssertFalse(item.capabilities.contains(.allowsAddingSubItems))

        XCTAssertTrue(item.fileSystemFlags.contains(.userReadable))
        XCTAssertTrue(
            item.fileSystemFlags.contains(.pathExtensionHidden),
            "clause 7 — Finder must show “Quarterly plan”, not “Quarterly plan.gdoc”"
        )
        XCTAssertFalse(item.fileSystemFlags.contains(.userWritable), "clause 12b — the POSIX bit")

        // Clause 8 — the stub's byte length, never Drive's `size`. Drive *does* populate `size`
        // for editor files; reporting it would tell Finder a 400 KB document is on this Mac when
        // what is there is a link.
        let expected = WorkspaceStub.byteLength(
            forFileId: "doc-1",
            webViewLink: "https://docs.google.com/document/d/doc-1/edit"
        )
        XCTAssertEqual(item.documentSize?.int64Value, expected)
        XCTAssertNotEqual(item.documentSize?.int64Value, 400_000)

        // Clause 16 — the eighth `app.scrim.*` key, in the namespace SCR-0010's predicate can
        // quote.
        let userInfo = item.userInfo
        XCTAssertEqual(
            (userInfo?[WorkspaceItemShape.canExportKey] as? NSNumber)?.boolValue,
            true
        )
        XCTAssertEqual(WorkspaceItemShape.canExportKey, "app.scrim.canExport")
    }

    /// The negative control on the shape: a binary file must keep every capability it had, or this
    /// feature has quietly made the whole domain read-only.
    func testABinaryItemIsUnchangedByThisFeature() {
        let row = WorkspaceFixtures.row(
            fileId: "p1",
            name: "report.pdf",
            mimeType: "application/pdf",
            webViewLink: nil,
            thumbnailVersion: nil,
            remoteSize: 2_048
        )
        let item = EnumeratedItem(
            row: row,
            domainIdentifier: WorkspaceFixtures.domainIdentifier
        )
        XCTAssertTrue(item.capabilities.contains(.allowsWriting))
        XCTAssertTrue(item.fileSystemFlags.contains(.userWritable))
        XCTAssertFalse(item.fileSystemFlags.contains(.pathExtensionHidden))
        XCTAssertEqual(item.documentSize?.int64Value, 2_048)
        // The claim is still "only Workspace items carry the export key", but it can no longer be
        // made by asserting `userInfo` is nil: SCR-0010 puts its predicate dictionary on **every**
        // item, and this assertion was written when this feature was the only publisher. Assert
        // the key's value instead, which is what the Export Copy predicate actually reads.
        XCTAssertEqual(
            item.userInfo?[ItemUserInfoKey.canExport] as? Bool, false,
            "a binary item must report canExport false, not merely lack the key"
        )
    }

    /// Clause 5 — the content type comes from the imported declaration, so Finder's Kind column
    /// can read "Google Doc". Built through `importedAs:` because the type belongs to Google and
    /// may not be declared on the machine running this test at all.
    func testAWorkspaceItemReportsItsImportedContentType() {
        for (mime, kind) in [
            (WorkspaceFixtures.documentMime, WorkspaceKind.document),
            (WorkspaceFixtures.spreadsheetMime, .spreadsheet),
            (WorkspaceFixtures.presentationMime, .presentation),
        ] {
            let item = EnumeratedItem(
                row: WorkspaceFixtures.row(name: "x.\(kind.fileExtension)", mimeType: mime),
                domainIdentifier: WorkspaceFixtures.domainIdentifier
            )
            XCTAssertEqual(item.contentType.identifier, kind.typeIdentifier)
        }

        // **The conformance is asserted against the plist, not here.** Measured on this machine,
        // 2026-08-15: `UTType(importedAs:conformingTo:)` returns the right identifier under
        // `swift test` but its `conforms(to: .data)` is false, because the test host has no
        // declaration for the type and LaunchServices is where a conformance is registered. The
        // thing that ships is the declaration in `Info-App.plist`, and
        // `WorkspaceDeclarationTests` reads it. Asserting the runtime conformance here would be a
        // claim about the test host.
    }

    // MARK: - Clause 12's rejection

    /// **Five assertions together, and the fifth is the one that matters.** A test asserting only
    /// "no conflict copy" passes on an implementation returning `excludedFromSync`, which the
    /// header says downloads the item and then issues `deleteItem` — deleting the user's Google
    /// Doc from Drive.
    func testAContentWriteIsRefusedAsASuccessThatRestoresTheStub() {
        let disposition = try? XCTUnwrap(WorkspaceWriteRejection.disposition(for: [.contents]))
        let decision = try! XCTUnwrap(disposition)

        XCTAssertNil(
            decision.error,
            """
            clause 12 returns **no error at all**. `excludedFromSync` deletes the document from \
            Drive; `notAuthenticated` (-1000) backs the whole domain off until it is signalled \
            and tells a signed-in user they are signed out; `cannotSynchronize` bricks the item.
            """
        )
        XCTAssertTrue(decision.shouldFetchContent, "the restore is what puts the stub back")
        XCTAssertTrue(decision.stillPendingFields.isEmpty)
        XCTAssertFalse(decision.issuesDriveRequest)
        XCTAssertFalse(decision.createsConflictCopy)
    }

    /// A rename and a move are **not** content writes, and the capabilities allow both on purpose:
    /// renaming a stub renames the Drive document.
    func testRenameAndMoveAreNotRefused() {
        XCTAssertNil(WorkspaceWriteRejection.disposition(for: [.filename]))
        XCTAssertNil(WorkspaceWriteRejection.disposition(for: [.parentItemIdentifier]))
        XCTAssertNil(WorkspaceWriteRejection.disposition(for: [.lastUsedDate]))
        // …but a rename that also carries contents is still a content write.
        XCTAssertNotNil(WorkspaceWriteRejection.disposition(for: [.filename, .contents]))
    }
}
