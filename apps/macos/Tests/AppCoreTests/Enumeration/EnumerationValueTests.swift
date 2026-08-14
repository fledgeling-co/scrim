import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// The pure layer: identity, names, canonical parent, versions and the anchor/page encodings.
/// Everything here runs with no store, no network and no framework type.
final class EnumerationValueTests: XCTestCase {
    // MARK: - Clause 3 / 4

    func testIdentifierRoundTripsAndCarriesTheDriveScope() throws {
        let mine = try XCTUnwrap(
            DriveItemIdentifier(domainIdentifier: "dom", driveId: nil, fileId: "file-1")
        )
        XCTAssertEqual(mine.rawValue, "gdrive:dom:myDrive:file-1")
        XCTAssertNil(mine.sharedDriveId)
        XCTAssertEqual(DriveItemIdentifier(rawValue: mine.rawValue), mine)

        let shared = try XCTUnwrap(
            DriveItemIdentifier(domainIdentifier: "dom", driveId: "drv", fileId: "file-1")
        )
        XCTAssertEqual(shared.sharedDriveId, "drv")
        XCTAssertNotEqual(
            shared.rawValue,
            mine.rawValue,
            "the same fileId in a shared drive and in My Drive must not be one identifier"
        )
    }

    /// The separator is `:`, so a component carrying one would parse back into different
    /// components than it was built from — silently.
    func testIdentifierRefusesComponentsThatWouldNotRoundTrip() {
        XCTAssertNil(DriveItemIdentifier(domainIdentifier: "a:b", driveId: nil, fileId: "f"))
        XCTAssertNil(DriveItemIdentifier(domainIdentifier: "a", driveId: nil, fileId: "f/g"))
        XCTAssertNil(DriveItemIdentifier(domainIdentifier: "", driveId: nil, fileId: "f"))
        XCTAssertNil(DriveItemIdentifier(rawValue: "gdrive:a:b"))
        XCTAssertNil(DriveItemIdentifier(rawValue: "other:a:b:c"))
    }

    // MARK: - AC9 (clause 6)

    func testCaseCollidingSiblingsGetDistinctDeterministicNames() {
        let siblings = [
            NameDisambiguator.Sibling(fileId: "b-second", name: "report.pdf"),
            NameDisambiguator.Sibling(fileId: "a-first", name: "Report.pdf"),
        ]
        let assigned = NameDisambiguator.assign(siblings)
        XCTAssertEqual(assigned["a-first"], "Report.pdf", "the lowest fileId keeps its name")
        XCTAssertEqual(assigned["b-second"], "report (2).pdf")
        XCTAssertEqual(Set(assigned.values).count, 2, "no two siblings may share a name")

        // Determinism is the part that matters, not distinctness: a scheme that hands out
        // different names on a second machine renames files under the user. Re-running with the
        // input in the opposite order stands in for "a different enumeration order".
        let reversed = NameDisambiguator.assign(siblings.reversed())
        XCTAssertEqual(assigned, reversed)
    }

    /// The hole a naive implementation leaves: the generated name lands on a real sibling.
    func testAGeneratedNameNeverCollidesWithARealSibling() {
        let assigned = NameDisambiguator.assign(
            [
                NameDisambiguator.Sibling(fileId: "a", name: "Report.pdf"),
                NameDisambiguator.Sibling(fileId: "b", name: "report.pdf"),
                NameDisambiguator.Sibling(fileId: "c", name: "Report (2).pdf"),
            ]
        )
        XCTAssertEqual(assigned["a"], "Report.pdf")
        XCTAssertEqual(assigned["c"], "Report (2).pdf")
        XCTAssertEqual(
            assigned["b"],
            "report (3).pdf",
            "(2) is taken by a real file, so the counter must move past it"
        )
        XCTAssertEqual(Set(assigned.values.map(NameDisambiguator.foldedKey)).count, 3)
    }

    func testExtensionSplitHandlesDotfilesAndDoubleExtensions() {
        XCTAssertEqual(NameDisambiguator.split(".gitignore").stem, ".gitignore")
        XCTAssertEqual(NameDisambiguator.split(".gitignore").ext, "")
        XCTAssertEqual(NameDisambiguator.split("archive.tar.gz").stem, "archive.tar")
        XCTAssertEqual(NameDisambiguator.split("archive.tar.gz").ext, ".gz")
        XCTAssertEqual(NameDisambiguator.split("plain").ext, "")
    }

    // MARK: - AC17 (clause 7)

    func testCanonicalParentIsTheLowestSortingParentByteWise() {
        XCTAssertEqual(CanonicalParent.choose(from: ["zeta", "Alpha", "beta"]), "Alpha")
        XCTAssertNil(CanonicalParent.choose(from: []))
        // Byte-wise, not Swift's Unicode collation: "Z" (0x5A) sorts before "a" (0x61), which a
        // locale-aware comparison would reverse.
        XCTAssertEqual(CanonicalParent.choose(from: ["a", "Z"]), "Z")
        XCTAssertTrue(ByteWiseOrder.lessThan("Z", "a"))
    }

    // MARK: - AC18 (clause 5)

    func testRenameMovesMetadataVersionAndLeavesContentVersionIdentical() {
        let before = EnumerationFixtures.file(id: "f1", name: "before.bin", version: 7)
        var after = before
        after.name = "after.bin"
        after.version = 8  // Drive's `version` moves on a rename.

        let a = ItemMapping.versions(for: before)
        let b = ItemMapping.versions(for: after)
        XCTAssertEqual(
            a.contentVersion,
            b.contentVersion,
            "a rename must not touch contentVersion, or the system redownloads the bytes"
        )
        XCTAssertNotEqual(a.metadataVersion, b.metadataVersion)
    }

    func testMoveMovesMetadataVersionAndLeavesContentVersionIdentical() {
        let before = EnumerationFixtures.file(id: "f1", name: "f.bin", parents: ["p1"])
        var after = before
        after.parents = ["p2"]

        XCTAssertEqual(
            ItemMapping.contentVersion(for: before),
            ItemMapping.contentVersion(for: after)
        )
        XCTAssertNotEqual(
            ItemMapping.metadataVersion(for: before),
            ItemMapping.metadataVersion(for: after),
            "clause 5 derives metadataVersion from `parents`, so a move must move it"
        )
    }

    /// Drive's `version` increments on every server-side change. If it reached `contentVersion`
    /// this assertion would fail — which is the whole reason clause 5 diverges from
    /// `openai-gpt56.md` §1.5.
    func testDriveVersionNeverReachesContentVersion() {
        let before = EnumerationFixtures.file(id: "f1", name: "f.bin", version: 1)
        var after = before
        after.version = 99
        XCTAssertEqual(
            ItemMapping.contentVersion(for: before),
            ItemMapping.contentVersion(for: after)
        )
    }

    /// SCR-0011 clause 10's exclusion, honoured here: a Workspace document's `contentVersion` must
    /// not move on `modifiedTime` or Drive `version`, and must move on `thumbnailVersion` — the
    /// input that tracks the document actually being edited.
    func testWorkspaceContentVersionExcludesModifiedTimeAndDriveVersion() {
        var doc = EnumerationFixtures.file(
            id: "doc1",
            name: "Notes",
            mimeType: "application/vnd.google-apps.document",
            md5: nil
        )
        doc.thumbnailVersion = "tv-1"
        let baseline = ItemMapping.contentVersion(for: doc)

        var churned = doc
        churned.modifiedTime = "2027-01-01T00:00:00.000Z"
        churned.version = 4_242
        XCTAssertEqual(ItemMapping.contentVersion(for: churned), baseline)

        var edited = doc
        edited.thumbnailVersion = "tv-2"
        XCTAssertNotEqual(
            ItemMapping.contentVersion(for: edited),
            baseline,
            "without thumbnailVersion macOS would hold the first preview of a Doc forever"
        )
    }

    /// `NSFileProviderItemVersion`: "Components are limited to 128 bytes in size."
    func testBothVersionComponentsStayInsideTheFrameworkLimit() {
        var file = EnumerationFixtures.file(id: "f", name: String(repeating: "n", count: 4_000))
        file.webViewLink = String(repeating: "u", count: 4_000)
        let versions = ItemMapping.versions(for: file)
        XCTAssertEqual(versions.contentVersion.count, 32)
        XCTAssertEqual(versions.metadataVersion.count, 32)
        XCTAssertLessThanOrEqual(versions.contentVersion.count, 128)
        XCTAssertLessThanOrEqual(versions.metadataVersion.count, 128)
    }

    /// A length-prefixed join, so no rearrangement of the same characters collides.
    func testDigestDoesNotCollideAcrossFieldBoundaries() {
        XCTAssertNotEqual(ItemMapping.digest(["a", "bc"]), ItemMapping.digest(["ab", "c"]))
    }

    // MARK: - AC13 (clauses 12, 18, 8)

    func testTheSyncAnchorIsFixedWidthAndWellInsideTheFiveHundredByteCap() throws {
        for generation in [Int64(0), 1, 4_294_967_296, Int64.max] {
            let data = EnumerationAnchor(generation: generation).data
            XCTAssertEqual(data.count, EnumerationAnchor.encodedByteCount)
            XCTAssertLessThanOrEqual(data.count, EnumerationAnchor.syncAnchorByteLimit)
            XCTAssertEqual(EnumerationAnchor(data: data)?.generation, generation)
        }
    }

    func testAnchorRejectsForeignBytesRatherThanReadingThemAsAGeneration() {
        XCTAssertNil(EnumerationAnchor(data: Data()))
        XCTAssertNil(EnumerationAnchor(data: Data(repeating: 0, count: 12)))
        XCTAssertNil(EnumerationAnchor(data: Data("SCR1".utf8)))
    }

    /// AC13's load-bearing half. Ten shared drives with maximum-length tokens is the case the
    /// generation key exists for: serialising the tokens themselves would be far past the cap, and
    /// an oversized anchor is treated as permanently expired **with no error reported**.
    func testTenSharedDrivesWithLongTokensStillFitBecauseTheAnchorCarriesNoTokens() {
        let longToken = String(repeating: "t", count: 512)
        let naive = Data(Array(repeating: longToken, count: 11).joined(separator: ",").utf8)
        XCTAssertGreaterThan(
            naive.count,
            EnumerationAnchor.syncAnchorByteLimit,
            "the test's own premise: eleven tokens really do exceed the cap"
        )
        let shipped = EnumerationAnchor(generation: 11).data
        XCTAssertLessThanOrEqual(shipped.count, EnumerationAnchor.syncAnchorByteLimit)
    }

    func testAnOversizedPageSpillsToTheStoreAndTravelsAsAFixedWidthKey() {
        let short = PageCursor.encode(driveToken: "abc123")
        XCTAssertNil(short.spillKey)
        XCTAssertLessThanOrEqual(short.page.count, PageCursor.pageByteLimit)
        XCTAssertEqual(PageCursor.decode(short.page), .inline("abc123"))

        let huge = String(repeating: "x", count: 4_000)
        let spilled = PageCursor.encode(driveToken: huge)
        XCTAssertNotNil(spilled.spillKey)
        XCTAssertEqual(spilled.page.count, PageCursor.spilledByteCount)
        XCTAssertLessThanOrEqual(spilled.page.count, PageCursor.pageByteLimit)
        XCTAssertEqual(PageCursor.decode(spilled.page), .spilled(key: spilled.spillKey!))
    }

    func testTheSystemsOwnInitialPagesAreRecognisedAsAStartRatherThanACursor() {
        XCTAssertTrue(PageCursor.isInitialPage(Data("NSFileProviderInitialPageSortedByName".utf8)))
        XCTAssertTrue(PageCursor.isInitialPage(Data()))
        XCTAssertFalse(PageCursor.isInitialPage(PageCursor.encode(driveToken: "t").page))
    }

    // MARK: - Change-log scopes (clause 14/18)

    func testEachChangeLogGetsItsOwnScopeAndTheUserLogCarriesNoDriveId() {
        XCTAssertNil(ChangeLogScope.userLog.driveId)
        XCTAssertEqual(ChangeLogScope.sharedDrive("drv").driveId, "drv")
        XCTAssertNotEqual(
            ChangeLogScope.userLog.storeScope,
            ChangeLogScope.sharedDrive("drv").storeScope
        )
        XCTAssertEqual(
            ChangeLogScope(storeScope: ChangeLogScope.sharedDrive("drv").storeScope),
            .sharedDrive("drv")
        )
        XCTAssertEqual(ChangeLogScope(storeScope: "changes:myDrive"), .userLog)
        XCTAssertNil(ChangeLogScope(storeScope: "root"))
    }

    // MARK: - Clause 9

    func testPageSizeTakesTheSuggestionClampedToDrivesMaximum() {
        XCTAssertEqual(DriveLimits.pageSize(suggested: 350), 350)
        XCTAssertEqual(DriveLimits.pageSize(suggested: 5_000), DriveLimits.maximumPageSize)
        // Both `suggestedPageSize` and `suggestedBatchSize` are `@optional`: absent and zero are
        // both "the observer offered none".
        XCTAssertEqual(DriveLimits.pageSize(suggested: nil), 200)
        XCTAssertEqual(DriveLimits.pageSize(suggested: 0), 200)
    }

    // MARK: - Clause 26

    func testTheFirstSyncEstimateIsDerivedAndIsNullUntilSomethingHasBeenEnumerated() {
        XCTAssertNil(
            FirstSyncEstimate.total(
                recordsEnumerated: 0,
                containersKnown: 10,
                containersEnumerated: 0
            )
        )
        // A quarter of the known containers hold 1,000 records, so the whole is about 4,000.
        XCTAssertEqual(
            FirstSyncEstimate.total(
                recordsEnumerated: 1_000,
                containersKnown: 8,
                containersEnumerated: 2
            ),
            4_000
        )
        // Everything enumerated: the count is the total and no longer an extrapolation.
        XCTAssertEqual(
            FirstSyncEstimate.total(
                recordsEnumerated: 42,
                containersKnown: 3,
                containersEnumerated: 3
            ),
            42
        )
    }
}
