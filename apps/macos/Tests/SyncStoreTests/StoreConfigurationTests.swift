import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// R3 — connection configuration, asserted rather than assumed.
///
/// Every value is read back off a live connection: a tuning constant that silently fails to apply
/// is exactly the kind of green-but-wrong result the spec's harness risk warns about.
final class StoreConfigurationTests: StoreTestCase {
    func testWriterConnectionAppliesEveryRequiredPragma() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let pragmas = try fixture.extensionStore.store.read { db -> [String: String] in
            var values: [String: String] = [:]
            for pragma in ["journal_mode", "synchronous", "foreign_keys", "busy_timeout", "wal_autocheckpoint"] {
                values[pragma] = try String.fetchOne(db, sql: "PRAGMA \(pragma)") ?? "<nil>"
            }
            return values
        }

        XCTAssertEqual(pragmas["journal_mode"]?.lowercased(), "wal")
        // synchronous NORMAL == 1.
        XCTAssertEqual(pragmas["synchronous"], "1")
        XCTAssertEqual(pragmas["foreign_keys"], "1")
        XCTAssertEqual(
            pragmas["busy_timeout"],
            String(Int(StoreTuning.busyTimeoutSeconds * 1000)),
            "busy_timeout must be non-zero and come from StoreTuning (R3)"
        )
        XCTAssertEqual(
            pragmas["wal_autocheckpoint"],
            String(StoreTuning.walAutocheckpointPages),
            "wal_autocheckpoint must be explicit, not SQLite's default (R3)"
        )
    }

    /// R3 requires `BEGIN IMMEDIATE` for every write transaction. GRDB 7 removed
    /// `Configuration.defaultTransactionKind` and always uses IMMEDIATE for writes; this asserts
    /// that behaviour instead of trusting the dependency's default to stay put.
    func testWritesUseImmediateTransactions() throws {
        var config = StoreConfiguration.makeConfiguration(label: "trace-test")
        let recorded = TracedStatements()
        config.prepareDatabase { db in
            db.trace { event in recorded.append("\(event)") }
        }
        let pool = try DatabasePool(
            path: StoreLayout.databaseURL(in: directory).path,
            configuration: config
        )
        defer { try? pool.close() }

        try pool.write { db in
            try db.execute(sql: "CREATE TABLE probe (id INTEGER PRIMARY KEY)")
        }

        let statements = recorded.all()
        XCTAssertTrue(
            statements.contains { $0.uppercased().contains("BEGIN IMMEDIATE") },
            "expected a BEGIN IMMEDIATE transaction, traced: \(statements)"
        )
        XCTAssertFalse(
            statements.contains { $0.uppercased().contains("BEGIN DEFERRED") },
            "a deferred write transaction violates R3"
        )
    }

    /// R2 — the database, its `-wal` and its `-shm` all live in the one store directory, and
    /// nothing lands in a private container.
    func testDatabaseWALAndSHMShareOneDirectory() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.extensionStore.upsertItems([TestData.item(fileId: "a")])
        // A reader has to be open for SQLite to materialise the -shm file.
        _ = try fixture.extensionStore.itemCount(domainId: TestData.domain)

        for url in [
            StoreLayout.databaseURL(in: directory),
            StoreLayout.walURL(in: directory),
            StoreLayout.shmURL(in: directory),
        ] {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: url.path),
                "expected \(url.lastPathComponent) in the store directory (R2)"
            )
            XCTAssertEqual(url.deletingLastPathComponent().path, directory.path)
        }
    }

    /// The real locator must fail loudly rather than silently degrading to a private container
    /// when the process carries no App Group entitlement — which is every SPM test process.
    ///
    /// This is not a hypothetical: on macOS `containerURL(forSecurityApplicationGroupIdentifier:)`
    /// returns a usable private path for an unentitled process, so a locator that trusts a non-nil
    /// return would hand every caller a directory no other process can see (R2).
    func testAppGroupLocatorThrowsWithoutEntitlement() {
        let locator = AppGroupLocator(groupIdentifier: "group.app.scrim.nonexistent")
        XCTAssertThrowsError(try locator.storeDirectory()) { error in
            guard case AppGroupLocationError.entitlementMissing = error else {
                return XCTFail("expected entitlementMissing, got \(error)")
            }
        }
        XCTAssertFalse(
            ProcessEntitlements.applicationGroups().contains("group.app.scrim.nonexistent"),
            "an SPM test process must never appear App-Group-entitled"
        )
    }

    /// R19 — no API returns an unbounded row set, so an out-of-range page size is an error rather
    /// than a silently clamped value.
    func testPageSizeOutOfRangeIsRejected() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        XCTAssertThrowsError(
            try fixture.extensionStore.itemPage(
                domainId: TestData.domain,
                parentId: nil,
                after: nil,
                limit: 0
            )
        )
        XCTAssertThrowsError(
            try fixture.extensionStore.itemPage(
                domainId: TestData.domain,
                parentId: nil,
                after: nil,
                limit: StoreTuning.maximumPageSize + 1
            )
        )
    }
}

/// Trace sink. `Database.trace` fires on the writer's own thread, so the buffer is locked.
private final class TracedStatements: @unchecked Sendable {
    private let lock = NSLock()
    private var statements: [String] = []

    func append(_ statement: String) {
        lock.lock()
        statements.append(statement)
        lock.unlock()
    }

    func all() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return statements
    }
}
