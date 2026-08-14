import Foundation
import XCTest

@testable import SyncStore

/// R4a — `purgeDomain(_:)`, the one host-role write to the sync-state tables.
///
/// The criterion this suite exists for: *given rows for domains A and B and an extension-role
/// writer still committing A's items, `purgeDomain(A)` ends with zero A rows **and** a tombstone
/// that rejects a subsequent A insert, while B is untouched.* Everything else here is the
/// scaffolding that makes that assertion mean something.
final class DomainPurgeTests: StoreTestCase {
    private func seed(_ fixture: StoreFixture, domainId: String, items: Int = 3) throws {
        let store = fixture.extensionStore!
        try store.upsertItems((0..<items).map { TestData.item(fileId: "\(domainId)-f\($0)", domainId: domainId) })
        try store.upsertAnchor(
            SyncAnchor(domainId: domainId, scope: "root", anchorCursor: "cursor-\(domainId)")
        )
        _ = try store.enqueueTransfer(
            TestData.transfer(fileId: "\(domainId)-f0", domainId: domainId)
        )
        try store.addPin(
            Pin(fileId: "\(domainId)-f0", domainId: domainId, accountId: "account-\(domainId)"),
            members: ["\(domainId)-f0"]
        )
        _ = try store.recordConflict(
            Conflict(
                domainId: domainId,
                localFileId: "\(domainId)-f1",
                localDisplayName: "local",
                remoteFileId: "\(domainId)-f1",
                remoteDisplayName: "remote"
            )
        )
        _ = try store.recordError(
            domainId: domainId,
            errorClass: .rateLimited,
            fileId: nil,
            message: "slow down"
        )
        _ = try fixture.hostStore.enqueue(Command(domainId: domainId, name: .pinRoot))
        // SCR-0005's tables. Every table in `domainScopedTables` must carry a row, or the purge
        // assertion below proves nothing about the ones that do not.
        try store.addWorkingSetReason(
            domainId: domainId,
            fileId: "\(domainId)-f0",
            reason: .materialized
        )
        try store.setPollInterval(domainId: domainId, seconds: 15)
        try store.recordEnumerationProgress(
            domainId: domainId,
            addingRecords: 3,
            addingContainersKnown: 1,
            addingContainersEnumerated: 1,
            lastPageSize: 200
        )
        try store.applyEnumerationDelta(
            EnumerationDelta(
                domainId: domainId,
                upserts: [TestData.item(fileId: "\(domainId)-f0", domainId: domainId)]
            )
        )
        // SCR-0007 R23's table. A domain-scoped table with no row seeded here makes the purge
        // assertion vacuous for it.
        try store.setItemAttributes(
            domainId: domainId,
            fileId: "\(domainId)-f0",
            attributes: [ItemAttribute.tagDataKey: Data([0x01])]
        )
        try store.upsertPageCursor(
            PageCursorRecord(
                domainId: domainId,
                cursorKey: "cursor-\(domainId)",
                driveCursor: "drive-\(domainId)"
            )
        )
        // SCR-0007's table. It arrived after this fixture was written, and the assertion below
        // caught the omission on the merge rather than after the fact — which is the whole point
        // of asserting every domain-scoped table carries a row before purging.
        try store.setItemAttributes(
            domainId: domainId,
            fileId: "\(domainId)-f0",
            attributes: [ItemAttribute.tagDataKey: Data([0x01])]
        )
        // SCR-0013's counters table. A counter that outlived its domain would report search
        // activity for an account the user removed.
        try store.incrementCounter(domainId: domainId, key: .searchQueries, by: 2)
        // SCR-0011's two tables. Both are domain-scoped sync state, so both are purged and both
        // are tombstone-guarded — an export matrix or a shortcut resolution landing after a purge
        // is a corpse that survives the teardown.
        try store.replaceExportFormats(
            domainId: domainId,
            formats: ["application/vnd.google-apps.document": ["application/pdf"]]
        )
        try store.upsertShortcutResolution(
            ShortcutResolution(
                domainId: domainId,
                shortcutFileId: "\(domainId)-sc0",
                targetFileId: "\(domainId)-f0",
                targetMimeType: "application/pdf"
            )
        )
        // SCR-0016's run record and its blockers are domain-scoped sync state like everything
        // above, so the purge has to reach them too — and this suite's own precondition is that
        // every domain-scoped table carries a row before the purge runs.
        let run = EvictionRun(
            domainId: domainId,
            targets: ["\(domainId)-f0"],
            trigger: .finderAction,
            startedAt: Date(),
            completedAt: Date()
        )
        try store.recordEvictionRun(
            run,
            blockers: [
                EvictionBlocker(
                    itemIdentifier: "\(domainId)-f1",
                    displayName: "held.bin",
                    reason: .openElsewhere
                )
            ]
        )
    }

    /// Every domain-scoped table, counted straight out of SQLite rather than through the paged
    /// read APIs — a purge that left rows a page-bounded reader happens not to return would
    /// otherwise read as clean.
    private func rowCounts(_ fixture: StoreFixture, domainId: String) throws -> [String: Int] {
        try fixture.hostStore.store.read { db in
            var counts: [String: Int] = [:]
            for table in StoreLayout.domainScopedTables {
                counts[table] = try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM \(table) WHERE domain_id = ?",
                    arguments: [domainId]
                ) ?? 0
            }
            return counts
        }
    }

    // MARK: - The criterion

    func testPurgeEmptiesOneDomainLeavesTheOtherAndTombstonesLateWrites() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try seed(fixture, domainId: TestData.domain)
        try seed(fixture, domainId: TestData.otherDomain)

        let before = try rowCounts(fixture, domainId: TestData.domain)
        XCTAssertTrue(
            before.values.allSatisfy { $0 > 0 },
            "the fixture must put a row in every domain-scoped table, or the purge proves nothing: \(before)"
        )

        // A dying extension instance, still committing A's items while the host purges. This is
        // the race `removeDomain`'s completion does *not* rule out: Apple calls `invalidate()`
        // "just before terminating your extension process".
        let writer = Thread {
            for index in 0..<200 {
                // Once the tombstone lands these throw, which is the point.
                try? fixture.extensionStore.upsertItems([
                    TestData.item(fileId: "late-\(index)", domainId: TestData.domain)
                ])
            }
        }
        writer.start()

        try fixture.hostStore.purgeDomain(TestData.domain)

        // Let the racing writer finish before counting, so a late insert has every chance to
        // resurrect the corpse.
        let deadline = Date().addingTimeInterval(10)
        while !writer.isFinished, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertTrue(writer.isFinished, "the racing writer did not finish")

        let after = try rowCounts(fixture, domainId: TestData.domain)
        XCTAssertEqual(
            after.values.reduce(0, +),
            0,
            "purge must leave zero rows for the domain in every domain-scoped table: \(after)"
        )
        XCTAssertEqual(
            try rowCounts(fixture, domainId: TestData.otherDomain),
            before,
            "the other domain must be untouched"
        )
    }

    func testATombstonedDomainRejectsASubsequentInsert() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try seed(fixture, domainId: TestData.domain)
        try fixture.hostStore.purgeDomain(TestData.domain)

        XCTAssertThrowsError(
            try fixture.extensionStore.upsertItems([
                TestData.item(fileId: "after-the-purge", domainId: TestData.domain)
            ])
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .domainTombstoned(operation: "upsertItems"),
                "a write to a purged domain is a named state, not a raw SQLite constraint error"
            )
        }
        XCTAssertNil(try fixture.hostStore.item(domainId: TestData.domain, fileId: "after-the-purge"))

        // The tombstone is per domain: it must not become a store-wide stop.
        XCTAssertNoThrow(
            try fixture.extensionStore.upsertItems([
                TestData.item(fileId: "b-still-writes", domainId: TestData.otherDomain)
            ])
        )
    }

    /// SCR-0004 clause 2 mints a fresh UUID at the next sign-in, so the tombstone never blocks the
    /// account that replaces the purged one. This is what makes an unbounded tombstone table safe.
    func testTheTombstoneDoesNotBlockANewIdentifierForTheSameAccount() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try seed(fixture, domainId: TestData.domain)
        try fixture.hostStore.purgeDomain(TestData.domain)

        let reAdded = UUID().uuidString
        XCTAssertNoThrow(
            try fixture.extensionStore.upsertItems([
                TestData.item(fileId: "fresh", domainId: reAdded)
            ])
        )
    }

    /// SCR-0004 calls `purgeDomain` at both ends of its removal sequence and clause 21c re-enters
    /// it after an interrupted removal, so it has to be idempotent rather than merely correct once.
    func testPurgeIsIdempotent() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try seed(fixture, domainId: TestData.domain)
        try fixture.hostStore.purgeDomain(TestData.domain)
        XCTAssertNoThrow(try fixture.hostStore.purgeDomain(TestData.domain))
        XCTAssertNoThrow(try fixture.hostStore.purgeDomain("never-existed"))
    }

    /// R4a/R15 — purge is allowed many short transactions, never one long one. Asserted on the
    /// `-wal`, because the failure this rule prevents is measured in bytes: a single `DELETE`
    /// across a large domain is the "very large write transaction" WAL growth mode.
    func testPurgeOfALargeDomainKeepsTheWALBounded() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let rows = StoreLayout.purgeChunkSize * 6
        try stride(from: 0, to: rows, by: 500).forEach { start in
            try fixture.extensionStore.upsertItems(
                (start..<min(start + 500, rows)).map {
                    TestData.item(fileId: "bulk-\($0)", domainId: TestData.domain)
                }
            )
        }
        try fixture.hostStore.store.checkpointNow()

        try fixture.hostStore.purgeDomain(TestData.domain)

        XCTAssertEqual(try rowCounts(fixture, domainId: TestData.domain)["items"], 0)
        XCTAssertLessThanOrEqual(
            fixture.hostStore.store.walSizeBytes,
            1_048_576,
            "purge ends with a TRUNCATE checkpoint, so the -wal must not be left holding its pages"
        )
    }

    // MARK: - The role carve-out

    /// The exception is host-only. An extension instance has `writeSyncState` for its own domain
    /// and no business purging one — including its own.
    func testTheExtensionRoleCannotRunAPurge() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        XCTAssertThrowsError(
            try fixture.extensionStore.store.writeDomainPurge("purgeDomain.tombstone") { db in
                try db.execute(sql: "DELETE FROM items WHERE domain_id = ?", arguments: [TestData.domain])
            }
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .roleNotPermitted(role: .fileProviderExtension, operation: "purgeDomain.tombstone")
            )
        }
    }
}
