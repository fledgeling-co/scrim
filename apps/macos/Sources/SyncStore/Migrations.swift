import Foundation
import GRDB

public enum SchemaVersion {
    /// The version the head schema produces. Recorded in `PRAGMA user_version` by each migration.
    public static let head: Int = 9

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
        registerV2(&migrator)
        registerV3(&migrator)
        registerV4(&migrator)
        registerV5(&migrator)
        registerV6(&migrator)
        registerV7(&migrator)
        registerV8(&migrator)
        registerV9(&migrator)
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
            try createWorkingSetMembership(db)
            try createSyncSettings(db)
            try createSyncStatus(db)
            try createChangeJournal(db)
            try createPageCursors(db)
            // Last: its triggers are created over this migration's own frozen list, so every
            // table it guards has to exist by the time it runs.
            try createDomainTombstones(db)
            try setSchemaVersion(db, 1)
        }
    }

    private static func createWorkingSetMembershipTable(
        _ db: Database,
        vocabulary: [String],
        named name: String = "working_set_membership"
    ) throws {
        let list = vocabulary.map { "'\($0)'" }.joined(separator: ", ")
        try db.create(table: name) { t in
            t.column("domain_id", .text).notNull()
            t.column("file_id", .text).notNull()
            t.column("reason", .text).notNull().check(sql: "reason IN (\(list))")
            t.column("added_at", .text).notNull()
            t.primaryKey(["domain_id", "file_id", "reason"])
        }
    }

    private static func createWorkingSetMembershipIndex(_ db: Database) throws {
        // Membership questions are always "is this item in the set" and "what is in the set for
        // this domain", both of which the primary key already orders; this index serves the
        // reason-scoped sweep a feature does when it clears its own reason wholesale.
        try db.create(
            index: "working_set_on_domain_reason",
            on: "working_set_membership",
            columns: ["domain_id", "reason", "file_id"]
        )
    }

    /// v2 — SCR-0009 widens the working-set reason vocabulary with `attention`.
    ///
    /// SQLite cannot alter a CHECK constraint, so the table is rebuilt: new table, copy, drop,
    /// rename, then the index and the two tombstone triggers, which go with the dropped table.
    /// Forward-only and lossless (R14) — every membership row survives, which matters because a
    /// dropped row would silently take an item out of the working set and stop its updates
    /// reaching Finder.
    ///
    /// Widening a CHECK cannot reject an existing row, so there is no data to repair; the
    /// migration exists because a database already at v1 would otherwise reject the new reason at
    /// the boundary, with the write failing and the badge simply never appearing.
    private static func registerV2(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration(SchemaVersion.migrationIdentifier(2)) { db in
            try createWorkingSetMembershipTable(
                db,
                vocabulary: WorkingSetReason.allCases.map(\.rawValue),
                named: "working_set_membership_v2"
            )
            try db.execute(
                sql: """
                    INSERT INTO working_set_membership_v2 (domain_id, file_id, reason, added_at)
                    SELECT domain_id, file_id, reason, added_at FROM working_set_membership
                    """
            )
            try db.drop(table: "working_set_membership")
            try db.rename(table: "working_set_membership_v2", to: "working_set_membership")
            try createWorkingSetMembershipIndex(db)
            try createTombstoneTriggers(db, tables: ["working_set_membership"])
            try setSchemaVersion(db, 2)
        }
    }

    /// V2 — the `transfers` reshape SCR-0007 clause 21a needs, as a forward-only migration.
    ///
    /// It is a separate migration rather than an edit to `registerV1` because a schema is only
    /// forward-only if the earlier version stays reachable: the AC2 fixture mechanism materialises
    /// a database *at* v1 and carries it forward, and that stops being a test of anything the
    /// moment v1 is quietly rewritten to mean what v2 means.
    ///
    /// Every column is nullable or defaulted, so an existing row survives it. `item_identifier` is
    /// the one the spec calls required; it lands `NOT NULL DEFAULT ''` because a migration cannot
    /// invent an identifier for a row already on disk. The requirement is enforced where it can
    /// be — `TransferJournal` refuses to commit an upload row without one, and
    /// `claimTransfer(domainId:itemIdentifier:owner:)` never matches the empty string, so a
    /// legacy row cannot be claimed by a replayed callback.
    private static func registerV3(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration(SchemaVersion.migrationIdentifier(3)) { db in
            let operations = TransferOperation.allCases
                .map { "'\($0.rawValue)'" }
                .joined(separator: ", ")
            try db.alter(table: "transfers") { t in
                t.add(column: "item_identifier", .text).notNull().defaults(to: "")
                t.add(column: "operation", .text)
                t.add(column: "clone_path", .text)
                t.add(column: "confirmed_offset", .integer).notNull().defaults(to: 0)
                t.add(column: "idempotency_key", .text)
                t.add(column: "completed_at", .text)
                // The raw rejection, unclassified. SCR-0018 owns the classification; keeping the
                // status and reason means a failure class nobody has captured yet can be
                // classified from a real response rather than from a guess (SCR-0007 R20).
                t.add(column: "failure_status", .integer)
                t.add(column: "failure_reason", .text)
                t.add(column: "failure_body", .text)
            }
            // A closed vocabulary, checked at the boundary like `working_set_membership.reason`.
            // NULL is legal and means "a download row": a download has a direction and no
            // operation, and a `download` case here would be a second spelling of `direction`.
            try db.execute(
                sql: """
                    CREATE TRIGGER transfers_reject_unknown_operation_insert
                    BEFORE INSERT ON transfers
                    WHEN NEW.operation IS NOT NULL AND NEW.operation NOT IN (\(operations))
                    BEGIN
                        SELECT RAISE(ABORT, 'unknown transfer operation');
                    END
                    """
            )
            try db.execute(
                sql: """
                    CREATE TRIGGER transfers_reject_unknown_operation_update
                    BEFORE UPDATE ON transfers
                    WHEN NEW.operation IS NOT NULL AND NEW.operation NOT IN (\(operations))
                    BEGIN
                        SELECT RAISE(ABORT, 'unknown transfer operation');
                    END
                    """
            )
            // The replay claim's read path: "the non-terminal row for this item identifier in this
            // domain". Not `claimNextTransfer`'s scan, which is ordered by id and is the wrong
            // shape here — the system's replayed callback is the driver, so a row is attached to
            // by identity rather than picked off a queue (SCR-0007 clause 22a).
            try db.create(
                index: "transfers_on_domain_item_state",
                on: "transfers",
                columns: ["domain_id", "item_identifier", "state"]
            )
            // The midnight prune reads `completed` rows oldest-first within a domain.
            try db.create(
                index: "transfers_on_domain_completed_at",
                on: "transfers",
                columns: ["domain_id", "state", "completed_at"]
            )
            try createItemAttributes(db)
            try setSchemaVersion(db, 3)
        }
    }

    /// SCR-0007 R23 — extended attributes and Finder tags, keyed by Drive `fileId`.
    ///
    /// A table rather than columns on `items`, because the set is open: an item carries however
    /// many xattrs the applications that touched it wrote, and a column per key is not a schema.
    /// The local store is chosen over Drive `appProperties` — the cross-device alternative the
    /// research names — because Scrim is a single-device client at first release and
    /// `appProperties` would cost a Drive write on every tag change. Revisit if a second device
    /// ever shares an account.
    ///
    /// It is guarded by the domain tombstone like every other sync-state table: an in-flight
    /// `modifyItem` can still commit after `purgeDomain` has run.
    private static func createItemAttributes(_ db: Database) throws {
        try db.create(table: "item_attributes") { t in
            t.column("domain_id", .text).notNull()
            t.column("file_id", .text).notNull()
            t.column("attribute_key", .text).notNull()
            t.column("attribute_value", .blob).notNull()
            t.column("updated_at", .text).notNull()
            t.primaryKey(["domain_id", "file_id", "attribute_key"])
        }
        try createTombstoneTriggers(db, tables: ["item_attributes"])
    }

    /// v4 — SCR-0013's counters.
    ///
    /// `errors` answers "what condition is this domain in"; nothing before this answers "how many
    /// times did this happen". SCR-0013 needs both a query count and a quota-units total, and a
    /// feature that opened its own store beside this one would put two files behind one App Group
    /// lock. One row per `(domain_id, key)`, and the key is a **closed vocabulary from the code**,
    /// never caller text — which is what makes "the user's query string never reaches diagnostics"
    /// a property of the schema rather than a promise about call sites.
    ///
    /// It is v4 rather than the v2 the branch wrote: SCR-0009 took v2 and SCR-0007 took v3 while
    /// this was in flight. Three items each authored "the next migration" against the same number,
    /// which is a corrupt sequence rather than a merge nuisance, and the number is decided by
    /// landing order.
    private static func registerV4(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration(SchemaVersion.migrationIdentifier(4)) { db in
            try createCounters(db)
            // The v1 trigger loop has already run for an existing database, so the new table gets
            // its own guard here. Without it a counter increment arriving after `purgeDomain`
            // would recreate a row for a domain that no longer exists.
            try createTombstoneTriggers(db, tables: ["counters"])
            try setSchemaVersion(db, 4)
        }
    }

    /// SCR-0013 R21 and R25 — how often something happened, as opposed to what state it left.
    ///
    /// `value` is a signed integer and every write is an increment, so two processes counting the
    /// same event cannot lose one to a read-modify-write: the `ON CONFLICT` clause adds inside
    /// SQLite rather than in Swift.
    private static func createCounters(_ db: Database) throws {
        try db.create(table: "counters") { t in
            t.column("domain_id", .text).notNull()
            // A key from a code-declared vocabulary, never text from a user or a remote service.
            t.column("key", .text).notNull()
            t.column("value", .integer).notNull().defaults(to: 0)
            t.column("updated_at", .text).notNull()
            t.primaryKey(["domain_id", "key"])
        }
    }

    /// v5 — SCR-0011's two caches.
    ///
    /// `export_formats` holds the target types Drive offers for each Workspace source type, from
    /// `about.get`; `shortcut_resolutions` caches what a `.shortcut` points at, because resolving
    /// one per item during an enumeration is an N+1 the quota budget cannot absorb. `resolved_at`
    /// is what the invalidation triggers read — a cache is also what makes a mis-resolution
    /// persist across restarts.
    ///
    /// Both are additive `CREATE TABLE`s, so there is no data to carry forward and nothing an
    /// existing row can violate. Both carry the tombstone triggers, because a row landing after a
    /// purge is a corpse that survives the teardown.
    ///
    /// It is v5 rather than the v3 the branch wrote. Four items in this fleet each authored "the
    /// next migration" against a number that was free when they started — SCR-0009, SCR-0007,
    /// SCR-0013 and this one. The number is decided by landing order, not by authoring order.
    private static func registerV5(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration(SchemaVersion.migrationIdentifier(5)) { db in
            try createExportFormats(db)
            try createShortcutResolutions(db)
            try createTombstoneTriggers(db, tables: ["export_formats", "shortcut_resolutions"])
            try setSchemaVersion(db, 5)
        }
    }

    /// v6 — SCR-0017's conflict record.
    ///
    /// The v1 `conflicts` table carries the two `fileId`s, the two names and a resolution, which is
    /// enough to say *that* a conflict exists and nothing about it. Clause 14 needs the parent, the
    /// machine, both modification times, the cause, and the closure; clause 17a needs a journalled
    /// swap step; clause 20a needs the acknowledgement stamp; clause 20 needs to mark a trashed
    /// side without closing the record.
    ///
    /// **Before any row exists**, deliberately. A column set cannot be retrofitted once a shipped
    /// App Group database holds conflicts, and every column here is either nullable or defaulted so
    /// a database already carrying rows survives the migration.
    ///
    /// The two indexes are clause 15's and clause 20's read: "is this `fileId` either side of an
    /// open conflict". `conflictPage` cannot answer that — it pages a whole domain — and doing it
    /// with a scan would put a table walk inside every enumerated page's decoration resolve.
    /// The conflict causes **as v6 shipped them**, frozen as literals.
    ///
    /// Same lesson as `v1WorkingSetReasons`: this trigger's vocabulary was derived from
    /// `ConflictCause.allCases`, which makes the migration a function of the current source. Adding
    /// a case would retroactively change what the identifier `v6` produced, so two databases both
    /// recording `user_version = 6` could accept different causes. A later cause arrives in a later
    /// migration that rebuilds the trigger.
    static let v6ConflictCauses = ["contentDivergence", "uploadRace"]

    private static func registerV6(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration(SchemaVersion.migrationIdentifier(6)) { db in
            let causes = v6ConflictCauses.map { "'\($0)'" }.joined(separator: ", ")
            try db.alter(table: "conflicts") { t in
                t.add(column: "parent_file_id", .text).notNull().defaults(to: "")
                t.add(column: "machine_name", .text).notNull().defaults(to: "")
                t.add(column: "local_modified_at", .text)
                t.add(column: "remote_modified_at", .text)
                t.add(column: "cause", .text).notNull()
                    .defaults(to: ConflictCause.contentDivergence.rawValue)
                t.add(column: "closed_at", .text)
                t.add(column: "swap_step", .text)
                t.add(column: "closure_acknowledged_at", .text)
                t.add(column: "is_local_trashed", .boolean).notNull().defaults(to: false)
                t.add(column: "is_remote_trashed", .boolean).notNull().defaults(to: false)
            }
            // A closed vocabulary at the boundary, like `working_set_membership.reason` and
            // `transfers.operation`. A typo in a cause is rejected by SQLite rather than read back
            // later as an unknown string the row model has to guess at.
            for event in ["INSERT", "UPDATE"] {
                try db.execute(
                    sql: """
                        CREATE TRIGGER conflicts_reject_unknown_cause_\(event.lowercased())
                        BEFORE \(event) ON conflicts
                        WHEN NEW.cause NOT IN (\(causes))
                        BEGIN
                            SELECT RAISE(ABORT, 'unknown conflict cause');
                        END
                        """
                )
            }
            try db.create(
                index: "conflicts_on_domain_local_file",
                on: "conflicts",
                columns: ["domain_id", "local_file_id"]
            )
            try db.create(
                index: "conflicts_on_domain_remote_file",
                on: "conflicts",
                columns: ["domain_id", "remote_file_id"]
            )
            try setSchemaVersion(db, 6)
        }
    }

    /// v7 — SCR-0019 R11's fill state on `pin_membership`.
    ///
    /// Until now the table carried membership and nothing else: which items a pin root put in the
    /// pin set. A pin is a *commitment* whose execution outlives the process that made it, so the
    /// fill needs somewhere durable to say where each member got to. These three columns are that
    /// place, and there is deliberately **no queue table beside them** — non-terminal rows *are*
    /// the queue, so resume is a query and there is one representation that cannot disagree with
    /// itself (SCR-0019 D4).
    ///
    /// Three properties of this migration are load-bearing:
    ///
    /// - **The vocabulary is a literal**, `v7PinMembershipStates`, never `PinMembershipState`
    ///   `.allCases`. A migration written against a live constant stops being a migration: v1
    ///   derived its working-set CHECK that way and a v1 database silently already accepted
    ///   SCR-0009's `attention`, which made v2 a provable no-op. Adding a state after this ships is
    ///   a v7, not an edit here.
    /// - **Every column is defaulted or nullable**, because an existing pin's rows are already on
    ///   disk and a migration cannot invent a state for them. They land `pendingEnumeration`, which
    ///   is the honest "we do not know what this needs yet" — `FillClassifier` moves a row whose
    ///   item turns out to be a blob straight to `pendingDownload` on the first pass.
    /// - **`state_changed_at` is nullable** rather than defaulted to the empty string, so a row
    ///   carried forward reads as "never transitioned" instead of decoding a sentinel date.
    private static func registerV7(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration(SchemaVersion.migrationIdentifier(7)) { db in
            let states = v7PinMembershipStates.map { "'\($0)'" }.joined(separator: ", ")
            try db.alter(table: "pin_membership") { t in
                t.add(column: "state", .text)
                    .notNull()
                    .defaults(to: PinMembershipState.pendingEnumeration.rawValue)
                    .check(sql: "state IN (\(states))")
                // Nullable: the size of an item nobody has enumerated yet is not zero, it is
                // unknown, and a zero here would make a pre-flight floor read as a total.
                t.add(column: "byte_size", .integer)
                t.add(column: "state_changed_at", .text)
            }
            // The fill's own read: "the non-terminal rows for this domain", ordered so the scan is
            // bounded and resumable (SCR-0001 R19). The primary key already serves the per-root
            // reads, which are prefixed by `(domain_id, pin_root_id)`.
            try db.create(
                index: "pin_membership_on_domain_state",
                on: "pin_membership",
                columns: ["domain_id", "state", "pin_root_id", "file_id"]
            )
            try setSchemaVersion(db, 7)
        }
    }

    /// The fill-state vocabulary **as v7 shipped it**, frozen as literals for the reason
    /// `v1WorkingSetReasons` is frozen: a migration identifier has to mean exactly one schema.
    ///
    /// `PinMembershipStateVocabularyTests` asserts this list and `PinMembershipState.allCases`
    /// still agree, so a seventh case cannot be added without either a v7 migration or a failing
    /// test — which is the difference between a frozen literal and a stale one.
    static let v7PinMembershipStates = [
        "pendingEnumeration", "pendingDownload", "requested", "materialized",
        "skippedWorkspaceDoc", "failed",
    ]

    /// v8 — SCR-0016's run record, and the timestamps clause 16 has to sort on.
    ///
    /// It is v8 rather than the v7 this branch was authored against: SCR-0019 took v7 while this
    /// was in flight. Four items in this fleet have now each written "the next migration" against
    /// a number that was free when they started, and the number is decided by landing order.
    ///
    /// Three things it adds, and one it deliberately does not:
    ///
    /// - **`eviction_runs`**, clause 3's record. The run has to survive the extension being torn
    ///   down mid-run and the host being quit (A5), and clause 20's diagnostics record is *this
    ///   row* rather than a second write beside it — two writes over one event is how a
    ///   diagnostics log comes to disagree with the surface the user saw.
    /// - **`eviction_blockers`**, one row per offending item. A child table rather than a JSON
    ///   column on the run, because clause 4 identifies blockers per item and a report that has
    ///   to parse a blob to count them is a report that will eventually count them twice.
    /// - **`items.last_access_at` / `items.last_materialized_at`.** `items` carried
    ///   `is_materialized` and `local_bytes` and **no time at all**, so clause 16's LRU ordering
    ///   had nothing to sort on and the system exposes no ordering of its own. Both are nullable:
    ///   an item nobody has stamped has an *unknown* last access, not an access at the epoch, and
    ///   the ordering falls back through `COALESCE` rather than treating a sentinel as a date.
    /// - It does **not** add a ceiling column. Clause 15's default is "let macOS manage it" and
    ///   the control is a Settings surface this spec does not own; a column here would be schema
    ///   for a preference nothing writes.
    ///
    /// Both vocabularies below are **frozen literals**, never `EvictionReason.allCases` or
    /// `EvictionTerminationReason.allCases`. v1 derived its working-set CHECK from a live enum and
    /// a v1 database silently already accepted a reason v1 never shipped, which made the migration
    /// that widened it a provable no-op; the same mistake here would let two databases both
    /// recording `user_version = 8` accept different reasons.
    private static func registerV8(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration(SchemaVersion.migrationIdentifier(8)) { db in
            let reasons = v8EvictionReasons.map { "'\($0)'" }.joined(separator: ", ")
            let terminations = v8EvictionTerminationReasons
                .map { "'\($0)'" }
                .joined(separator: ", ")
            let triggers = v8EvictionTriggers.map { "'\($0)'" }.joined(separator: ", ")

            try db.create(table: "eviction_runs") { t in
                t.primaryKey("run_id", .text).notNull()
                t.column("domain_id", .text).notNull()
                // JSON. Provenance for a report, never a query key.
                t.column("targets_json", .text).notNull().defaults(to: "[]")
                t.column("trigger", .text).notNull().check(sql: "trigger IN (\(triggers))")
                t.column("bytes_considered", .integer).notNull().defaults(to: 0)
                t.column("bytes_freed", .integer).notNull().defaults(to: 0)
                t.column("items_evicted", .integer).notNull().defaults(to: 0)
                t.column("items_examined", .integer).notNull().defaults(to: 0)
                t.column("pass_count", .integer).notNull().defaults(to: 0)
                t.column("termination_reason", .text).notNull()
                    .check(sql: "termination_reason IN (\(terminations))")
                t.column("cleared_pin_roots_json", .text).notNull().defaults(to: "[]")
                t.column("started_at", .text).notNull()
                // Null while the run is in flight. A5 — the host may be quit when a
                // Finder-initiated run completes, so an unfinished row is a real state rather
                // than a corrupt one.
                t.column("completed_at", .text)
            }
            // "The most recent run for this domain", which is what A5's next-launch surface reads.
            try db.create(
                index: "eviction_runs_on_domain_started",
                on: "eviction_runs",
                columns: ["domain_id", "started_at"]
            )

            try db.create(table: "eviction_blockers") { t in
                t.column("run_id", .text).notNull()
                t.column("domain_id", .text).notNull()
                t.column("item_identifier", .text).notNull()
                // NOT NULL, because clause 4 requires a name and R6's fallback resolves at the
                // URL translation rather than in the view. A blocker with nothing to show is not
                // representable.
                t.column("display_name", .text).notNull()
                t.column("reason", .text).notNull().check(sql: "reason IN (\(reasons))")
                t.column("is_retryable", .boolean).notNull()
                // Clause 6 — what the system actually raised, kept whatever the mapped reason is.
                t.column("raw_error_domain", .text)
                t.column("raw_error_code", .integer)
                t.primaryKey(["run_id", "item_identifier"])
            }

            try db.alter(table: "items") { t in
                t.add(column: "last_access_at", .text)
                t.add(column: "last_materialized_at", .text)
            }
            // Clause 16's candidate scan: least-recently-used first within a domain, over
            // materialized rows only.
            try db.create(
                index: "items_on_domain_materialized_access",
                on: "items",
                columns: ["domain_id", "is_materialized", "last_access_at"]
            )

            // The v1 trigger loop has already run for an existing database, so both new tables
            // carry their own guard here. A blocker row landing after `purgeDomain` is a corpse
            // that survives the teardown, exactly like every other domain-scoped row.
            try createTombstoneTriggers(db, tables: ["eviction_runs", "eviction_blockers"])
            try setSchemaVersion(db, 8)
        }
    }

    /// v9 — SCR-0020's `accounts` table: the durable account record.
    ///
    /// This is the table whose absence made nineteen merged items unreachable. SCR-0002 R16
    /// depended on the `AccountRecordStore` *protocol* so the credential layer could be built
    /// ahead of a concrete store; SCR-0001 shipped without ever conforming to it, so the only
    /// conformance in `Sources/` was an in-memory dictionary. Two consequences followed, and this
    /// migration is what removes both: sign in, quit, relaunch and you were signed out, and the
    /// File Provider extension could never see the account **even within one launch**, because a
    /// dictionary in the host's address space does not cross a process boundary.
    ///
    /// Four properties are load-bearing.
    ///
    /// - **The column set and all three CHECK vocabularies are frozen literals**, never
    ///   `AccountConnectionState.allCases` or `AuthErrorClass.allCases`. `registerV1` derived its
    ///   working-set CHECK from a live enum, so a v1 database already accepted a reason v1 never
    ///   shipped and the migration that widened it was a provable no-op. A migration identifier
    ///   has to mean exactly one schema; a case added after this ships arrives in a v10.
    /// - **`domain_state` is split across two columns.** `AccountDomainState` carries an
    ///   associated value in one case (`removalInterrupted(lastCompletedStep:)`), and encoding
    ///   the whole enum as JSON would make "which accounts are mid-teardown" a string scan
    ///   instead of a query. The tag is the constrained column and the step rides beside it,
    ///   nullable because SCR-0004 R21c's step is genuinely `nil` when the sequence failed on its
    ///   very first step.
    /// - **`domain_identifier` is UNIQUE.** Every identifier is minted per account
    ///   (`DomainIdentifier.mint`), and the extension resolves *its* account by asking this table
    ///   which record owns the domain it was constructed for. Two records claiming one domain
    ///   would make that lookup ambiguous, and the wrong answer mounts one account's Drive under
    ///   another's Finder location — so it fails at the boundary rather than resolving to
    ///   whichever row happened to sort first.
    /// - **No tombstone trigger, and the table is not in `StoreLayout.domainScopedTables`** — a
    ///   deliberate divergence from "every new table carries its own guard", for the reason
    ///   `commands` and `sync_settings` are already exempt: this is durable *identity*, not domain
    ///   sync state. SCR-0004's removal sequence writes the tombstone at step one and deletes the
    ///   account record at step six, and marks the record with the step it reached whenever any
    ///   step in between throws. A guard here would reject that bookkeeping write and replace the
    ///   real failure with a tombstone rejection; a purge here would delete the record five steps
    ///   before the sequence means to, leaving nothing to mark.
    private static func registerV9(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration(SchemaVersion.migrationIdentifier(9)) { db in
            let connectionStates = v9ConnectionStates.map { "'\($0)'" }.joined(separator: ", ")
            let errorClasses = v9ErrorClasses.map { "'\($0)'" }.joined(separator: ", ")
            let domainStates = v9DomainStateTags.map { "'\($0)'" }.joined(separator: ", ")

            try db.create(table: "accounts") { t in
                // The Google account identifier (the `sub` claim), never the email: an email can
                // be reassigned and the identifier cannot.
                t.primaryKey("account_id", .text).notNull()
                t.column("email", .text).notNull()
                // Nullable: an ID token need not carry a name, and an empty string would read as
                // "the user is called nothing" rather than "we were not told".
                t.column("display_name", .text)
                t.column("domain_identifier", .text).notNull()
                t.column("connection_state", .text).notNull()
                    .check(sql: "connection_state IN (\(connectionStates))")
                t.column("last_error_class", .text).notNull()
                    .check(sql: "last_error_class IN (\(errorClasses))")
                t.column("domain_state", .text).notNull()
                    .check(sql: "domain_state IN (\(domainStates))")
                // Only meaningful while `domain_state` is `removalInterrupted`, and nullable even
                // then (SCR-0004 R21c).
                t.column("domain_state_step", .text)
                t.column("connection_ended_at", .text)
            }
            try db.create(
                index: "accounts_on_domain_identifier",
                on: "accounts",
                columns: ["domain_identifier"],
                unique: true
            )
            try setSchemaVersion(db, 9)
        }
    }

    /// `AccountConnectionState` **as v9 shipped it**, frozen as literals.
    ///
    /// `AccountVocabularyTests` asserts this list and `AccountConnectionState.allCases` still
    /// agree, so a fourth case cannot be added without either a v10 migration or a failing test —
    /// which is the difference between a frozen literal and a stale one.
    static let v9ConnectionStates = ["connected", "needsReauthorization", "signedOut"]

    /// `AuthErrorClass` as v9 shipped it, frozen for the same reason.
    static let v9ErrorClasses = ["none", "notConfigured", "cancelled", "transient", "terminal"]

    /// The `AccountDomainState` **tags** as v9 shipped them, frozen for the same reason. The
    /// associated value of `removalInterrupted` lives in `domain_state_step`, not here.
    static let v9DomainStateTags = ["healthy", "unregisterable", "removalInterrupted"]

    /// The eviction reason vocabulary **as v8 shipped it**, frozen as literals.
    ///
    /// `nonEvictableChildren` is absent for the same reason it is not an `EvictionReason` case: a
    /// directory failure is unwrapped into its offenders (clause 4), so a blocker row carrying it
    /// would be a report naming the parent instead of the files. `EvictionVocabularyTests`
    /// asserts this list and `EvictionReason.allCases` still agree, so a seventh reason cannot be
    /// added without either a v9 migration or a failing test.
    static let v8EvictionReasons = [
        "notUploaded", "localChanges", "keptOffline", "openElsewhere", "hardLinked", "unknown",
    ]

    static let v8EvictionTerminationReasons = ["completed", "capped", "cancelled"]

    static let v8EvictionTriggers = ["finderAction", "storagePanel", "cacheCeiling"]

    private static func createExportFormats(_ db: Database) throws {
        try db.create(table: "export_formats") { t in
            t.column("domain_id", .text).notNull()
            // The Drive `mimeType` of the document being exported.
            t.column("source_mime_type", .text).notNull()
            // One target Drive offers for it.
            t.column("export_mime_type", .text).notNull()
            t.column("read_at", .text).notNull()
            t.primaryKey(["domain_id", "source_mime_type", "export_mime_type"])
        }
    }

    private static func createShortcutResolutions(_ db: Database) throws {
        try db.create(table: "shortcut_resolutions") { t in
            t.column("domain_id", .text).notNull()
            t.column("shortcut_file_id", .text).notNull()
            t.primaryKey(["domain_id", "shortcut_file_id"])
            // Null where the target could not be resolved at all — clause 24's `.glink` fallback
            // is a *resolution*, and caching it is what stops a 404 target being re-requested on
            // every enumeration.
            t.column("target_file_id", .text)
            // The **live** MIME type from `files.get`. `shortcutDetails.targetMimeType` is a
            // create-time snapshot and is never written here.
            t.column("target_mime_type", .text)
            t.column("target_web_view_link", .text)
            t.column("target_resource_key", .text)
            // Clause 24 — true when the resolution failed and the shortcut presents as `.glink`.
            t.column("is_unresolvable", .boolean).notNull().defaults(to: false)
            // Clause 22's third invalidation trigger reads this.
            t.column("resolved_at", .text).notNull()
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
            // Stored rather than recomputed from the row on the way out. The derivation
            // (SCR-0005 clause 5) reads `parents` and the Drive capability subset, and the row
            // keeps only the canonical parent and no capabilities — so a second derivation at
            // emit time would quietly disagree with the one that wrote the row, and AC18 asserts
            // on the bytes the enumerator emits. One derivation, one column.
            t.column("metadata_version", .text).notNull().defaults(to: "")
            t.column("is_trashed", .boolean).notNull().defaults(to: false)
            t.column("is_shortcut", .boolean).notNull().defaults(to: false)
            t.column("shortcut_target_id", .text)
            t.column("is_workspace_doc", .boolean).notNull().defaults(to: false)
            // The rest of the consolidated field list in spec-SCR-0001 ("Everything other specs
            // need from this schema, in one place"). Every one is free to request — widening
            // `fields` on a `files.list` does not change the call's 100-unit cost — so the only
            // reason any of them was missing is that nobody wrote it down, and three downstream
            // specs were found depending on a field nobody captured. Column names carry this
            // schema's snake_case + `is_`/`has_` conventions; the Drive field each maps from is
            // named beside it.
            t.column("resource_key", .text)  // Drive `resourceKey`   — SCR-0011 c18/c22
            t.column("web_view_link", .text)  // Drive `webViewLink`  — SCR-0010 R9, SCR-0011 c22
            t.column("thumbnail_link", .text)  // Drive `thumbnailLink`    — SCR-0012 R3
            t.column("thumbnail_version", .text)  // Drive `thumbnailVersion` — SCR-0012 R3
            // `hasThumbnail` is separate from `thumbnail_link` being null on purpose: Drive
            // documents `thumbnailLink` as short-lived, so an absent link means "the link we
            // stored expired", while `hasThumbnail == false` means "there is no preview".
            t.column("has_thumbnail", .boolean).notNull().defaults(to: false)
            t.column("is_shared", .boolean).notNull().defaults(to: false)  // Drive `shared`
            t.column("is_owned_by_me", .boolean).notNull().defaults(to: false)  // `ownedByMe`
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
            // One row per **change log** (SCR-0005 clause 18): the user log under
            // `ChangeLogScope.userLog`'s sentinel and one row per shared drive under its
            // `driveId`. Shared drives keep change logs separate from the user's — Google's
            // `about-changelogs`: "After a file is moved to a shared drive, that shared drive
            // change log continues logging changes for that file, not the user change log" — so
            // an N-drive account has N+1 token rows, not one.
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
            // SCR-0005 clause 24 — while backing off, the extension records a rate-limited state
            // and the time it will next try. Neither is an error to the user (`is_fault` is false
            // for `rateLimited`); this is the row a surface reads to say "resuming in …".
            t.column("next_attempt_at", .text)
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
    /// one `ExtensionStoring` member (`heartbeatTransfer(id:)`) does not carry a domain at all —
    /// `deleteItems` and `setLocalState` were two more until they were re-keyed on
    /// `(domain_id, file_id)`, and the trigger covered them while they were not. A `BEFORE INSERT` / `BEFORE UPDATE`
    /// trigger keyed on the row's own `domain_id` covers every one of them, including a raw
    /// `db.execute` inside a `writeSyncState` block, and cannot be forgotten by a future write
    /// member. The rejection still surfaces through the coordinator as `StoreError`
    /// (`SyncStore.performWrite` translates it), which is the runtime path R4a asks for.
    private static func createDomainTombstones(_ db: Database) throws {
        try db.create(table: "domain_tombstones") { t in
            t.primaryKey("domain_id", .text).notNull()
            t.column("purged_at", .text).notNull()
        }
        try createTombstoneTriggers(db, tables: v1TombstoneGuardedTables)
    }

    /// The guarded set **as it stood at v1**, frozen.
    ///
    /// A migration written against a moving constant stops being a migration: adding a table to
    /// `StoreLayout.tombstoneGuardedTables` would make v1 try to create a trigger on a table v1
    /// does not have, and a database that migrated cleanly last week would fail to open. Each
    /// migration guards the tables it creates.
    private static let v1TombstoneGuardedTables = [
        "items", "sync_anchors", "transfers", "pins", "pin_membership", "conflicts", "errors",
        "working_set_membership", "change_journal", "page_cursors", "sync_status",
    ]

    static func createTombstoneTriggers(_ db: Database, tables: [String]) throws {
        for table in tables {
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

    /// SCR-0005 clause 20 — working-set membership, **with a reason**.
    ///
    /// The removal rule this table exists to make expressible is "remove when no reason remains",
    /// not "remove when not materialized". An item can be in the working set for several
    /// independent reasons at once (materialized *and* pinned *and* carrying a pending upload),
    /// and each owning feature clears only its own. One row per `(domain, file, reason)` is what
    /// makes that a delete of one row rather than a read-modify-write of a bitmask.
    ///
    /// The reason vocabulary is `WorkingSetReason`, frozen here at the set v1 shipped —
    /// SCR-0005 writes only `materialized`, but SCR-0015 (`pinned`), SCR-0007 (`pendingUpload`)
    /// and SCR-0017 (`conflict`) must be able to write theirs without a schema change. A reason
    /// added after v1 arrives in its own migration; see `v1WorkingSetReasons`. Stored as
    /// text so an unknown reason from a newer build is preserved rather than truncated to a
    /// neighbour, and constrained by a CHECK so a typo is rejected at the boundary.
    private static func createWorkingSetMembership(_ db: Database) throws {
        try createWorkingSetMembershipTable(db, vocabulary: v1WorkingSetReasons)
        try createWorkingSetMembershipIndex(db)
    }

    /// The reason vocabulary **as v1 shipped it**, frozen as literals.
    ///
    /// It was originally derived from `WorkingSetReason.allCases`, which made the v1 schema a
    /// function of the current source: SCR-0009 added `attention`, and v1 then created a table
    /// that already accepted it — so `registerV2`, whose entire job is to widen that CHECK, was a
    /// no-op on every database and could not be shown to do anything. Worse, two databases both
    /// recording `user_version = 1` could carry different CHECK constraints depending on which
    /// build created them. A migration identifier has to mean one schema, so v1's list is a
    /// snapshot and every later case arrives in a later migration.
    static let v1WorkingSetReasons = [
        "materialized", "pinned", "pending_upload", "conflict", "favorite", "recent",
    ]

    /// SCR-0005 clause 22 — the poll interval, read from the store on every tick.
    ///
    /// Deliberately a row rather than a `UserDefaults` value: the extension is a separate process
    /// with its own defaults domain, and clause 22 requires a change to apply *without restarting
    /// the extension*, which means the extension must be able to re-read it at will.
    private static func createSyncSettings(_ db: Database) throws {
        try db.create(table: "sync_settings") { t in
            t.primaryKey("domain_id", .text).notNull()
            t.column("poll_interval_seconds", .integer).notNull()
            t.column("updated_at", .text).notNull()
        }
    }

    /// SCR-0005 clauses 9, 18, 26 and 27 — the per-domain scalars enumeration publishes.
    ///
    /// `anchor_generation` is the fixed-width key clause 18 hands the system in place of the
    /// change-log tokens themselves: ten shared drives' tokens serialised together exceed the
    /// 500-byte sync-anchor cap, and an oversized anchor is treated as *permanently expired* with
    /// no error reported (`NSFileProviderEnumerating.h`).
    ///
    /// The counts are plain integers with no formatting, thousands separators or units (clause
    /// 27); how they are rendered belongs to SCR-0008/SCR-0009.
    private static func createSyncStatus(_ db: Database) throws {
        try db.create(table: "sync_status") { t in
            t.primaryKey("domain_id", .text).notNull()
            t.column("anchor_generation", .integer).notNull().defaults(to: 0)
            /// The oldest generation the change journal can still answer for. An anchor older
            /// than this is genuinely expired and `syncAnchorExpired` is the honest reply.
            t.column("oldest_retained_generation", .integer).notNull().defaults(to: 0)
            t.column("enumerated_count", .integer).notNull().defaults(to: 0)
            t.column("containers_known", .integer).notNull().defaults(to: 0)
            t.column("containers_enumerated", .integer).notNull().defaults(to: 0)
            t.column("estimated_total", .integer)
            // Clause 26 — the estimate has no Drive endpoint behind it, so it is written with a
            // flag saying so and the surface says "about".
            t.column("total_is_estimate", .boolean).notNull().defaults(to: true)
            // Clause 9 / AC2 — the page size the extension actually asked Drive for.
            t.column("last_page_size", .integer)
            t.column("updated_at", .text).notNull()
        }
    }

    /// SCR-0005 clauses 15 and 16 — what `enumerateChanges(for:from:)` answers from.
    ///
    /// The sync anchor is a generation key, so "what changed since anchor G" has to be answerable
    /// from stored history: `items` alone cannot answer it, because a permanently deleted file
    /// leaves no row. Each applied change appends one row at the generation the delta batch
    /// committed, carrying the parent the item had *at that moment* so a folder enumerator can
    /// filter to its own container for a move-out as well as a move-in.
    ///
    /// Rows older than `sync_status.oldest_retained_generation` are pruned; an anchor pointing
    /// before that boundary gets `syncAnchorExpired`, which is expensive (the system drops its own
    /// cache) and therefore bounded by a generous retention rather than a tight one.
    private static func createChangeJournal(_ db: Database) throws {
        try db.create(table: "change_journal") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("domain_id", .text).notNull()
            t.column("generation", .integer).notNull()
            t.column("file_id", .text).notNull()
            t.column("drive_id", .text)
            t.column("parent_id", .text)
            t.column("kind", .text).notNull()
            t.column("in_working_set", .boolean).notNull().defaults(to: false)
            t.column("recorded_at", .text).notNull()
        }
        try db.create(
            index: "change_journal_on_domain_generation",
            on: "change_journal",
            columns: ["domain_id", "generation", "id"]
        )
    }

    /// SCR-0005 clause 8 — the spill for a page that would not fit in 500 bytes.
    ///
    /// A Drive `nextPageToken` is normally short enough to travel inside the page itself, but
    /// Google documents no upper bound on it, and a page over 500 bytes *silently interrupts the
    /// enumeration* rather than erroring. When the composed page would exceed the cap the
    /// continuation state is written here and the page carries a fixed-width key instead.
    ///
    /// The column is `drive_cursor`, not `page_token`: AC6(b)'s credential denylist is kept
    /// absolute, and this is a pagination cursor rather than credential material — the same
    /// reasoning as `sync_anchors.anchor_cursor`.
    private static func createPageCursors(_ db: Database) throws {
        try db.create(table: "page_cursors") { t in
            t.column("domain_id", .text).notNull()
            t.column("cursor_key", .text).notNull()
            t.column("drive_cursor", .text).notNull()
            t.column("created_at", .text).notNull()
            t.primaryKey(["domain_id", "cursor_key"])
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
