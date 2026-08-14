import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// The SCR-0005 schema additions, at the store level: the reason column, the journal's retention
/// boundary, and the tombstone guard reaching the new tables.
final class EnumerationSchemaTests: StoreTestCase {
    /// The reason vocabulary is constrained in the schema, not only in Swift. A raw `db.execute`
    /// inside a `writeSyncState` block bypasses the enum, and a typo that reached the column would
    /// make an item a permanent working-set member no feature could ever clear.
    func testAnUnknownWorkingSetReasonIsRejectedByTheSchema() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        XCTAssertThrowsError(
            try fixture.extensionStore.store.writeSyncState("bad-reason") { db in
                try db.execute(
                    sql: """
                        INSERT INTO working_set_membership (domain_id, file_id, reason, added_at)
                        VALUES (?, ?, ?, ?)
                        """,
                    arguments: [TestData.domain, "f1", "matrialized", Date()]
                )
            }
        )

        // The control: a real reason goes in, so the rejection above is the CHECK and not a
        // broken insert.
        XCTAssertNoThrow(
            try fixture.extensionStore.addWorkingSetReason(
                domainId: TestData.domain,
                fileId: "f1",
                reason: .materialized
            )
        )
    }

    /// An anchor older than the retained window is genuinely unanswerable, and the boundary has to
    /// be the same comparison for both ways a window closes: the journal being pruned, and clause
    /// 17 discarding a rejected token.
    func testDiscardingATokenMovesTheRetentionBoundaryPastEveryOutstandingAnchor() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let store = fixture.extensionStore!

        try store.persistChangeLogToken(domainId: TestData.domain, scope: "changes:myDrive", cursor: "t")
        let generation = try store.applyEnumerationDelta(
            EnumerationDelta(
                domainId: TestData.domain,
                upserts: [TestData.item(fileId: "f1")]
            )
        )
        let statusBefore = try XCTUnwrap(try store.syncStatus(domainId: TestData.domain))
        XCTAssertEqual(statusBefore.anchorGeneration, generation)
        XCTAssertLessThan(
            statusBefore.oldestRetainedGeneration,
            generation,
            "an anchor handed out now must still be answerable"
        )

        let after = try store.discardChangeLogToken(domainId: TestData.domain, scope: "changes:myDrive")
        let statusAfter = try XCTUnwrap(try store.syncStatus(domainId: TestData.domain))
        XCTAssertEqual(statusAfter.oldestRetainedGeneration, after)
        XCTAssertGreaterThan(
            statusAfter.oldestRetainedGeneration,
            generation,
            "every anchor handed out before the discard is now strictly below the boundary"
        )
        XCTAssertNil(
            try store.anchor(domainId: TestData.domain, scope: "changes:myDrive"),
            "the rejected token is gone, not merely marked"
        )
        XCTAssertNotNil(
            try store.item(domainId: TestData.domain, fileId: "f1"),
            "item rows survive a discard and are reconciled by the re-enumeration"
        )
    }

    /// A batch that came from an enumeration is not a change anybody is behind on, so it must not
    /// journal and must not advance the generation — otherwise a first sync writes a second row
    /// per item and hands the system a fresh anchor for every page.
    func testAnEnumerationSourcedBatchWritesNoJournalAndDoesNotAdvanceTheGeneration() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let store = fixture.extensionStore!

        let first = try store.applyEnumerationDelta(
            EnumerationDelta(
                domainId: TestData.domain,
                upserts: [TestData.item(fileId: "f1")],
                recordsJournalEntries: false
            )
        )
        XCTAssertEqual(first, 0, "an enumeration batch leaves the generation where it was")
        XCTAssertTrue(
            try store.changeJournalPage(domainId: TestData.domain, afterGeneration: 0, limit: 10)
                .isEmpty
        )
        XCTAssertNotNil(try store.item(domainId: TestData.domain, fileId: "f1"), "the row still lands")

        let second = try store.applyEnumerationDelta(
            EnumerationDelta(
                domainId: TestData.domain,
                upserts: [TestData.item(fileId: "f2")]
            )
        )
        XCTAssertEqual(second, 1, "a delta batch does advance it")
        XCTAssertEqual(
            try store.changeJournalPage(domainId: TestData.domain, afterGeneration: 0, limit: 10)
                .map(\.fileId),
            ["f2"]
        )
    }

    /// R4a reaches the new tables. A late write from a dying extension instance must not resurrect
    /// working-set membership, journal rows or page cursors after a purge.
    func testTheTombstoneGuardCoversEverySCR0005Table() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let store = fixture.extensionStore!

        try store.addWorkingSetReason(domainId: TestData.domain, fileId: "f1", reason: .materialized)
        try store.upsertPageCursor(
            PageCursorRecord(domainId: TestData.domain, cursorKey: "k", driveCursor: "c")
        )
        try store.applyEnumerationDelta(
            EnumerationDelta(domainId: TestData.domain, upserts: [TestData.item(fileId: "f1")])
        )

        try fixture.hostStore.purgeDomain(TestData.domain)

        for table in ["working_set_membership", "change_journal", "page_cursors", "sync_status"] {
            let remaining = try fixture.hostStore.store.read { db in
                try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM \(table) WHERE domain_id = ?",
                    arguments: [TestData.domain]
                ) ?? -1
            }
            XCTAssertEqual(remaining, 0, "\(table) survived the purge")
        }

        // The late writer, after the purge.
        XCTAssertThrowsError(
            try store.addWorkingSetReason(
                domainId: TestData.domain,
                fileId: "f1",
                reason: .materialized
            )
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .domainTombstoned(operation: "addWorkingSetReason")
            )
        }
        XCTAssertThrowsError(
            try store.upsertPageCursor(
                PageCursorRecord(domainId: TestData.domain, cursorKey: "k2", driveCursor: "c2")
            )
        )
    }

    /// `sync_settings` is deliberately *not* tombstone-guarded — it holds user intent, like
    /// `commands` — but it is still purged. Both halves matter, so both are asserted.
    func testSettingsArePurgedButNotTombstoneGuarded() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.extensionStore.setPollInterval(domainId: TestData.domain, seconds: 15)
        try fixture.hostStore.purgeDomain(TestData.domain)

        XCTAssertEqual(
            try fixture.hostStore.syncSettings(domainId: TestData.domain).pollIntervalSeconds,
            SyncSettings.defaultPollIntervalSeconds,
            "the row was purged, so the read falls back to the default"
        )
        XCTAssertNoThrow(
            try fixture.extensionStore.setPollInterval(domainId: TestData.domain, seconds: 30),
            "a setting is intent, not sync state, so the tombstone does not reject it"
        )
        XCTAssertFalse(StoreLayout.tombstoneGuardedTables.contains("sync_settings"))
        XCTAssertTrue(StoreLayout.domainScopedTables.contains("sync_settings"))
    }

    /// The consolidated field table from `spec-SCR-0001` has to exist as columns, or every spec
    /// that depends on one silently reads null.
    func testTheItemRowCarriesEveryColumnTheConsolidatedTableNames() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let columns = try fixture.hostStore.store.read { db in
            try db.columns(in: "items").map(\.name)
        }
        for column in [
            "drive_id", "resource_key", "web_view_link", "thumbnail_link", "thumbnail_version",
            "has_thumbnail", "is_shared", "is_owned_by_me", "metadata_version",
        ] {
            XCTAssertTrue(columns.contains(column), "items is missing `\(column)`")
        }
    }
}
