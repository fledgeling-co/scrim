import Foundation
import GRDB

/// SCR-0016's reads. Extends `StoreReading` because both roles need them: the extension drives
/// the engine, and the host renders the result surface and the diagnostics section from the same
/// rows rather than from a message passed across a process boundary.
extension StoreReading {
    /// The most recent run for a domain, with its blockers.
    ///
    /// A5 — a Finder-initiated run may complete while the host is quit, so "the run to show" is a
    /// row, not a notification that was missed.
    public func latestEvictionRun(domainId: String) throws -> EvictionRunReport? {
        try store.read { db in
            guard
                let run = try EvictionRun.fetchOne(
                    db,
                    sql: """
                        SELECT * FROM eviction_runs
                        WHERE domain_id = ? AND completed_at IS NOT NULL
                        ORDER BY started_at DESC, run_id DESC LIMIT 1
                        """,
                    arguments: [domainId]
                )
            else { return nil }
            return EvictionRunReport(
                run: run,
                blockers: try Self.blockers(db, runId: run.runId)
            )
        }
    }

    public func evictionRun(domainId: String, runId: String) throws -> EvictionRunReport? {
        try store.read { db in
            guard
                let run = try EvictionRun.fetchOne(
                    db,
                    sql: "SELECT * FROM eviction_runs WHERE domain_id = ? AND run_id = ?",
                    arguments: [domainId, runId]
                )
            else { return nil }
            return EvictionRunReport(
                run: run,
                blockers: try Self.blockers(db, runId: run.runId)
            )
        }
    }

    /// Clause 20 — the runs a diagnostics bundle carries, newest first and bounded.
    public func evictionRunPage(domainId: String, limit: Int = 20) throws -> [EvictionRunReport] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            let runs = try EvictionRun.fetchAll(
                db,
                sql: """
                    SELECT * FROM eviction_runs WHERE domain_id = ?
                    ORDER BY started_at DESC, run_id DESC LIMIT \(limit)
                    """,
                arguments: [domainId]
            )
            return try runs.map {
                EvictionRunReport(run: $0, blockers: try Self.blockers(db, runId: $0.runId))
            }
        }
    }

    static func blockers(_ db: Database, runId: String) throws -> [EvictionBlocker] {
        try EvictionBlocker.fetchAll(
            db,
            sql: """
                SELECT * FROM eviction_blockers WHERE run_id = ?
                ORDER BY display_name, item_identifier
                """,
            arguments: [runId]
        )
    }

    /// Every `fileId` reachable from `roots` through `items.parent_id`, roots included.
    ///
    /// A recursive CTE rather than a loop of page reads: the engine needs this before every pass
    /// (to find the candidate roots) and at run start (for `bytesConsidered`), and a per-level
    /// round trip would put a query per directory level inside each pass.
    ///
    /// `limit` is clause 7's examination bound, applied by SQLite rather than after the fact, so a
    /// pathological tree costs a bounded query instead of an unbounded one that is then trimmed.
    public func descendantFileIds(
        domainId: String,
        roots: [String],
        limit: Int
    ) throws -> [String] {
        guard !roots.isEmpty, limit > 0 else { return [] }
        let placeholders = roots.map { _ in "(?)" }.joined(separator: ", ")
        var arguments: [DatabaseValueConvertible?] = roots
        arguments.append(domainId)
        return try store.read { db in
            try String.fetchAll(
                db,
                sql: """
                    WITH RECURSIVE seed(file_id) AS (VALUES \(placeholders)),
                    descendants(file_id) AS (
                        SELECT file_id FROM seed
                        UNION
                        SELECT items.file_id FROM items
                        JOIN descendants ON items.parent_id = descendants.file_id
                        WHERE items.domain_id = ?
                    )
                    SELECT file_id FROM descendants LIMIT \(limit)
                    """,
                arguments: StatementArguments(arguments)
            )
        }
    }

    /// The `parent_id` of each named item, for the ancestor walk the re-drive's candidate-root
    /// selection performs (clause 7).
    public func parentIds(domainId: String, fileIds: [String]) throws -> [String: String] {
        guard !fileIds.isEmpty else { return [:] }
        var result: [String: String] = [:]
        try store.read { db in
            for chunk in Paging.chunked(fileIds) {
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                var arguments: [DatabaseValueConvertible?] = [domainId]
                arguments.append(contentsOf: chunk)
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT file_id, parent_id FROM items
                        WHERE domain_id = ? AND file_id IN (\(placeholders))
                          AND parent_id IS NOT NULL
                        """,
                    arguments: StatementArguments(arguments)
                )
                for row in rows {
                    result[row["file_id"]] = row["parent_id"]
                }
            }
        }
        return result
    }

    /// The **recorded** local size of each named item (clause 8).
    ///
    /// Recorded rather than measured: the byte figure a run reports is the size our own store had
    /// for the items the enumeration stopped reporting, which is the only figure that survives the
    /// item's own bytes being gone by the time the diff is taken.
    public func recordedLocalBytes(domainId: String, fileIds: [String]) throws -> Int64 {
        guard !fileIds.isEmpty else { return 0 }
        var total: Int64 = 0
        try store.read { db in
            for chunk in Paging.chunked(fileIds) {
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                var arguments: [DatabaseValueConvertible?] = [domainId]
                arguments.append(contentsOf: chunk)
                total += try Int64.fetchOne(
                    db,
                    sql: """
                        SELECT COALESCE(SUM(local_bytes), 0) FROM items
                        WHERE domain_id = ? AND file_id IN (\(placeholders))
                        """,
                    arguments: StatementArguments(arguments)
                ) ?? 0
            }
        }
        return total
    }

    /// Display names for the blocker rows (clause 4). Absent keys are the R6 case the mapper
    /// falls back for.
    public func displayNames(domainId: String, fileIds: [String]) throws -> [String: String] {
        guard !fileIds.isEmpty else { return [:] }
        var result: [String: String] = [:]
        try store.read { db in
            for chunk in Paging.chunked(fileIds) {
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                var arguments: [DatabaseValueConvertible?] = [domainId]
                arguments.append(contentsOf: chunk)
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT file_id, name FROM items
                        WHERE domain_id = ? AND file_id IN (\(placeholders))
                        """,
                    arguments: StatementArguments(arguments)
                )
                for row in rows { result[row["file_id"]] = row["name"] }
            }
        }
        return result
    }

    /// Clause 16's candidate query — least-recently-used **non-pinned** materialized items,
    /// oldest first.
    ///
    /// **Pinned rows are excluded in the `WHERE`, not filtered afterwards** (clause 12). The
    /// difference shows only in one fixture — where the pinned item *is* the least recently used
    /// item — and that is exactly the fixture a proactive pass would meet on a Mac whose pinned
    /// folder has sat untouched for a month.
    ///
    /// Items with an unfinished transfer are excluded for the same reason and in the same clause:
    /// evicting a file whose upload Drive has not accepted is how unsynced bytes are lost.
    /// `NULL` recency sorts last, because "never stamped" is not "least recently used".
    public func evictionLRUCandidates(
        domainId: String,
        limit: Int
    ) throws -> [(fileId: String, bytes: Int64)] {
        let limit = try Paging.validate(limit)
        let nonTerminal = TransferState.nonTerminal
            .map { "'\($0.rawValue)'" }
            .joined(separator: ", ")
        return try store.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT file_id, local_bytes FROM items
                    WHERE domain_id = ? AND is_materialized = 1 AND local_bytes > 0
                      AND file_id NOT IN (
                        SELECT file_id FROM pin_membership WHERE domain_id = items.domain_id
                      )
                      AND file_id NOT IN (
                        SELECT file_id FROM pins WHERE domain_id = items.domain_id
                      )
                      AND file_id NOT IN (
                        SELECT file_id FROM transfers
                        WHERE domain_id = items.domain_id AND state IN (\(nonTerminal))
                      )
                    ORDER BY
                      COALESCE(last_access_at, last_materialized_at) IS NULL,
                      COALESCE(last_access_at, last_materialized_at),
                      file_id
                    LIMIT \(limit)
                    """,
                arguments: [domainId]
            )
            .map { (fileId: $0["file_id"], bytes: $0["local_bytes"]) }
        }
    }

    /// Clause 17 — what the pin set alone occupies, and the domain's materialized total.
    ///
    /// Both come from one read so the comparison clause 17 makes cannot be made across two
    /// snapshots that moved between them.
    public func materializedByteTotals(domainId: String) throws -> (total: Int64, pinned: Int64) {
        try store.read { db in
            let total =
                try Int64.fetchOne(
                    db,
                    sql: """
                        SELECT COALESCE(SUM(local_bytes), 0) FROM items
                        WHERE domain_id = ? AND is_materialized = 1
                        """,
                    arguments: [domainId]
                ) ?? 0
            let pinned =
                try Int64.fetchOne(
                    db,
                    sql: """
                        SELECT COALESCE(SUM(local_bytes), 0) FROM items
                        WHERE domain_id = ? AND is_materialized = 1
                          AND (
                            file_id IN (SELECT file_id FROM pin_membership WHERE domain_id = ?)
                            OR file_id IN (SELECT file_id FROM pins WHERE domain_id = ?)
                          )
                        """,
                    arguments: [domainId, domainId, domainId]
                ) ?? 0
            return (total, pinned)
        }
    }
}

extension ExtensionStoring {
    /// Clause 3 **and** clause 20, as one write.
    ///
    /// The run record and the diagnostics record are the same row. Two writes over one event is
    /// how a diagnostics log ends up disagreeing with the surface the user saw, and the blockers
    /// land in the same transaction for the same reason: a run row visible without its blockers
    /// renders as "nothing was left alone".
    public func recordEvictionRun(_ run: EvictionRun, blockers: [EvictionBlocker]) throws {
        try store.writeSyncState("recordEvictionRun") { db in
            try run.upsert(db)
            try db.execute(
                sql: "DELETE FROM eviction_blockers WHERE run_id = ?",
                arguments: [run.runId]
            )
            for blocker in blockers {
                var record = blocker
                record.runId = run.runId
                record.domainId = run.domainId
                try record.upsert(db)
            }
        }
    }

    /// Stamps when an item was last read, which is what clause 16 sorts on.
    ///
    /// Separate from `setLocalState` because the two answer different questions: that one records
    /// *whether* the bytes are here, this one records *when they were last wanted*. Folding them
    /// together would make every reconciliation pass look like a user access, and an LRU order in
    /// which everything was accessed at reconciliation time is not an order at all.
    public func recordItemAccess(domainId: String, fileIds: [String], at date: Date) throws {
        guard !fileIds.isEmpty else { return }
        try store.writeSyncState("recordItemAccess") { db in
            for chunk in Paging.chunked(fileIds) {
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                var arguments: [DatabaseValueConvertible?] = [date, domainId]
                arguments.append(contentsOf: chunk)
                try db.execute(
                    sql: """
                        UPDATE items SET last_access_at = ?
                        WHERE domain_id = ? AND file_id IN (\(placeholders))
                        """,
                    arguments: StatementArguments(arguments)
                )
            }
        }
    }
}
