import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// AC1, AC2 and R14.
final class MigrationTests: StoreTestCase {
    /// One above whatever the head is, so this suite exercises the *mechanism* of carrying a
    /// stored database forward rather than pinning a version number that keeps moving.
    private static var syntheticVersion: Int { SchemaVersion.head + 1 }

    // MARK: - AC1

    func testMigratingAnEmptyDatabaseProducesTheHeadSchema() throws {
        let url = StoreLayout.databaseURL(in: directory)
        let pool = try DatabasePool(
            path: url.path,
            configuration: StoreConfiguration.makeConfiguration(label: "ac1")
        )
        defer { try? pool.close() }

        try Migrations.migrator().migrate(pool)

        let (version, tables) = try pool.read { db in
            (try Migrations.recordedSchemaVersion(db), try SchemaAudit.applicationTables(db))
        }

        XCTAssertEqual(
            version,
            SchemaVersion.head,
            "the version recorded in the database must equal the head version (AC1)"
        )
        XCTAssertEqual(
            tables,
            [
                "accounts", "change_journal", "commands", "conflicts", "counters",
                "domain_tombstones", "errors", "eviction_blockers", "eviction_runs",
                "export_formats", "item_attributes", "items", "page_cursors", "pin_membership",
                "pins", "shortcut_resolutions", "sync_anchors", "sync_settings", "sync_status",
                "transfers", "working_set_membership",
            ],
            """
            the head schema must carry every table the requirements name (R5-R13, R4a), the five \
            SCR-0005 added, `item_attributes` from SCR-0007 R23 (v3), `counters` from \
            SCR-0013 R21/R25 (v4), SCR-0016's run record and its blockers (v8), and SCR-0020's \
            `accounts` (v9).
            """
        )
    }

    // MARK: - AC2 — the fixture mechanism, proven

    /// AC2's synthetic two-version case: capture a fixture at v1, migrate it forward across the
    /// real v2 migration **and** a synthetic v3, assert its rows survived.
    ///
    /// The fixture is written to disk and reopened rather than kept in memory, because the thing
    /// under test is whether a *stored* database from an older version can be carried forward.
    func testCapturedFixtureMigratesForwardPreservingRows() throws {
        let fixtureURL = directory.appendingPathComponent("fixture-head.sqlite")
        try MigrationFixtures.materialise(version: SchemaVersion.head, at: fixtureURL)

        // A migration layered *above the head* on the real migrator — the shape a future schema
        // change takes. It is written against `SchemaVersion.head + 1` rather than a literal, so
        // adding a real migration (SCR-0007's `transfers` reshape, which landed as v3 behind
        // SCR-0009's v2, did) moves this fixture up
        // with it instead of colliding with an identifier the migrator already registered.
        var migrator = Migrations.migrator()
        migrator.registerMigration(SchemaVersion.migrationIdentifier(Self.syntheticVersion)) { db in
            try db.alter(table: "items") { t in
                t.add(column: "starred", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: "PRAGMA user_version = \(Self.syntheticVersion)")
        }

        let pool = try DatabasePool(
            path: fixtureURL.path,
            configuration: StoreConfiguration.makeConfiguration(label: "ac2")
        )
        defer { try? pool.close() }

        let before = try pool.read { db in try MigrationFixtures.rowCounts(db) }
        XCTAssertGreaterThan(before["items"] ?? 0, 0, "the fixture must carry rows to preserve")
        // The pre-condition that still means something. This asserted `counters` was absent, from
        // when the fixture materialised at v1 and `counters` was the v2 migration; the fixture is
        // materialised at `SchemaVersion.head` now, so every shipped table exists and the check
        // read 0 rather than nil. What the test is actually about is the *synthetic* migration
        // layered above head, so the honest pre-condition is that its column is not there yet —
        // and `hasNewColumn` below is what proves the migration then added it.
        XCTAssertFalse(
            try pool.read { db in try db.columns(in: "items").contains { $0.name == "starred" } },
            "the fixture must predate the synthetic migration, or the assertion below proves nothing"
        )

        try migrator.migrate(pool)

        let (after, version, hasNewColumn) = try pool.read { db in
            (
                try MigrationFixtures.rowCounts(db),
                try Migrations.recordedSchemaVersion(db),
                try db.columns(in: "items").contains { $0.name == "starred" }
            )
        }

        // v3 adds two empty tables, so `after` names rows `before` could not have counted. The
        // criterion is that no row was *lost*, not that the table set is frozen.
        var expected = before
        expected["export_formats"] = 0
        expected["shortcut_resolutions"] = 0
        XCTAssertEqual(after, expected, "migrating forward must preserve every row (AC2)")
        XCTAssertEqual(version, Self.syntheticVersion, "the recorded version must move to the new head")
        XCTAssertTrue(hasNewColumn, "the v2 migration must actually have run")
    }

    /// AC2's other half: a released version with no captured fixture fails the build.
    ///
    /// `SchemaVersion.releasedVersions` is empty at this feature's completion — nothing has
    /// shipped — so this is vacuous today by design, and it is written to start failing the moment
    /// a version is added to that list without a fixture beside it.
    func testEveryReleasedVersionHasACapturedFixture() throws {
        let released = SchemaVersion.releasedVersions
        if released.isEmpty {
            // Stated rather than dressed up: there is nothing to check yet.
            XCTAssertTrue(true, "no released schema versions yet; the check is vacuous")
            return
        }
        for version in released {
            let fixture = MigrationFixtures.capturedFixtureURL(version: version)
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: fixture.path),
                """
                released schema version \(version) has no captured fixture at \
                \(fixture.path). Capture one with MigrationFixtures.materialise before shipping \
                a further migration (AC2).
                """
            )
        }
    }

    // MARK: - R14

    /// A migration that fails leaves the database at its prior version.
    func testFailedMigrationLeavesThePriorVersionIntact() throws {
        let fixtureURL = directory.appendingPathComponent("rollback.sqlite")
        try MigrationFixtures.materialise(version: SchemaVersion.head, at: fixtureURL)

        var migrator = Migrations.migrator()
        migrator.registerMigration(SchemaVersion.migrationIdentifier(Self.syntheticVersion)) { db in
            try db.alter(table: "items") { t in
                t.add(column: "starred", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: "PRAGMA user_version = \(Self.syntheticVersion)")
            throw MigrationFixtures.DeliberateFailure()
        }

        let pool = try DatabasePool(
            path: fixtureURL.path,
            configuration: StoreConfiguration.makeConfiguration(label: "rollback")
        )
        defer { try? pool.close() }

        XCTAssertThrowsError(try migrator.migrate(pool))

        let (version, hasNewColumn, counts) = try pool.read { db in
            (
                try Migrations.recordedSchemaVersion(db),
                try db.columns(in: "items").contains { $0.name == "starred" },
                try MigrationFixtures.rowCounts(db)
            )
        }
        XCTAssertEqual(
            version,
            SchemaVersion.head,
            "a failed migration must leave the prior version (R14)"
        )
        XCTAssertFalse(hasNewColumn, "a failed migration must not leave half its schema behind")
        XCTAssertGreaterThan(counts["items"] ?? 0, 0)
    }

    // MARK: - v2 — SCR-0009's `attention` reason

    /// The migration is only worth anything if a database that already exists at v1 ends up able
    /// to hold the new reason. A fresh database proves nothing here: `registerV1` and `registerV2`
    /// both run, so it would be green even if v2 did nothing at all.
    func testV1DatabaseGainsTheAttentionReasonAndKeepsItsRows() throws {
        let fixtureURL = directory.appendingPathComponent("reasons-v1.sqlite")
        try MigrationFixtures.materialise(version: 1, at: fixtureURL)

        let pool = try DatabasePool(
            path: fixtureURL.path,
            configuration: StoreConfiguration.makeConfiguration(label: "reasons")
        )
        defer { try? pool.close() }

        // The positive control: at v1 the CHECK rejects it, so a v2 that forgot to rebuild the
        // table cannot pass the assertion below by accident.
        let before = try pool.read { db in try MigrationFixtures.rowCounts(db) }
        try pool.write { db in
            XCTAssertThrowsError(
                try db.execute(
                    sql: """
                        INSERT INTO working_set_membership (domain_id, file_id, reason, added_at)
                        VALUES (?, ?, 'attention', ?)
                        """,
                    arguments: [TestData.domain, "fixture-item", "2026-08-15T00:00:00Z"]
                ),
                "v1's CHECK must reject 'attention' — otherwise v2 is unnecessary"
            )
        }

        try Migrations.migrator().migrate(pool)

        try pool.write { db in
            try WorkingSetMembership(
                domainId: TestData.domain,
                fileId: "fixture-item",
                reason: .attention
            ).insert(db)
        }

        let (version, reasons, after) = try pool.read { db in
            (
                try Migrations.recordedSchemaVersion(db),
                try Set(
                    String.fetchAll(
                        db,
                        sql: "SELECT reason FROM working_set_membership WHERE file_id = ?",
                        arguments: ["fixture-item"]
                    )
                ),
                try MigrationFixtures.rowCounts(db)
            )
        }
        XCTAssertEqual(version, SchemaVersion.head)
        XCTAssertEqual(
            reasons,
            ["materialized", "attention"],
            "the pre-existing reason must survive the rebuild alongside the new one"
        )
        // Every other table is untouched; only working_set_membership gains a row.
        var expected = before
        expected["working_set_membership"] = (before["working_set_membership"] ?? 0) + 1
        // Migrations after v1 create tables the fixture never had. Those are new and empty rather
        // than rows the rebuild could have dropped, so they are derived rather than listed: an
        // enumerated allow-list here fails the moment any later feature adds a table, which is
        // what this assertion did once every wave-4 migration landed. Their emptiness is asserted
        // rather than assumed — a new table arriving with rows in it would be a real finding.
        for (table, count) in after where before[table] == nil {
            XCTAssertEqual(count, 0, "\(table) is new since v1 and must arrive empty")
            expected[table] = 0
        }
        XCTAssertEqual(after, expected, "the rebuild must not drop a row from any table")
    }

    /// The rebuild drops the old table, and SQLite drops its triggers with it. A guarded table
    /// that stopped rejecting writes to a purged domain is SCR-0001 clause 4a's race with nothing
    /// left to catch it — and it would look exactly like a healthy schema.
    func testTheRebuiltTableStillRejectsWritesToATombstonedDomain() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.hostStore.purgeDomain(TestData.domain)

        XCTAssertThrowsError(
            try fixture.extensionStore.addWorkingSetReason(
                domainId: TestData.domain,
                fileId: "any",
                reason: .attention
            ),
            "the tombstone triggers must have been recreated on the rebuilt table"
        ) { error in
            XCTAssertEqual(error as? StoreError, .domainTombstoned(operation: "addWorkingSetReason"))
        }
    }

    /// Forward-only: the migrator never erases a user's store to fit a schema change.
    func testMigratorNeverErasesOnSchemaChange() {
        XCTAssertFalse(Migrations.migrator().eraseDatabaseOnSchemaChange)
    }
}

/// Builds a database at a given schema version with a known row set, so the fixture mechanism is
/// a real captured file rather than a description of one (AC2).
enum MigrationFixtures {
    struct DeliberateFailure: Error {}

    /// Where a captured fixture for a released version lives.
    static func capturedFixtureURL(version: Int) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("schema-v\(version).sqlite")
    }

    /// Materialises a database at `version` and seeds one row in every table, so "rows preserved"
    /// after a forward migration means something across the whole schema.
    static func materialise(version: Int, at url: URL) throws {
        let pool = try DatabasePool(
            path: url.path,
            configuration: StoreConfiguration.makeConfiguration(label: "fixture-v\(version)")
        )
        defer { try? pool.close() }
        try Migrations.migrator().migrate(pool, upTo: SchemaVersion.migrationIdentifier(version))
        try pool.write { db in
            try seedV1(db)
        }
        // Fold the WAL back into the main file so the fixture is one portable artifact.
        _ = try pool.writeWithoutTransaction { db in try db.checkpoint(.truncate) }
    }

    static func rowCounts(_ db: Database) throws -> [String: Int] {
        var counts: [String: Int] = [:]
        for table in try SchemaAudit.applicationTables(db) {
            counts[table] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
        }
        return counts
    }

    private static func seedV1(_ db: Database) throws {
        try TestData.item(fileId: "fixture-item").insert(db)
        try TestData.workspaceDoc(fileId: "fixture-doc").insert(db)
        try WorkingSetMembership(
            domainId: TestData.domain,
            fileId: "fixture-item",
            reason: .materialized
        ).insert(db)
        try SyncSettings(domainId: TestData.domain).insert(db)
        try SyncStatus(domainId: TestData.domain).insert(db)
        var journalEntry = ChangeJournalEntry(
            domainId: TestData.domain,
            generation: 1,
            fileId: "fixture-item",
            parentId: "root",
            kind: .update
        )
        try journalEntry.insert(db)
        try PageCursorRecord(
            domainId: TestData.domain,
            cursorKey: "fixture-cursor",
            driveCursor: "drive-cursor-1"
        ).insert(db)
        try SyncAnchor(domainId: TestData.domain, scope: "root", anchorCursor: "cursor-1")
            .insert(db)
        // **Raw SQL, naming v1's columns only.** Inserting a `Transfer` value here would carry
        // whatever columns the model has *today* into a database that is deliberately at v1, and
        // that broke the moment SCR-0007's v3 added `item_identifier` and five more. A fixture
        // written against a moving model stops being a fixture — the same reason SCR-0007 froze
        // the v1 tombstone table list rather than reading the live constant.
        try db.execute(
            sql: """
                INSERT INTO transfers
                    (domain_id, file_id, direction, requested_version, bytes_transferred,
                     total_bytes, attempt_count, state, created_at)
                VALUES (?, ?, ?, ?, 0, 0, 0, ?, ?)
                """,
            arguments: [TestData.domain, "fixture-item", "download", "v1", "pending",
                        Date()]
        )
        try Pin(fileId: "fixture-item", domainId: TestData.domain, accountId: TestData.account)
            .insert(db)
        // **Raw SQL, for the same reason as `transfers` above.** `PinMembership` grew `state`,
        // `byte_size` and `state_changed_at` in SCR-0019's migration; inserting the model value
        // here would carry those columns into a database deliberately held at v1.
        try db.execute(
            sql: """
                INSERT INTO pin_membership (pin_root_id, file_id, domain_id)
                VALUES (?, ?, ?)
                """,
            arguments: ["fixture-item", "fixture-item", TestData.domain]
        )
        // Same reason again: SCR-0017's migration added eleven columns to `conflicts`. Two
        // branches each fixed one of these two inserts and left the other as a model value, so
        // the merge keeps the raw form of both. A fixture written against a moving model stops
        // being a fixture — this is the third table it has happened to.
        try db.execute(
            sql: """
                INSERT INTO conflicts
                    (domain_id, local_file_id, local_display_name, remote_file_id,
                     remote_display_name, discovered_at, resolution)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [TestData.domain, "fixture-item", "a.bin", "fixture-doc",
                        "a (remote).bin", Date(), "unresolved"]
        )
        // The last two model inserts in this function, converted for the same reason as the three
        // above rather than waiting to become the fourth break. Neither `errors` nor `commands` has
        // gained a column since v1, so unlike `transfers`, `conflicts` and `pin_membership` these
        // were latent rather than already broken — which is exactly the moment to fix them, since
        // the failure only ever arrives as a confusing "no such column" in a migration test that
        // has nothing to do with the feature that added the column.
        try db.execute(
            sql: """
                INSERT INTO errors
                    (domain_id, error_class, is_fault, message, first_seen_at, last_seen_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
            arguments: [TestData.domain, "rateLimited", false, "backing off", Date(), Date()]
        )
        try db.execute(
            sql: """
                INSERT INTO commands (domain_id, name, payload, enqueued_at, state)
                VALUES (?, ?, ?, ?, ?)
                """,
            arguments: [TestData.domain, "pinRoot", "{}", Date(), "pending"]
        )
    }
}
