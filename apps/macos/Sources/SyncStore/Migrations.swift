import Foundation
import GRDB

public enum SchemaVersion {
    /// The version the head schema produces. Recorded in `PRAGMA user_version` by each migration.
    public static let head: Int = 1

    /// Versions that have shipped in a released build. A fixture database must exist for each
    /// (AC2). Empty at SCR-0001's completion — nothing has shipped — which is why the
    /// "each released version" half of AC2 is vacuous today and the synthetic two-version case
    /// is what actually proves the mechanism.
    ///
    /// Add `1` here in the same change that cuts the first release.
    public static let releasedVersions: [Int] = []

    /// Identifier GRDB records for a migration, and the version it leaves behind.
    public static func migrationIdentifier(_ version: Int) -> String {
        "v\(version)"
    }
}

public enum Migrations {
    /// Forward-only, ordered, each inside a transaction. A migration that throws leaves the
    /// database at its prior version, because GRDB rolls the transaction back and `user_version`
    /// is set inside it (R14).
    public static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        // Never erase a user's store to fit a schema change; forward-only migrations only (R14).
        migrator.eraseDatabaseOnSchemaChange = false
        registerV1(&migrator)
        return migrator
    }

    /// The version recorded in the database itself (R14, AC1).
    public static func recordedSchemaVersion(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
    }

    static func setSchemaVersion(_ db: Database, _ version: Int) throws {
        // PRAGMA does not accept a bound parameter; version is an Int constant from this module.
        try db.execute(sql: "PRAGMA user_version = \(version)")
    }

    private static func registerV1(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration(SchemaVersion.migrationIdentifier(1)) { db in
            try createItems(db)
            try createSyncAnchors(db)
            try createTransfers(db)
            try createPins(db)
            try createConflicts(db)
            try createErrors(db)
            try createCommands(db)
            try createDomainTombstones(db)
            try setSchemaVersion(db, 1)
        }
    }

    // MARK: - V1 tables

    private static func createItems(_ db: Database) throws {
        try db.create(table: "items") { t in
            // Identity is (domain, fileId) — NOT fileId alone. Drive's fileId is unique per
            // *resource*, not per account: two signed-in accounts that both belong to one shared
            // drive see the same fileId (SCR-0004 AC2 mounts two accounts, SCR-0005 clause 2
            // enumerates shared drives under each root), so a key on fileId alone makes the second
            // account's insert a collision or a silent overwrite. Never a path (SYNTHESIS.md).
            t.column("file_id", .text).notNull()
            t.column("domain_id", .text).notNull()
            // Needed to reconstruct SCR-0005 clause 3's identifier
            // (gdrive:<domainUUID>:<driveId-or-myDrive>:<fileId>); the myDrive sentinel otherwise.
            t.column("drive_id", .text)
            t.primaryKey(["domain_id", "file_id"])
            t.column("parent_id", .text)
            t.column("name", .text).notNull()
            t.column("mime_type", .text).notNull()
            t.column("remote_modified_at", .text)
            t.column("remote_size", .integer)
            t.column("drive_version", .integer)
            t.column("content_version", .text).notNull()
            t.column("is_trashed", .boolean).notNull().defaults(to: false)
            t.column("is_shortcut", .boolean).notNull().defaults(to: false)
            t.column("shortcut_target_id", .text)
            t.column("is_workspace_doc", .boolean).notNull().defaults(to: false)
            // Nullable, and null for every Workspace-native document. No NOT NULL and no CHECK:
            // a null checksum must never be readable as corruption (R6, AC12).
            t.column("md5_checksum", .text)
            t.column("sha256_checksum", .text)
            // CACHE of state macOS owns. Eviction can happen without us, so these drift and are
            // reconciled rather than trusted (R5).
            t.column("is_materialized", .boolean).notNull().defaults(to: false)
            t.column("local_bytes", .integer).notNull().defaults(to: 0)
            t.column("updated_at", .text).notNull()
        }
        // Enumeration ordering key: every enumeration-facing read is bounded and ordered (R19).
        try db.create(
            index: "items_on_domain_parent_file",
            on: "items",
            columns: ["domain_id", "parent_id", "file_id"]
        )
        try db.create(
            index: "items_on_domain_file",
            on: "items",
            columns: ["domain_id", "file_id"]
        )
        try db.create(
            index: "items_on_domain_materialized",
            on: "items",
            columns: ["domain_id", "is_materialized"]
        )
    }

    private static func createSyncAnchors(_ db: Database) throws {
        try db.create(table: "sync_anchors") { t in
            t.column("domain_id", .text).notNull()
            t.column("scope", .text).notNull()
            // The serialised Drive startPageToken. Named "cursor" so the AC6(b) credential
            // denylist stays absolute; it is a pagination cursor, not credential material.
            t.column("anchor_cursor", .text).notNull()
            t.column("obtained_at", .text).notNull()
            // Marked rather than deleted, so an expired anchor is representable without a
            // migration (R7).
            t.column("is_valid", .boolean).notNull().defaults(to: true)
            t.primaryKey(["domain_id", "scope"])
        }
    }

    private static func createTransfers(_ db: Database) throws {
        try db.create(table: "transfers") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("domain_id", .text).notNull()
            t.column("file_id", .text).notNull()
            t.column("direction", .text).notNull()
            t.column("requested_version", .text).notNull()
            t.column("bytes_transferred", .integer).notNull().defaults(to: 0)
            t.column("total_bytes", .integer)
            t.column("session_uri", .text)
            // A Drive resumable-upload session URI expires after about a week (SYNTHESIS.md).
            t.column("session_uri_expires_at", .text)
            t.column("attempt_count", .integer).notNull().defaults(to: 0)
            t.column("next_attempt_at", .text)
            t.column("state", .text).notNull()
            t.column("lease_owner", .text)
            t.column("lease_heartbeat_at", .text)
            t.column("created_at", .text).notNull()
        }
        // Makes a duplicate in-flight transfer impossible to insert (R8, AC3).
        let nonTerminal = TransferState.nonTerminal
            .map { "'\($0.rawValue)'" }
            .joined(separator: ", ")
        try db.execute(
            sql: """
                CREATE UNIQUE INDEX transfers_unique_in_flight
                ON transfers(file_id, direction, requested_version)
                WHERE state IN (\(nonTerminal))
                """
        )
        // Queue scan: pending work, and lease reclaim (R9).
        try db.create(
            index: "transfers_on_state_lease",
            on: "transfers",
            columns: ["state", "lease_heartbeat_at"]
        )
        try db.create(
            index: "transfers_on_domain_state",
            on: "transfers",
            columns: ["domain_id", "state", "id"]
        )
    }

    private static func createPins(_ db: Database) throws {
        try db.create(table: "pins") { t in
            // Same reasoning as items: a shared-drive file pinned from two accounts is two rows.
            t.column("file_id", .text).notNull()
            t.column("domain_id", .text).notNull()
            t.primaryKey(["domain_id", "file_id"])
            t.column("account_id", .text).notNull()
            t.column("pinned_at", .text).notNull()
        }
        try db.create(table: "pin_membership") { t in
            t.column("pin_root_id", .text).notNull()
            t.column("file_id", .text).notNull()
            t.column("domain_id", .text).notNull()
            t.primaryKey(["domain_id", "pin_root_id", "file_id"])
            // COMPOSITE foreign key, because `pins` is now keyed (domain_id, file_id) and SQLite
            // requires a parent key to be collectively unique. A single-column reference to
            // pins(file_id) compiles and then fails at runtime with
            // `foreign key mismatch - "pin_membership" referencing "pins"`, which is how the test
            // suite caught it the moment the pins key became composite.
            t.foreignKey(
                ["domain_id", "pin_root_id"],
                references: "pins",
                columns: ["domain_id", "file_id"],
                onDelete: .cascade
            )
        }
        try db.create(
            index: "pin_membership_on_file",
            on: "pin_membership",
            columns: ["file_id"]
        )
    }

    private static func createConflicts(_ db: Database) throws {
        // Both surviving sides. There is no column and no enum case for "resolved by discarding
        // a side": both versions survive and the user deletes one (R11, DESIGN.md).
        try db.create(table: "conflicts") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("domain_id", .text).notNull()
            t.column("local_file_id", .text).notNull()
            t.column("local_display_name", .text).notNull()
            t.column("remote_file_id", .text).notNull()
            t.column("remote_display_name", .text).notNull()
            t.column("discovered_at", .text).notNull()
            t.column("resolution", .text).notNull()
        }
        try db.create(
            index: "conflicts_on_domain_resolution",
            on: "conflicts",
            columns: ["domain_id", "resolution"]
        )
    }

    private static func createErrors(_ db: Database) throws {
        try db.create(table: "errors") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("domain_id", .text).notNull()
            // Machine-readable class. Rate limiting, automatic eviction and offline are
            // representable as non-faults (R12, DESIGN.md Writing).
            t.column("error_class", .text).notNull()
            t.column("is_fault", .boolean).notNull()
            t.column("file_id", .text)
            t.column("message", .text).notNull()
            t.column("first_seen_at", .text).notNull()
            t.column("last_seen_at", .text).notNull()
            t.column("occurrence_count", .integer).notNull().defaults(to: 1)
        }
        // IFNULL rather than a plain unique index: SQLite treats NULLs as distinct, so two
        // file-less rows of the same class would both be allowed and R12's "one row per
        // condition" would not hold.
        try db.execute(
            sql: """
                CREATE UNIQUE INDEX errors_unique_condition
                ON errors(domain_id, error_class, IFNULL(file_id, ''))
                """
        )
    }

    /// R4a — the durable half of `purgeDomain(_:)`.
    ///
    /// A tombstone is written **before** `removeDomain` and outlives the deletes, because
    /// `removeDomain` returning does not mean the extension process has exited: Apple calls
    /// `invalidate()` "just before terminating your extension process", so an in-flight
    /// `createItem` / `modifyItem` callback can still commit afterwards and reinsert the rows the
    /// purge just deleted. Without the tombstone the corpse survives the purge.
    ///
    /// **The guard is a schema trigger rather than a Swift check in the coordinator, deliberately.**
    /// R4a asks for the coordinator to consult the tombstone on every sync-state write, but the
    /// coordinator receives an opaque closure and never learns which domain the write is for —
    /// several `ExtensionStoring` members (`deleteItems(fileIds:)`, `setLocalState(fileId:)`,
    /// `heartbeatTransfer(id:)`) do not carry a domain at all. A `BEFORE INSERT` / `BEFORE UPDATE`
    /// trigger keyed on the row's own `domain_id` covers every one of them, including a raw
    /// `db.execute` inside a `writeSyncState` block, and cannot be forgotten by a future write
    /// member. The rejection still surfaces through the coordinator as `StoreError`
    /// (`SyncStore.performWrite` translates it), which is the runtime path R4a asks for.
    private static func createDomainTombstones(_ db: Database) throws {
        try db.create(table: "domain_tombstones") { t in
            t.primaryKey("domain_id", .text).notNull()
            t.column("purged_at", .text).notNull()
        }
        for table in StoreLayout.tombstoneGuardedTables {
            for event in ["INSERT", "UPDATE"] {
                try db.execute(
                    sql: """
                        CREATE TRIGGER \(table)_reject_tombstoned_\(event.lowercased())
                        BEFORE \(event) ON \(table)
                        WHEN EXISTS (
                            SELECT 1 FROM domain_tombstones WHERE domain_id = NEW.domain_id
                        )
                        BEGIN
                            SELECT RAISE(ABORT, '\(StoreLayout.tombstoneRejectionMessage)');
                        END
                        """
                )
            }
        }
    }

    private static func createCommands(_ db: Database) throws {
        try db.create(table: "commands") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("domain_id", .text).notNull()
            t.column("name", .text).notNull()
            // JSON. Never credential material (R16).
            t.column("payload", .text).notNull()
            t.column("enqueued_at", .text).notNull()
            t.column("state", .text).notNull()
            t.column("acknowledged_at", .text)
            t.column("acknowledgement", .text)
        }
        try db.create(
            index: "commands_on_domain_state",
            on: "commands",
            columns: ["domain_id", "state", "id"]
        )
    }
}
