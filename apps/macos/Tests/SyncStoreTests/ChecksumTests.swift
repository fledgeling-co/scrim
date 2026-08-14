import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// AC12 and R6 — a Workspace-native document carries no checksums, and a null checksum is never
/// a corruption signal.
///
/// Docs Editors files carry no `md5Checksum` ("only applicable to files with binary content"), no
/// `sha256Checksum` (excluded for "Docs Editors or shortcut files") and no `headRevisionId`
/// ("currently only available for files with binary content") — Drive v3 `files` reference via
/// `claude-local.md` §2.4.
///
/// The consumers of checksums live in the transfer and conflict engines, which are out of scope
/// here; R6's obligation that they not read null as corruption is carried forward to SCR-0005 and
/// the conflict feature and cannot be discharged in this module.
final class ChecksumTests: StoreTestCase {
    func testWorkspaceDocumentRoundTripsWithNullChecksums() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let doc = TestData.workspaceDoc(fileId: "doc-1")
        XCTAssertNil(doc.md5Checksum)
        XCTAssertNil(doc.sha256Checksum)

        XCTAssertNoThrow(try fixture.extensionStore.upsertItems([doc]))

        let readBack = try XCTUnwrap(try fixture.hostStore.item(domainId: TestData.domain, fileId: "doc-1"))
        XCTAssertNil(readBack.md5Checksum)
        XCTAssertNil(readBack.sha256Checksum)
        XCTAssertTrue(readBack.isWorkspaceDoc)

        // And through the paged read, which is the enumeration-facing path.
        let page = try fixture.hostStore.itemPage(
            domainId: TestData.domain,
            parentId: nil,
            after: nil,
            limit: 10
        )
        XCTAssertEqual(page.filter { $0.md5Checksum == nil }.map(\.fileId), ["doc-1"])
    }

    /// The schema itself must accept null: no `NOT NULL`, and no `CHECK` that would reject one.
    func testChecksumColumnsAreNullableAndUnconstrained() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.extensionStore.store.read { db in
            let columns = try db.columns(in: "items")
            for name in ["md5_checksum", "sha256_checksum"] {
                let column = try XCTUnwrap(columns.first { $0.name == name })
                XCTAssertFalse(column.isNotNull, "\(name) must be nullable (AC12)")
            }

            let ddl = try XCTUnwrap(
                try String.fetchOne(
                    db,
                    sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'items'"
                )
            )
            // Match the CHECK *keyword*, not the substring — "md5_checksum" contains "check".
            let checkConstraint = try NSRegularExpression(
                pattern: #"\bCHECK\s*\("#,
                options: [.caseInsensitive]
            )
            XCTAssertEqual(
                checkConstraint.numberOfMatches(
                    in: ddl,
                    range: NSRange(ddl.startIndex..., in: ddl)
                ),
                0,
                "no CHECK constraint may reject a null checksum (AC12): \(ddl)"
            )
        }

        // Direct proof rather than inference from the DDL: a null on both columns inserts.
        XCTAssertNoThrow(
            try fixture.extensionStore.upsertItems([
                TestData.item(fileId: "null-both", md5Checksum: nil, sha256Checksum: nil)
            ])
        )
    }

    /// The store exposes no API that returns "checksum mismatch" for a null input (AC12).
    func testNullChecksumComparesByContentVersionRatherThanReportingAMismatch() {
        let workspaceDoc = TestData.workspaceDoc(fileId: "doc-1")

        XCTAssertEqual(
            ContentComparison.compare(
                item: workspaceDoc,
                remoteMd5Checksum: nil,
                remoteContentVersion: workspaceDoc.contentVersion
            ),
            .comparedByContentVersion(matches: true)
        )
        XCTAssertEqual(
            ContentComparison.compare(
                item: workspaceDoc,
                remoteMd5Checksum: nil,
                remoteContentVersion: "cv-2"
            ),
            .comparedByContentVersion(matches: false),
            "a differing content version is a difference, not corruption"
        )
        // One side missing is still not a mismatch.
        XCTAssertEqual(
            ContentComparison.compare(
                localChecksum: nil,
                remoteChecksum: "abc",
                localContentVersion: "cv-1",
                remoteContentVersion: "cv-1"
            ),
            .comparedByContentVersion(matches: true)
        )

        // A real mismatch is still reportable when both sides actually have a checksum.
        XCTAssertEqual(
            ContentComparison.compare(
                localChecksum: "abc",
                remoteChecksum: "def",
                localContentVersion: "cv-1",
                remoteContentVersion: "cv-2"
            ),
            .checksumsDiffer
        )
        XCTAssertEqual(
            ContentComparison.compare(
                localChecksum: "abc",
                remoteChecksum: "abc",
                localContentVersion: "cv-1",
                remoteContentVersion: "cv-1"
            ),
            .checksumsMatch
        )
    }

    /// R11 — the conflict schema has no representation for "resolved by discarding a side".
    /// Both versions survive; the user deletes one (`DESIGN.md`).
    func testConflictResolutionCannotDiscardASide() throws {
        let discardVocabulary = ["discard", "overwrit", "delete", "drop", "loselocal", "loseremote"]
        for resolution in ConflictResolution.allCases {
            let lowered = resolution.rawValue.lowercased()
            for term in discardVocabulary {
                XCTAssertFalse(
                    lowered.contains(term),
                    "'\(resolution.rawValue)' reads as discarding a side, which R11 forbids"
                )
            }
        }

        let fixture = try makeFixture()
        defer { fixture.close() }

        let conflict = try fixture.extensionStore.recordConflict(
            Conflict(
                domainId: TestData.domain,
                localFileId: "file-1",
                localDisplayName: "report.docx",
                remoteFileId: "file-2",
                remoteDisplayName: "report (conflicted copy).docx"
            )
        )
        let id = try XCTUnwrap(conflict.id)
        try fixture.extensionStore.resolveConflict(id: id, resolution: .bothPresented)

        let rows = try fixture.hostStore.conflictPage(
            domainId: TestData.domain,
            after: nil,
            limit: 10
        )
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.resolution, .bothPresented)
        XCTAssertEqual(row.localFileId, "file-1")
        XCTAssertEqual(row.remoteFileId, "file-2", "both surviving sides are carried (R11)")
    }
}
