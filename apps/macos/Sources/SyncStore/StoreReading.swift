import Foundation
import GRDB

/// Anything backed by the shared store machinery.
public protocol StoreBacked {
    var store: SyncStore { get }
}

/// The read surface both roles share.
///
/// Every enumeration-facing read is bounded by a page size and an ordering key; no member here
/// returns an unbounded row set (R19). A caller that wants everything pages for it.
public protocol StoreReading: StoreBacked {
    func item(domainId: String, fileId: String) throws -> Item?
    func itemPage(domainId: String, parentId: String?, after: String?, limit: Int) throws -> [Item]
    func itemCount(domainId: String) throws -> Int
    func anchor(domainId: String, scope: String) throws -> SyncAnchor?
    func transfer(id: Int64) throws -> Transfer?
    func transferPage(domainId: String, states: [TransferState], after: Int64?, limit: Int) throws
        -> [Transfer]
    func pinPage(domainId: String, after: String?, limit: Int) throws -> [Pin]
    func pinOccupancy(domainId: String) throws -> [PinOccupancy]
    func conflictPage(domainId: String, after: Int64?, limit: Int) throws -> [Conflict]
    func errorPage(domainId: String, faultsOnly: Bool, after: Int64?, limit: Int) throws
        -> [ErrorRecord]
    func commandPage(domainId: String, states: [CommandState], after: Int64?, limit: Int) throws
        -> [Command]
}

extension StoreReading {
    /// Identity is (domain, fileId). A `fileId` alone does not address a row: Drive's fileId is
    /// unique per resource, not per account, so two accounts that both belong to one shared drive
    /// see the same one — and this method would otherwise return whichever account's row SQLite
    /// happened to hand back.
    public func item(domainId: String, fileId: String) throws -> Item? {
        try store.read { db in
            try Item.fetchOne(db, key: ["domain_id": domainId, "file_id": fileId])
        }
    }

    /// One enumeration page, ordered by `file_id` so the cursor is stable across calls.
    /// `after` is the last `file_id` of the previous page.
    public func itemPage(
        domainId: String,
        parentId: String? = nil,
        after: String? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [Item] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT * FROM items WHERE domain_id = ?"
            var arguments: [DatabaseValueConvertible?] = [domainId]
            if let parentId {
                sql += " AND parent_id = ?"
                arguments.append(parentId)
            }
            if let after {
                sql += " AND file_id > ?"
                arguments.append(after)
            }
            sql += " ORDER BY file_id LIMIT \(limit)"
            return try Item.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    public func itemCount(domainId: String) throws -> Int {
        try store.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM items WHERE domain_id = ?",
                arguments: [domainId]
            ) ?? 0
        }
    }

    public func anchor(domainId: String, scope: String) throws -> SyncAnchor? {
        try store.read { db in
            try SyncAnchor.fetchOne(
                db,
                sql: "SELECT * FROM sync_anchors WHERE domain_id = ? AND scope = ?",
                arguments: [domainId, scope]
            )
        }
    }

    public func transfer(id: Int64) throws -> Transfer? {
        try store.read { db in try Transfer.fetchOne(db, key: id) }
    }

    public func transferPage(
        domainId: String,
        states: [TransferState] = TransferState.nonTerminal,
        after: Int64? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [Transfer] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var arguments: [DatabaseValueConvertible?] = [domainId]
            var sql = "SELECT * FROM transfers WHERE domain_id = ?"
            if !states.isEmpty {
                let placeholders = states.map { _ in "?" }.joined(separator: ", ")
                sql += " AND state IN (\(placeholders))"
                arguments.append(contentsOf: states.map { $0.rawValue })
            }
            if let after {
                sql += " AND id > ?"
                arguments.append(after)
            }
            sql += " ORDER BY id LIMIT \(limit)"
            return try Transfer.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    public func pinPage(
        domainId: String,
        after: String? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [Pin] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT * FROM pins WHERE domain_id = ?"
            var arguments: [DatabaseValueConvertible?] = [domainId]
            if let after {
                sql += " AND file_id > ?"
                arguments.append(after)
            }
            sql += " ORDER BY file_id LIMIT \(limit)"
            return try Pin.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    /// One query answering "what is pinned and what does it occupy" (R17, AC7).
    ///
    /// `resident_bytes` sums `local_bytes` over materialized members only, and reads a cache
    /// macOS owns — a best-effort figure, not an authoritative disk measurement (R5).
    public func pinOccupancy(domainId: String) throws -> [PinOccupancy] {
        try store.read { db in
            try PinOccupancy.fetchAll(
                db,
                sql: """
                    SELECT p.file_id  AS pinRootId,
                           p.domain_id AS domainId,
                           COUNT(m.file_id) AS itemCount,
                           COALESCE(SUM(CASE WHEN i.is_materialized THEN 1 ELSE 0 END), 0)
                               AS residentCount,
                           COALESCE(SUM(CASE WHEN i.is_materialized THEN i.local_bytes ELSE 0 END), 0)
                               AS residentBytes
                    FROM pins p
                    LEFT JOIN pin_membership m ON m.pin_root_id = p.file_id
                    LEFT JOIN items i ON i.file_id = m.file_id
                    WHERE p.domain_id = ?
                    GROUP BY p.file_id, p.domain_id
                    ORDER BY p.file_id
                    """,
                arguments: [domainId]
            )
        }
    }

    public func conflictPage(
        domainId: String,
        after: Int64? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [Conflict] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT * FROM conflicts WHERE domain_id = ?"
            var arguments: [DatabaseValueConvertible?] = [domainId]
            if let after {
                sql += " AND id > ?"
                arguments.append(after)
            }
            sql += " ORDER BY id LIMIT \(limit)"
            return try Conflict.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    public func errorPage(
        domainId: String,
        faultsOnly: Bool = false,
        after: Int64? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [ErrorRecord] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT * FROM errors WHERE domain_id = ?"
            var arguments: [DatabaseValueConvertible?] = [domainId]
            if faultsOnly { sql += " AND is_fault = 1" }
            if let after {
                sql += " AND id > ?"
                arguments.append(after)
            }
            sql += " ORDER BY id LIMIT \(limit)"
            return try ErrorRecord.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    public func commandPage(
        domainId: String,
        states: [CommandState] = [.pending],
        after: Int64? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [Command] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT * FROM commands WHERE domain_id = ?"
            var arguments: [DatabaseValueConvertible?] = [domainId]
            if !states.isEmpty {
                let placeholders = states.map { _ in "?" }.joined(separator: ", ")
                sql += " AND state IN (\(placeholders))"
                arguments.append(contentsOf: states.map { $0.rawValue })
            }
            if let after {
                sql += " AND id > ?"
                arguments.append(after)
            }
            sql += " ORDER BY id LIMIT \(limit)"
            return try Command.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }
}

enum Paging {
    /// No API returns an unbounded row set (R19), so an out-of-range page size is an error
    /// rather than a silently clamped value.
    static func validate(_ limit: Int) throws -> Int {
        guard limit >= 1, limit <= StoreTuning.maximumPageSize else {
            throw StoreError.pageSizeOutOfRange(
                requested: limit,
                maximum: StoreTuning.maximumPageSize
            )
        }
        return limit
    }
}
