import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// AC1, AC2 and R14.
final class MigrationTests: StoreTestCase {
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
                "change_journal", "commands", "conflicts", "domain_tombstones", "errors", "items",
                "page_cursors", "pin_membership", "pins", "sync_anchors", "sync_settings",
                "sync_status", "transfers", "working_set_membership",
            ],
            """
            the head schema must carry every table the requirements name (R5–R13, R4a) plus the             five SCR-0005 added: working-set membership with its reason column (clause 20), the             poll interval (clause 22), the per-domain enumeration scalars (clauses 9/18/26), the             change journal `enumerateChanges` answers from (clauses 15/16) and the spill for an             oversized page (clause 8)
            """
        )
    }

    // MARK: - AC2 — the fixture mechanism, proven

    /// AC2's synthetic two-version case: capture a fixture at v1, add a v2 migration, migrate the
    /// captured fixture forward, assert its rows survived.
    ///
    /// The fixture is written to disk and reopened rather than kept in memory, because the thing
    /// under test is whether a *stored* database from an older version can be carried forward.
    func testCapturedFixtureMigratesForwardPreservingRows() throws {
        let fixtureURL = directory.appendingPathComponent("fixture-v1.sqlite")
        try MigrationFixtures.materialise(version: 1, at: fixtureURL)

        // A v2 migration layered on the real migrator — the shape a future schema change takes.
        var migrator = Migrations.migrator()
        migrator.registerMigration(SchemaVersion.migrationIdentifier(2)) { db in
            try db.alter(table: "items") { t in
                t.add(column: "starred", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: "PRAGMA user_version = 2")
        }

        let pool = try DatabasePool(
            path: fixtureURL.path,
            configuration: StoreConfiguration.makeConfiguration(label: "ac2")
        )
        defer { try? pool.close() }

        let before = try pool.read { db in try MigrationFixtures.rowCounts(db) }
        XCTAssertGreaterThan(before["items"] ?? 0, 0, "the fixture must carry rows to preserve")

        try migrator.migrate(pool)

        let (after, version, hasNewColumn) = try pool.read { db in
            (
                try MigrationFixtures.rowCounts(db),
                try Migrations.recordedSchemaVersion(db),
                try db.columns(in: "items").contains { $0.name == "starred" }
            )
        }

        XCTAssertEqual(after, before, "migrating forward must preserve every row (AC2)")
        XCTAssertEqual(version, 2, "the recorded version must move to the new head")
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
        try MigrationFixtures.materialise(version: 1, at: fixtureURL)

        var migrator = Migrations.migrator()
        migrator.registerMigration(SchemaVersion.migrationIdentifier(2)) { db in
            try db.alter(table: "items") { t in
                t.add(column: "starred", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: "PRAGMA user_version = 2")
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
        XCTAssertEqual(version, 1, "a failed migration must leave the prior version (R14)")
        XCTAssertFalse(hasNewColumn, "a failed migration must not leave half its schema behind")
        XCTAssertGreaterThan(counts["items"] ?? 0, 0)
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
        var transfer = TestData.transfer(fileId: "fixture-item")
        try transfer.insert(db)
        try Pin(fileId: "fixture-item", domainId: TestData.domain, accountId: TestData.account)
            .insert(db)
        try PinMembership(
            pinRootId: "fixture-item",
            fileId: "fixture-item",
            domainId: TestData.domain
        ).insert(db)
        var conflict = Conflict(
            domainId: TestData.domain,
            localFileId: "fixture-item",
            localDisplayName: "a.bin",
            remoteFileId: "fixture-doc",
            remoteDisplayName: "a (remote).bin"
        )
        try conflict.insert(db)
        var error = ErrorRecord(
            domainId: TestData.domain,
            errorClass: .rateLimited,
            message: "backing off"
        )
        try error.insert(db)
        var command = Command(domainId: TestData.domain, name: .pauseDomain)
        try command.insert(db)
    }
}
