import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Clauses 8, 13 and 15 — Keep Offline on a selection that contains things with no bytes.
final class OfflineSelectionTests: XCTestCase {
    /// The acceptance criterion, verbatim: pinning a folder containing 3 Docs and 2 PDFs
    /// downloads 2 items and reports 3 skipped.
    func testAFolderOfThreeDocsAndTwoPdfsDownloadsTwoAndReportsThreeSkipped() {
        let plan = OfflineSelectionPlan.plan(
            for: [
                WorkspaceFixtures.row(fileId: "d1", name: "Quarterly plan.gdoc"),
                WorkspaceFixtures.row(
                    fileId: "d2",
                    name: "Budget 2026.gsheet",
                    mimeType: WorkspaceFixtures.spreadsheetMime
                ),
                WorkspaceFixtures.row(
                    fileId: "d3",
                    name: "Kickoff.gslides",
                    mimeType: WorkspaceFixtures.presentationMime
                ),
                WorkspaceFixtures.row(
                    fileId: "p1",
                    name: "report.pdf",
                    mimeType: "application/pdf",
                    webViewLink: nil,
                    thumbnailVersion: nil,
                    remoteSize: 1_000
                ),
                WorkspaceFixtures.row(
                    fileId: "p2",
                    name: "notes.pdf",
                    mimeType: "application/pdf",
                    webViewLink: nil,
                    thumbnailVersion: nil,
                    remoteSize: 2_400
                ),
            ]
        )

        XCTAssertEqual(plan.downloadable.map(\.fileId), ["p1", "p2"])
        XCTAssertEqual(plan.skippedCount, 3)
        XCTAssertEqual(plan.skipped.map(\.fileId), ["d1", "d2", "d3"])
        XCTAssertFalse(plan.isExplanationOnly, "there are real files to fetch here")

        // Clause 8 — the pre-flight total excludes the Workspace members entirely and is never
        // padded with the byte length of a JSON link.
        XCTAssertEqual(plan.byteTotal, 3_400)

        // Clause 13/15 — **named**, not counted away, and named as Finder shows them rather than
        // with the stub extension clause 7 hides.
        XCTAssertEqual(
            plan.skipped.map(\.displayName),
            ["Quarterly plan", "Budget 2026", "Kickoff"]
        )
    }

    /// Clause 13's Workspace-only selection. **The action is shown and downloads nothing** — this
    /// is where the plan carries something to explain rather than being empty.
    ///
    /// An earlier acceptance criterion had the predicate match nothing so the action vanished.
    /// SCR-0010 R10 overrides that, and clause 13 was rewritten to follow it: an action that
    /// silently disappears teaches the user nothing, where one that appears and explains itself is
    /// the row's whole point.
    func testAWorkspaceOnlySelectionPlansZeroDownloadsAndSomethingToSay() {
        let plan = OfflineSelectionPlan.plan(
            for: [
                WorkspaceFixtures.row(fileId: "d1", name: "Quarterly plan.gdoc"),
                WorkspaceFixtures.row(
                    fileId: "d2",
                    name: "Budget 2026.gsheet",
                    mimeType: WorkspaceFixtures.spreadsheetMime
                ),
            ]
        )
        XCTAssertTrue(plan.downloadable.isEmpty)
        XCTAssertEqual(plan.byteTotal, 0)
        XCTAssertTrue(plan.isExplanationOnly)
        XCTAssertEqual(plan.skippedCount, 2)
    }

    /// The negative control: a selection with no Workspace member is not an explanation, and
    /// nothing about it changes.
    func testABinaryOnlySelectionIsUntouched() {
        let plan = OfflineSelectionPlan.plan(
            for: [
                WorkspaceFixtures.row(
                    fileId: "p1",
                    name: "report.pdf",
                    mimeType: "application/pdf",
                    webViewLink: nil,
                    thumbnailVersion: nil,
                    remoteSize: 5
                )
            ]
        )
        XCTAssertEqual(plan.downloadable.count, 1)
        XCTAssertEqual(plan.skippedCount, 0)
        XCTAssertFalse(plan.isExplanationOnly)
        XCTAssertEqual(plan.byteTotal, 5)
    }

    /// A shortcut resolving to a binary blob remains pinnable in the ordinary way — the criterion
    /// says so explicitly, and clause 1's exclusion of `vnd.google-apps.shortcut` is what makes it
    /// true without a second rule.
    func testAShortcutIsNotTreatedAsWorkspaceNative() {
        let plan = OfflineSelectionPlan.plan(
            for: [
                WorkspaceFixtures.row(
                    fileId: "sc-1",
                    name: "A shortcut",
                    mimeType: DriveMimeType.shortcut,
                    webViewLink: nil,
                    thumbnailVersion: nil,
                    remoteSize: 12,
                    isShortcut: true,
                    shortcutTargetId: "target-1"
                )
            ]
        )
        XCTAssertEqual(plan.downloadable.map(\.fileId), ["sc-1"])
        XCTAssertEqual(plan.skippedCount, 0)
    }

    /// Classification is read from the row's `mimeType`, not from `isWorkspaceDoc`. A plan that
    /// trusted the flag would silently pass a row written by an older enumeration that never set
    /// it — and that row would then be scheduled for a download of bytes that do not exist.
    func testTheFlagIsNotTrustedInPlaceOfTheMimeType() {
        var row = WorkspaceFixtures.row(fileId: "d1")
        row.isWorkspaceDoc = false
        let plan = OfflineSelectionPlan.plan(for: [row])
        XCTAssertEqual(plan.skippedCount, 1)
        XCTAssertTrue(plan.downloadable.isEmpty)
    }
}
