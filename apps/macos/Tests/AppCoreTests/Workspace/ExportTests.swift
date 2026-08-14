import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Clauses 16, 17, 18, 19 and 20 — what can be exported, in what format, under what ceiling, and
/// where the copy lands.
final class ExportTests: XCTestCase {
    // MARK: - Clause 16

    /// The acceptance criterion: the key is false for a MIME type absent from the account's
    /// `about.get` set.
    ///
    /// **`vnd.google-apps.video` is the case that matters.** `files.export` rejects it with
    /// `fileNotExportable`, and clause 1 otherwise makes it Workspace-native. No special case is
    /// written for Vids anywhere in this feature — the empty row is the whole mechanism, and this
    /// is what proves it.
    func testCanExportIsDrivenEntirelyByTheStoredMatrix() {
        let catalog = ExportFormatCatalog(formats: WorkspaceFixtures.exportMatrix)
        XCTAssertTrue(catalog.canExport(mimeType: WorkspaceFixtures.documentMime))
        XCTAssertTrue(catalog.canExport(mimeType: WorkspaceFixtures.spreadsheetMime))
        XCTAssertFalse(catalog.canExport(mimeType: WorkspaceFixtures.videoMime))
        XCTAssertFalse(catalog.canExport(mimeType: WorkspaceFixtures.presentationMime))

        // Before `about.get` has answered, nothing is exportable — Export Copy is absent rather
        // than offered and then failing.
        XCTAssertFalse(ExportFormatCatalog.empty.canExport(mimeType: WorkspaceFixtures.documentMime))
    }

    func testTheItemCarriesTheStoredBooleanIntoUserInfo() {
        let catalog = ExportFormatCatalog(formats: WorkspaceFixtures.exportMatrix)
        for (mime, expected) in [
            (WorkspaceFixtures.documentMime, true),
            (WorkspaceFixtures.videoMime, false),
        ] {
            let item = EnumeratedItem(
                row: WorkspaceFixtures.row(mimeType: mime),
                domainIdentifier: WorkspaceFixtures.domainIdentifier,
                canExport: catalog.canExport(mimeType: mime)
            )
            XCTAssertEqual(
                ((item.userInfo ?? nil)?[WorkspaceItemShape.canExportKey] as? NSNumber)?.boolValue,
                expected,
                "canExport for \(mime)"
            )
        }
    }

    /// The matrix round-trips through the store, and a refresh **replaces** rather than merges —
    /// a target Google has withdrawn must disappear, or Export Copy offers a format that fails at
    /// the end of the operation.
    func testTheMatrixRoundTripsAndARefreshReplacesIt() async throws {
        let (store, _) = try WorkspaceFixtures.makeStore()
        defer { store.close() }
        let client = RecordingDriveClient()
        client.exportFormats = WorkspaceFixtures.exportMatrix

        let refresh = ExportFormatRefresh(
            domainId: WorkspaceFixtures.domainId,
            store: store,
            client: client
        )
        try await refresh.refreshIfNeeded()
        try await refresh.refreshIfNeeded()
        XCTAssertEqual(
            client.snapshot().exportFormatsRequests,
            1,
            "clause 16 — once per account per session"
        )

        var catalog = try await refresh.catalog()
        XCTAssertEqual(
            catalog.formats[WorkspaceFixtures.documentMime]?.sorted(),
            WorkspaceFixtures.exportMatrix[WorkspaceFixtures.documentMime]?.sorted()
        )

        try store.replaceExportFormats(
            domainId: WorkspaceFixtures.domainId,
            formats: [WorkspaceFixtures.documentMime: ["application/pdf"]]
        )
        catalog = ExportFormatCatalog(
            formats: try store.exportFormats(domainId: WorkspaceFixtures.domainId)
        )
        XCTAssertEqual(catalog.formats[WorkspaceFixtures.documentMime], ["application/pdf"])
        XCTAssertNil(
            catalog.formats[WorkspaceFixtures.spreadsheetMime],
            "a replace must drop the rows the new matrix no longer names"
        )
    }

    /// A failed refresh is not latched. An account whose first `about.get` hit a rate limit would
    /// otherwise never learn its export set for the rest of the session, and Export Copy would be
    /// absent from every menu until the extension restarted.
    func testAFailedRefreshIsRetriedRatherThanRemembered() async throws {
        let (store, _) = try WorkspaceFixtures.makeStore()
        defer { store.close() }
        let client = RecordingDriveClient()
        client.exportFormatsFailure = .rateLimited(status: 429, detail: "slow down")

        let refresh = ExportFormatRefresh(
            domainId: WorkspaceFixtures.domainId,
            store: store,
            client: client
        )
        do {
            try await refresh.refreshIfNeeded()
            XCTFail("the failure must reach the caller")
        } catch {}

        client.exportFormatsFailure = nil
        client.exportFormats = WorkspaceFixtures.exportMatrix
        try await refresh.refreshIfNeeded()
        XCTAssertEqual(client.snapshot().exportFormatsRequests, 2)
        let catalog = try await refresh.catalog()
        XCTAssertTrue(catalog.canExport(mimeType: WorkspaceFixtures.documentMime))
    }

    // MARK: - Clause 17

    /// Family → extension per MIME type, with the PDF fallback where the family has no member.
    func testTheDefaultTargetResolvesTheFamilyPerMimeTypeAndFallsBackToPdf() {
        let catalog = ExportFormatCatalog(formats: WorkspaceFixtures.exportMatrix)

        XCTAssertEqual(
            catalog.defaultTarget(
                forMimeType: WorkspaceFixtures.documentMime,
                family: .microsoftOffice
            )?.fileExtension,
            "docx"
        )
        XCTAssertEqual(
            catalog.defaultTarget(
                forMimeType: WorkspaceFixtures.spreadsheetMime,
                family: .microsoftOffice
            )?.fileExtension,
            "xlsx"
        )
        // Markdown is documents only — a Sheet falls back to PDF rather than offering `.md`.
        XCTAssertEqual(
            catalog.defaultTarget(
                forMimeType: WorkspaceFixtures.spreadsheetMime,
                family: .markdown
            )?.fileExtension,
            "pdf"
        )
        // A Drawing has no Office member at all.
        XCTAssertEqual(
            catalog.defaultTarget(
                forMimeType: WorkspaceFixtures.drawingMime,
                family: .microsoftOffice
            )?.fileExtension,
            "pdf"
        )
        // And a type Drive reports nothing for has no target — the action was never offered.
        XCTAssertNil(
            catalog.defaultTarget(forMimeType: WorkspaceFixtures.videoMime, family: .pdf)
        )
    }

    /// The sheet lists Drive's **full** reported set for the type, not the four the mock draws,
    /// and the lossy targets carry their note inline.
    func testTheSheetListsDrivesFullSetWithInlineLossyNotes() {
        let catalog = ExportFormatCatalog(formats: WorkspaceFixtures.exportMatrix)

        let documentTargets = catalog.targets(forMimeType: WorkspaceFixtures.documentMime)
        XCTAssertEqual(
            Set(documentTargets.map(\.fileExtension)),
            ["docx", "pdf", "md", "txt"]
        )
        XCTAssertTrue(documentTargets.allSatisfy { $0.lossyNote == nil })

        let sheetTargets = catalog.targets(forMimeType: WorkspaceFixtures.spreadsheetMime)
        XCTAssertEqual(
            sheetTargets.first { $0.fileExtension == "csv" }?.lossyNote,
            "First sheet only"
        )

        let drawingTargets = catalog.targets(forMimeType: WorkspaceFixtures.drawingMime)
        XCTAssertEqual(
            drawingTargets.first { $0.fileExtension == "png" }?.lossyNote,
            "First slide only"
        )

        // The order is the catalogue's, not `about.get`'s, so the sheet reads the same on every
        // account and every run.
        XCTAssertEqual(
            catalog.targets(forMimeType: WorkspaceFixtures.documentMime).map(\.fileExtension),
            ExportFormatCatalog(
                formats: [
                    WorkspaceFixtures.documentMime:
                        WorkspaceFixtures.exportMatrix[WorkspaceFixtures.documentMime]!.reversed()
                ]
            )
            .targets(forMimeType: WorkspaceFixtures.documentMime).map(\.fileExtension)
        )
    }

    // MARK: - Clause 18 — the ceiling

    /// The acceptance criterion: one byte over leaves no file and returns the specific message.
    func testAStreamOneBytePastTheCeilingIsAbortedAndLeavesNothingBehind() async throws {
        let destination = try WorkspaceFixtures.makeDirectory("over")
            .appendingPathComponent("Quarterly plan.docx")
        let transport = ScriptedExportDownloader(
            .body(totalBytes: ExportSizeGuard.byteCeiling + 1, chunkBytes: 64 * 1024)
        )
        let session = ExportSession(transport: transport, accessToken: { "token" })

        let outcome = await session.export(
            fileId: "doc-1",
            resourceKey: nil,
            exportMimeType: WorkspaceFixtures.docx,
            to: destination
        )

        XCTAssertEqual(outcome, .exceededExportLimit)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destination.path),
            "the partial file must be gone before the outcome is reported"
        )
    }

    /// **The guard is a guard, not a post-mortem.** One byte over cannot show that: the overrun
    /// lands on the last chunk's callback, so there is nothing left to cancel and a mapper that
    /// only inspected the finished file would pass. A document well past the ceiling is what
    /// separates the two — the transport must stop short rather than deliver the whole body and
    /// then be told it was too big.
    func testAStreamWellPastTheCeilingIsCancelledMidTransfer() async throws {
        let destination = try WorkspaceFixtures.makeDirectory("far-over")
            .appendingPathComponent("Quarterly plan.docx")
        let total = ExportSizeGuard.byteCeiling * 3
        let transport = ScriptedExportDownloader(.body(totalBytes: total, chunkBytes: 64 * 1024))
        let session = ExportSession(transport: transport, accessToken: { "token" })

        let outcome = await session.export(
            fileId: "doc-1",
            resourceKey: nil,
            exportMimeType: WorkspaceFixtures.docx,
            to: destination
        )

        XCTAssertEqual(outcome, .exceededExportLimit)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertLessThan(
            transport.bytesDelivered,
            total,
            "the stream was allowed to run to completion — the ceiling did not cancel anything"
        )
        // And it stopped close to the ceiling rather than at some arbitrary point.
        XCTAssertLessThan(transport.bytesDelivered, ExportSizeGuard.byteCeiling + 1_000_000)
    }

    /// Exactly at the ceiling is inside it. The criterion is written against one byte *past*
    /// 10,000,000, and no criterion may depend on the band between the two readings of "10 MB".
    func testADocumentExactlyAtTheCeilingSucceeds() async throws {
        let destination = try WorkspaceFixtures.makeDirectory("exact")
            .appendingPathComponent("Quarterly plan.pdf")
        let transport = ScriptedExportDownloader(
            .body(totalBytes: ExportSizeGuard.byteCeiling, chunkBytes: 1024 * 1024)
        )
        let session = ExportSession(transport: transport, accessToken: { "token" })

        let outcome = await session.export(
            fileId: "doc-1",
            resourceKey: nil,
            exportMimeType: "application/pdf",
            to: destination
        )
        XCTAssertEqual(outcome, .completed(url: destination, byteCount: ExportSizeGuard.byteCeiling))
        XCTAssertEqual(ExportSizeGuard.byteCeiling, 10_000_000, "Q8 — decimal, decided")
    }

    /// The three cases, and **the third is the one that matters**: without a 500 in the table, a
    /// mapper that returned the 10 MB message for everything would pass.
    func testTheThreeFailureCasesAreTold() async throws {
        let directory = try WorkspaceFixtures.makeDirectory("errors")
        let session = { (outcome: ScriptedExportDownloader.Outcome) in
            ExportSession(
                transport: ScriptedExportDownloader(outcome),
                accessToken: { "token" }
            )
        }

        let sizeRejection = await session(
            .status(403, body: WorkspaceFixtures.driveErrorBody(reason: "exportSizeLimitExceeded"))
        )
        .export(
            fileId: "d",
            resourceKey: nil,
            exportMimeType: WorkspaceFixtures.docx,
            to: directory.appendingPathComponent("a.docx")
        )
        XCTAssertEqual(sizeRejection, .exceededExportLimit)

        // A permission 403 is the same status and the opposite answer — it must not borrow the
        // 10 MB message.
        let permission = await session(
            .status(403, body: WorkspaceFixtures.driveErrorBody(reason: "insufficientFilePermissions"))
        )
        .export(
            fileId: "d",
            resourceKey: nil,
            exportMimeType: WorkspaceFixtures.docx,
            to: directory.appendingPathComponent("b.docx")
        )
        guard case let .failed(status, _) = permission else {
            return XCTFail("a permission 403 must be the generic failure, not the ceiling")
        }
        XCTAssertEqual(status, 403)

        let serverError = await session(
            .status(500, body: Data("{}".utf8))
        )
        .export(
            fileId: "d",
            resourceKey: nil,
            exportMimeType: WorkspaceFixtures.docx,
            to: directory.appendingPathComponent("c.docx")
        )
        guard case let .failed(serverStatus, _) = serverError else {
            return XCTFail("a 500 must be the generic transfer failure")
        }
        XCTAssertEqual(serverStatus, 500)
    }

    // MARK: - Clause 19 and 20 — where it lands, and what it is

    /// Q3: outside the domain, defaulting to Downloads, and **zero** Drive uploads. The withdrawn
    /// same-folder criterion would have made every export an SCR-0007 `createItem` against the
    /// 750 GB/day budget and a shared folder the user may not be able to write to.
    func testAnExportLandsInTheInjectedDownloadsDirectoryLockedAndUploadsNothing() async throws {
        let downloads = try WorkspaceFixtures.makeDirectory("downloads")
        let destination = downloads.appendingPathComponent("Quarterly plan.docx")
        let transport = ScriptedExportDownloader(
            .body(totalBytes: 1_400_000, chunkBytes: 64 * 1024)
        )
        let client = RecordingDriveClient()
        let session = ExportSession(transport: transport, accessToken: { "token" })

        let outcome = await session.export(
            fileId: "doc-1",
            resourceKey: nil,
            exportMimeType: WorkspaceFixtures.docx,
            to: destination
        )

        XCTAssertEqual(outcome, .completed(url: destination, byteCount: 1_400_000))
        XCTAssertEqual(destination.deletingLastPathComponent(), downloads)

        // Clause 20 — a Finder-level read-only marking, persisted on the file itself rather than
        // as domain state, which is why the decision that it lands outside the domain means no
        // schema column is needed for provenance.
        let values = try destination.resourceValues(forKeys: [.isUserImmutableKey])
        XCTAssertEqual(values.isUserImmutable, true)

        // The export path issues no Drive write of any kind.
        let recorded = client.snapshot()
        XCTAssertEqual(recorded.fileListRequests.count, 0)
        XCTAssertEqual(recorded.fileGetRequests.count, 0)
        XCTAssertEqual(transport.requests.count, 1)
    }

    /// Clause 18's resource key. **This is the failure that hides:** `webViewLink` embeds the key,
    /// so open-in-browser keeps working while export fails, and the two fail independently.
    func testEveryExportSendsTheResourceKeyWhenThereIsOneAndOmitsTheHeaderWhenThereIsNot() async throws {
        let directory = try WorkspaceFixtures.makeDirectory("keys")

        let withKey = ScriptedExportDownloader(.body(totalBytes: 8, chunkBytes: 8))
        _ = await ExportSession(transport: withKey, accessToken: { "token" }).export(
            fileId: "doc-1",
            resourceKey: "rk-1",
            exportMimeType: WorkspaceFixtures.docx,
            to: directory.appendingPathComponent("with.docx")
        )
        XCTAssertEqual(
            withKey.requests.first?.headers["X-Goog-Drive-Resource-Keys"],
            "doc-1/rk-1"
        )

        let withoutKey = ScriptedExportDownloader(.body(totalBytes: 8, chunkBytes: 8))
        _ = await ExportSession(transport: withoutKey, accessToken: { "token" }).export(
            fileId: "doc-1",
            resourceKey: nil,
            exportMimeType: WorkspaceFixtures.docx,
            to: directory.appendingPathComponent("without.docx")
        )
        XCTAssertNil(
            withoutKey.requests.first?.headers["X-Goog-Drive-Resource-Keys"],
            "the header is omitted entirely, never sent as `fileId/`"
        )

        // And an empty key is an absent key, not a `fileId/` with nothing after the slash.
        let emptyKey = ScriptedExportDownloader(.body(totalBytes: 8, chunkBytes: 8))
        _ = await ExportSession(transport: emptyKey, accessToken: { "token" }).export(
            fileId: "doc-1",
            resourceKey: "",
            exportMimeType: WorkspaceFixtures.docx,
            to: directory.appendingPathComponent("empty.docx")
        )
        XCTAssertNil(emptyKey.requests.first?.headers["X-Goog-Drive-Resource-Keys"])
    }

    func testTheExportRequestNamesTheFormatAndSupportsAllDrives() {
        let session = ExportSession(
            transport: ScriptedExportDownloader(.body(totalBytes: 1, chunkBytes: 1)),
            accessToken: { "token" }
        )
        let url = session.exportURL(fileId: "doc-1", exportMimeType: WorkspaceFixtures.docx)
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        XCTAssertTrue(url.path.hasSuffix("/files/doc-1/export"))
        XCTAssertEqual(
            components?.queryItems?.first { $0.name == "mimeType" }?.value,
            WorkspaceFixtures.docx
        )
        XCTAssertEqual(
            components?.queryItems?.first { $0.name == "supportsAllDrives" }?.value,
            "true"
        )
    }
}
