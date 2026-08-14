#if SCRIM_PIN_SPIKE

    import Foundation
    import GRDB
    import SyncStore

    /// The spike's own durable state: its own file, its own tables, and **no migration added to the
    /// shipping schema**.
    ///
    /// It opens through SCR-0001's `StoreConfiguration.makeConfiguration(label:)` so it inherits the
    /// WAL, busy-timeout and checkpoint discipline the shipping store measured, but it is a separate
    /// database. A spike table in the shipping store would be a migration that ships, which R1
    /// forbids and which no amount of `#if` around the Swift can undo.
    public final class SpikeStore: @unchecked Sendable {
        private let pool: DatabasePool
        public let url: URL

        public init(url: URL) throws {
            self.url = url
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            pool = try DatabasePool(
                path: url.path,
                configuration: StoreConfiguration.makeConfiguration(label: "pin-spike")
            )
            try migrate()
        }

        private func migrate() throws {
            var migrator = DatabaseMigrator()
            migrator.registerMigration("spike-v1") { db in
                try db.create(table: "spike_item") { table in
                    table.column("identifier", .text).primaryKey()
                    table.column("parent_identifier", .text)
                    table.column("is_folder", .boolean).notNull().defaults(to: false)
                    table.column("byte_size", .integer).notNull().defaults(to: 0)
                    table.column("state", .text).notNull()
                    table.column("content_version", .text)
                    table.column("updated_at", .datetime).notNull()
                }
                // AC9's index. The pin-set byte total is a `SUM` over rows, so it must not be a
                // table scan on a 10,000-row set either — and it must never be a filesystem walk,
                // which is the thing Oakley records as impossible with Apple's xattr scheme.
                try db.create(
                    index: "spike_item_state",
                    on: "spike_item",
                    columns: ["state"]
                )
                // Arm B's two queues. Separate tables rather than one with a `kind` column: the
                // caps are separately bounded (A4) and a shared table invites a shared claim query
                // that would let one queue starve the other.
                try db.create(table: "spike_folder_queue") { table in
                    table.column("identifier", .text).primaryKey()
                    table.column("enqueued_at", .datetime).notNull()
                    table.column("claimed", .boolean).notNull().defaults(to: false)
                }
                try db.create(table: "spike_blob_queue") { table in
                    table.column("identifier", .text).primaryKey()
                    table.column("enqueued_at", .datetime).notNull()
                    table.column("claimed", .boolean).notNull().defaults(to: false)
                }
                // R9 — the continuation token lives in the same transaction as the enqueue.
                try db.create(table: "spike_cursor") { table in
                    table.column("scope", .text).primaryKey()
                    table.column("token", .text)
                    table.column("updated_at", .datetime).notNull()
                }
            }
            try migrator.migrate(pool)
        }

        // MARK: - Items

        public func upsert(_ record: SpikeItemRecord) throws {
            try pool.write { db in try Self.upsert(record, in: db) }
        }

        static func upsert(_ record: SpikeItemRecord, in db: Database) throws {
            try db.execute(
                sql: """
                    INSERT INTO spike_item
                        (identifier, parent_identifier, is_folder, byte_size, state,
                         content_version, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(identifier) DO UPDATE SET
                        parent_identifier = excluded.parent_identifier,
                        is_folder = excluded.is_folder,
                        byte_size = excluded.byte_size,
                        state = excluded.state,
                        content_version = excluded.content_version,
                        updated_at = excluded.updated_at
                    """,
                arguments: [
                    record.identifier, record.parentIdentifier, record.isFolder, record.byteSize,
                    record.state.rawValue, record.contentVersion, record.updatedAt,
                ]
            )
        }

        public func item(_ identifier: String) throws -> SpikeItemRecord? {
            try pool.read { db in try Self.item(identifier, in: db) }
        }

        static func item(_ identifier: String, in db: Database) throws -> SpikeItemRecord? {
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM spike_item WHERE identifier = ?",
                    arguments: [identifier]
                )
            else { return nil }
            return Self.decode(row)
        }

        static func decode(_ row: Row) -> SpikeItemRecord {
            SpikeItemRecord(
                identifier: row["identifier"],
                parentIdentifier: row["parent_identifier"],
                isFolder: row["is_folder"],
                byteSize: row["byte_size"],
                state: SpikeItemState(rawValue: row["state"]) ?? .pending,
                contentVersion: row["content_version"],
                updatedAt: row["updated_at"]
            )
        }

        /// Applies the state machine rather than trusting the caller. `SpikeItemState.successors`
        /// refuses to leave a terminal state, so a resume that "retries" a materialized item — the
        /// duplicate transfer R12 counts — fails here instead of silently costing 200 units.
        public func transition(
            _ identifier: String,
            to next: SpikeItemState,
            contentVersion: String? = nil,
            at now: Date = Date()
        ) throws {
            try pool.write { db in
                guard var record = try Self.item(identifier, in: db) else {
                    throw SpikeStateError.illegalTransition(
                        identifier: identifier,
                        from: .pending,
                        to: next
                    )
                }
                guard record.state.canTransition(to: next) else {
                    throw SpikeStateError.illegalTransition(
                        identifier: identifier,
                        from: record.state,
                        to: next
                    )
                }
                record.state = next
                record.updatedAt = now
                if let contentVersion { record.contentVersion = contentVersion }
                try Self.upsert(record, in: db)
            }
        }

        public func count(state: SpikeItemState) throws -> Int {
            try pool.read { db in
                try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM spike_item WHERE state = ?",
                    arguments: [state.rawValue]
                ) ?? 0
            }
        }

        public func terminalIdentifiers() throws -> Set<String> {
            let terminal = SpikeItemState.allCases.filter(\.isTerminal).map(\.rawValue)
            return try pool.read { db in
                let placeholders = terminal.map { _ in "?" }.joined(separator: ", ")
                let rows = try String.fetchAll(
                    db,
                    sql: "SELECT identifier FROM spike_item WHERE state IN (\(placeholders))",
                    arguments: StatementArguments(terminal)
                )
                return Set(rows)
            }
        }

        /// R7/R15/AC9 — "what is pinned and how large", answered by a `SUM` over the membership
        /// table and never by a filesystem walk.
        ///
        /// This is the one requirement the spike does not let either arm win by dropping
        /// (`claude-local.md` §2.2: Apple's own pinning stores state in a
        /// `com.apple.fileprovider.pinned` xattr, and per Oakley "keeping track of pinned files and
        /// the space they occupy is currently not possible" without an exhaustive xattr scan).
        public func pinSetByteTotal() throws -> Int64 {
            try pool.read { db in
                try Int64.fetchOne(
                    db,
                    sql: """
                        SELECT COALESCE(SUM(byte_size), 0) FROM spike_item
                        WHERE is_folder = 0 AND state = ?
                        """,
                    arguments: [SpikeItemState.materialized.rawValue]
                ) ?? 0
            }
        }

        // MARK: - Arm B's queues (R8, R9, AC11)

        public enum Queue: String, Sendable {
            case folder = "spike_folder_queue"
            case blob = "spike_blob_queue"
        }

        /// R9/AC11 — the enqueue, the item row and the continuation token in **one** transaction.
        ///
        /// A kill between any two of them is what loses or duplicates an item, and GRDB's write is
        /// a single `BEGIN IMMEDIATE` … `COMMIT`, so the three either all land or none do. The
        /// `willCommit` hook exists so a test can fail the transaction after the enqueue and assert
        /// the store is unchanged rather than half-written.
        public func enqueueAndPersist(
            _ queue: Queue,
            items: [SpikeItemRecord],
            cursorScope: String? = nil,
            cursorToken: String? = nil,
            at now: Date = Date(),
            willCommit: (() throws -> Void)? = nil
        ) throws {
            try pool.write { db in
                for item in items {
                    try Self.upsert(item, in: db)
                    try db.execute(
                        sql: """
                            INSERT INTO \(queue.rawValue) (identifier, enqueued_at, claimed)
                            VALUES (?, ?, 0)
                            ON CONFLICT(identifier) DO NOTHING
                            """,
                        arguments: [item.identifier, now]
                    )
                }
                if let cursorScope {
                    try db.execute(
                        sql: """
                            INSERT INTO spike_cursor (scope, token, updated_at) VALUES (?, ?, ?)
                            ON CONFLICT(scope) DO UPDATE SET
                                token = excluded.token, updated_at = excluded.updated_at
                            """,
                        arguments: [cursorScope, cursorToken, now]
                    )
                }
                try willCommit?()
            }
        }

        /// Claims up to `limit` unclaimed identifiers. The cap is A4's resident-record bound: a
        /// queue that hands out its whole backlog is a queue that holds the backlog in memory.
        public func claim(_ queue: Queue, limit: Int) throws -> [String] {
            try pool.write { db in
                let identifiers = try String.fetchAll(
                    db,
                    sql: """
                        SELECT identifier FROM \(queue.rawValue)
                        WHERE claimed = 0 ORDER BY enqueued_at LIMIT ?
                        """,
                    arguments: [limit]
                )
                guard !identifiers.isEmpty else { return [] }
                let placeholders = identifiers.map { _ in "?" }.joined(separator: ", ")
                try db.execute(
                    sql:
                        "UPDATE \(queue.rawValue) SET claimed = 1 WHERE identifier IN (\(placeholders))",
                    arguments: StatementArguments(identifiers)
                )
                return identifiers
            }
        }

        public func release(_ queue: Queue, identifier: String) throws {
            try pool.write { db in
                try db.execute(
                    sql: "UPDATE \(queue.rawValue) SET claimed = 0 WHERE identifier = ?",
                    arguments: [identifier]
                )
            }
        }

        public func dequeue(_ queue: Queue, identifier: String) throws {
            try pool.write { db in
                try db.execute(
                    sql: "DELETE FROM \(queue.rawValue) WHERE identifier = ?",
                    arguments: [identifier]
                )
            }
        }

        public func queueDepth(_ queue: Queue) throws -> Int {
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(queue.rawValue)") ?? 0
            }
        }

        public func cursor(scope: String) throws -> String? {
            try pool.read { db in
                try String.fetchOne(
                    db,
                    sql: "SELECT token FROM spike_cursor WHERE scope = ?",
                    arguments: [scope]
                )
            }
        }
    }

#endif
