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
    /// SCR-0019 — the fill's queue *is* these rows, so resume is this read (R11, D4).
    func pinMembershipPage(
        domainId: String,
        pinRootId: String?,
        states: [PinMembershipState],
        after: PinMembershipCursor?,
        limit: Int
    ) throws -> [PinMembership]
    func pinMembership(domainId: String, pinRootId: String, fileId: String) throws -> PinMembership?
    func pinRootProgress(domainId: String, pinRootId: String) throws -> PinRootProgress
    func pinRootsCovering(domainId: String, fileIds: [String]) throws -> [String: Set<String>]
    /// The pin **roots** among these items — what the eager content policy belongs to (R5).
    func pinRoots(domainId: String, fileIds: [String]) throws -> Set<String>
    func conflictPage(domainId: String, after: Int64?, limit: Int) throws -> [Conflict]
    /// SCR-0017 clauses 15 and 20 — the conflict rows naming any of these files on **either** side.
    ///
    /// `conflictPage` pages a whole domain and cannot answer this. Both callers need it keyed by
    /// file: the decoration resolver asks "is this item the original of an open conflict" for every
    /// row of an enumeration page, and the delta close asks "does this permanently-deleted id
    /// appear in a record". Doing either with a domain scan would put a table walk inside a page.
    func conflicts(domainId: String, involving fileIds: [String], openOnly: Bool) throws
        -> [Conflict]
    /// The open records for one domain, newest last. What the menu bar lists (clause 16).
    func openConflictPage(domainId: String, after: Int64?, limit: Int) throws -> [Conflict]
    /// Clause 20a — records that closed without the user acting and have not yet been rendered
    /// once. A closure that happened while the host was not running is still shown on next launch;
    /// silent disappearance of a needs-attention state is indistinguishable from a bug.
    func unacknowledgedClosedConflicts(domainId: String, limit: Int) throws -> [Conflict]
    func errorPage(domainId: String, faultsOnly: Bool, after: Int64?, limit: Int) throws
        -> [ErrorRecord]
    func commandPage(domainId: String, states: [CommandState], after: Int64?, limit: Int) throws
        -> [Command]
    /// The same page, narrowed to the names the caller can actually execute.
    ///
    /// SCR-0020 R7 — `Command.name` decodes into `CommandName`, so **one row carrying a name this
    /// build does not know makes `commandPage` throw for the whole page**. Both processes share
    /// this table and a newer build can write a name an older one has never heard of, so a drain
    /// that reads every pending row is a drain that stops entirely the first time that happens.
    /// A feature that asks for its own names cannot be stopped by another's.
    func commandPage(
        domainId: String,
        names: [CommandName],
        states: [CommandState],
        after: Int64?,
        limit: Int
    ) throws -> [Command]
    /// SCR-0020 R7 — pending commands with their names **as text**, never decoded.
    ///
    /// This is what makes "an unknown name is left alone rather than consumed" expressible: the
    /// drain has to be able to see a row it cannot execute in order to decide to leave it, and a
    /// typed read cannot show it one.
    func commandRowPage(domainId: String, states: [CommandState], after: Int64?, limit: Int) throws
        -> [RawCommand]
    /// SCR-0020 R1/R2 — the durable account records, read by **both** roles.
    ///
    /// The extension's read is the one that matters: it is a separate process, so this is how it
    /// learns which account the domain it was constructed for belongs to. Paged like every other
    /// member here (R19) even though a person has a handful of accounts, because "this one is
    /// small" is how an unbounded read gets written.
    func accountRecordPage(after: String?, limit: Int) throws -> [AccountRecordRow]
    func accountRecordRow(accountId: String) throws -> AccountRecordRow?
    /// The record that owns a registered domain. `accounts.domain_identifier` is UNIQUE, so this
    /// is a lookup rather than a choice between candidates.
    func accountRecordRow(domainIdentifier: String) throws -> AccountRecordRow?
    func workingSetReasons(domainId: String, fileId: String) throws -> Set<WorkingSetReason>
    func workingSetPage(domainId: String, after: String?, limit: Int) throws -> [String]
    /// The members holding **one** reason — the sweep clause 20's index exists for. A feature that
    /// clears its own reason has to be able to find what it granted; `workingSetPage` answers
    /// membership, which is the disjunction, and cannot.
    func workingSetPage(
        domainId: String,
        reason: WorkingSetReason,
        after: String?,
        limit: Int
    ) throws -> [String]
    /// SCR-0009 A5 — the two per-item reads a decoration is resolved from, in **batch** form.
    ///
    /// Batch because the caller is an enumeration page: a 1,000-row page resolving decorations one
    /// item at a time would issue 2,000 statements where two will do, and SCR-0005 AC8's page
    /// budget is what that spends. Neither adds a network call (A5).
    func pinMembers(domainId: String, fileIds: [String]) throws -> Set<String>
    func errorClasses(domainId: String, fileIds: [String]) throws -> [String: Set<ErrorClass>]
    func syncSettings(domainId: String) throws -> SyncSettings
    func syncStatus(domainId: String) throws -> SyncStatus?
    func changeJournalPage(domainId: String, afterGeneration: Int64, limit: Int) throws
        -> [ChangeJournalEntry]
    func pageCursor(domainId: String, cursorKey: String) throws -> PageCursorRecord?
    func changeLogAnchors(domainId: String) throws -> [SyncAnchor]
    func itemAttributes(domainId: String, fileId: String) throws -> [String: Data]
    func counter(domainId: String, key: CounterKey) throws -> Int64
    func counterPage(domainId: String, after: String?, limit: Int) throws -> [CounterRecord]
    /// SCR-0011 clause 16 — the account's export matrix, as source MIME → export MIME types.
    /// Read by both roles: the extension publishes the boolean onto items, the host renders the
    /// Settings pane and the export sheet from the same rows.
    func exportFormats(domainId: String) throws -> [String: [String]]
    /// SCR-0011 clause 22 — one cached shortcut resolution, or nil when nothing has resolved it.
    func shortcutResolution(domainId: String, shortcutFileId: String) throws -> ShortcutResolution?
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

    /// SCR-0017 clauses 15 and 20 — every record naming any of these files on either side.
    ///
    /// Chunked like every other batch read here: SQLite has a bound-variable ceiling and this
    /// binds each id twice, so an unchunked page of 1,000 items would hit it at half the usual
    /// size. An empty `fileIds` short-circuits — `IN ()` is not valid SQLite, and a caller passing
    /// nothing wants nothing.
    public func conflicts(
        domainId: String,
        involving fileIds: [String],
        openOnly: Bool = true
    ) throws -> [Conflict] {
        guard !fileIds.isEmpty else { return [] }
        return try store.read { db in
            var found: [Int64: Conflict] = [:]
            for chunk in Paging.chunked(fileIds) {
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                var sql = """
                    SELECT * FROM conflicts
                    WHERE domain_id = ?
                      AND (local_file_id IN (\(placeholders))
                           OR remote_file_id IN (\(placeholders)))
                    """
                if openOnly { sql += " AND resolution IN (\(Self.openResolutionList))" }
                sql += " ORDER BY id"
                let rows = try Conflict.fetchAll(
                    db,
                    sql: sql,
                    arguments: StatementArguments([domainId] + chunk + chunk)
                )
                // Keyed by row id so a record naming two ids from the same chunk — or one id in
                // each of two chunks — is returned once rather than twice.
                for row in rows { row.id.map { found[$0] = row } }
            }
            return found.keys.sorted().compactMap { found[$0] }
        }
    }

    public func openConflictPage(
        domainId: String,
        after: Int64? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [Conflict] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = """
                SELECT * FROM conflicts
                WHERE domain_id = ? AND resolution IN (\(Self.openResolutionList))
                """
            var arguments: [DatabaseValueConvertible?] = [domainId]
            if let after {
                sql += " AND id > ?"
                arguments.append(after)
            }
            sql += " ORDER BY id LIMIT \(limit)"
            return try Conflict.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    public func unacknowledgedClosedConflicts(
        domainId: String,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [Conflict] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            try Conflict.fetchAll(
                db,
                sql: """
                    SELECT * FROM conflicts
                    WHERE domain_id = ?
                      AND closed_at IS NOT NULL
                      AND closure_acknowledged_at IS NULL
                    ORDER BY id LIMIT \(limit)
                    """,
                arguments: [domainId]
            )
        }
    }

    /// The two open states, as a SQL literal list. Built from the enum rather than hand-written, so
    /// a case added to `ConflictResolution` cannot leave this list quietly stale.
    static var openResolutionList: String {
        ConflictResolution.allCases
            .filter { $0 == .unresolved || $0 == .bothPresented }
            .map { "'\($0.rawValue)'" }
            .joined(separator: ", ")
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
        try commandPage(
            domainId: domainId,
            names: [],
            states: states,
            after: after,
            limit: limit
        )
    }

    /// `names` empty means "every name", which is what the four-argument overload asks for.
    public func commandPage(
        domainId: String,
        names: [CommandName],
        states: [CommandState] = [.pending],
        after: Int64? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [Command] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT * FROM commands WHERE domain_id = ?"
            var arguments: [DatabaseValueConvertible?] = [domainId]
            if !names.isEmpty {
                let placeholders = names.map { _ in "?" }.joined(separator: ", ")
                sql += " AND name IN (\(placeholders))"
                arguments.append(contentsOf: names.map { $0.rawValue })
            }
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

    public func commandRowPage(
        domainId: String,
        states: [CommandState] = [.pending],
        after: Int64? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [RawCommand] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT id, domain_id, name, payload FROM commands WHERE domain_id = ?"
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
            return try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
                .map {
                    RawCommand(
                        id: $0["id"],
                        domainId: $0["domain_id"],
                        name: $0["name"],
                        payload: $0["payload"]
                    )
                }
        }
    }

    // MARK: - Accounts (SCR-0020 R1)

    public func accountRecordPage(
        after: String? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [AccountRecordRow] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT * FROM accounts"
            var arguments: [DatabaseValueConvertible?] = []
            if let after {
                sql += " WHERE account_id > ?"
                arguments.append(after)
            }
            sql += " ORDER BY account_id LIMIT \(limit)"
            return try AccountRecordRow.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    public func accountRecordRow(accountId: String) throws -> AccountRecordRow? {
        try store.read { db in
            try AccountRecordRow.fetchOne(
                db,
                sql: "SELECT * FROM accounts WHERE account_id = ?",
                arguments: [accountId]
            )
        }
    }

    public func accountRecordRow(domainIdentifier: String) throws -> AccountRecordRow? {
        try store.read { db in
            try AccountRecordRow.fetchOne(
                db,
                sql: "SELECT * FROM accounts WHERE domain_identifier = ?",
                arguments: [domainIdentifier]
            )
        }
    }

    // MARK: - Enumeration (SCR-0005)

    /// Every reason this item is in the working set. Empty means it is not a member — membership
    /// is the disjunction, and clause 20's removal rule is "remove when no reason remains".
    public func workingSetReasons(
        domainId: String,
        fileId: String
    ) throws -> Set<WorkingSetReason> {
        try store.read { db in
            let raw = try String.fetchAll(
                db,
                sql: """
                    SELECT reason FROM working_set_membership
                    WHERE domain_id = ? AND file_id = ?
                    """,
                arguments: [domainId, fileId]
            )
            // An unrecognised reason from a newer build still counts toward membership, so it is
            // not dropped silently: it is preserved in the row and simply not surfaced as a case.
            return Set(raw.compactMap(WorkingSetReason.init(rawValue:)))
        }
    }

    /// The working set for a domain, one page at a time, ordered by `file_id` (R19).
    public func workingSetPage(
        domainId: String,
        after: String? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [String] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT DISTINCT file_id FROM working_set_membership WHERE domain_id = ?"
            var arguments: [DatabaseValueConvertible?] = [domainId]
            if let after {
                sql += " AND file_id > ?"
                arguments.append(after)
            }
            sql += " ORDER BY file_id LIMIT \(limit)"
            return try String.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    /// The members holding one reason, ordered by `file_id` (R19). Served by
    /// `working_set_on_domain_reason`, the index clause 20 created for exactly this sweep.
    public func workingSetPage(
        domainId: String,
        reason: WorkingSetReason,
        after: String? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [String] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = """
                SELECT file_id FROM working_set_membership
                WHERE domain_id = ? AND reason = ?
                """
            var arguments: [DatabaseValueConvertible?] = [domainId, reason.rawValue]
            if let after {
                sql += " AND file_id > ?"
                arguments.append(after)
            }
            sql += " ORDER BY file_id LIMIT \(limit)"
            return try String.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    /// SCR-0009 clause 10 — which of these items are in the durable pin set, directly or by
    /// inheritance?
    ///
    /// `pin_membership` already carries both: a pin root is a member of itself, and every
    /// descendant is attributed to the root that put it there. So this is one indexed lookup and
    /// never an ancestor walk — the walk would need the parent chain, which a Drive item does not
    /// carry beyond one hop.
    ///
    /// Deliberately **not** `items.is_materialized`: that is a cache macOS owns and may drop at
    /// any moment, and a badge that followed it would promise something we do not control.
    public func pinMembers(domainId: String, fileIds: [String]) throws -> Set<String> {
        guard !fileIds.isEmpty else { return [] }
        return try store.read { db in
            var found = Set<String>()
            for chunk in Paging.chunked(fileIds) {
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                found.formUnion(
                    try String.fetchAll(
                        db,
                        sql: """
                            SELECT DISTINCT file_id FROM pin_membership
                            WHERE domain_id = ? AND file_id IN (\(placeholders))
                            """,
                        arguments: StatementArguments([domainId] + chunk)
                    )
                )
            }
            return found
        }
    }

    /// SCR-0009 clause 8 — the durable error conditions recorded against these items.
    ///
    /// A set per item rather than a row: `errors` is unique on `(domain_id, file_id, class)`, so
    /// an item can be carrying several conditions at once and which of them a badge names is the
    /// caller's decision, not the store's. An item with no error is absent from the result rather
    /// than present with an empty set — "no row" and "a row that says nothing" are the same fact
    /// and only one of them should be representable.
    public func errorClasses(
        domainId: String,
        fileIds: [String]
    ) throws -> [String: Set<ErrorClass>] {
        guard !fileIds.isEmpty else { return [:] }
        return try store.read { db in
            var byFile: [String: Set<ErrorClass>] = [:]
            for chunk in Paging.chunked(fileIds) {
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT file_id, error_class FROM errors
                        WHERE domain_id = ? AND file_id IN (\(placeholders))
                        """,
                    arguments: StatementArguments([domainId] + chunk)
                )
                for row in rows {
                    let fileId: String = row["file_id"]
                    // An unrecognised class from a newer build is dropped rather than guessed at:
                    // the caller's question is "does this item badge", and inventing a class to
                    // answer it would badge on a value this build cannot interpret.
                    guard let errorClass = ErrorClass(rawValue: row["error_class"]) else { continue }
                    byFile[fileId, default: []].insert(errorClass)
                }
            }
            return byFile
        }
    }

    /// The one-item forms, in terms of the batch ones so there is a single query to be wrong.
    public func isPinMember(domainId: String, fileId: String) throws -> Bool {
        try !pinMembers(domainId: domainId, fileIds: [fileId]).isEmpty
    }

    public func errorClasses(domainId: String, fileId: String) throws -> Set<ErrorClass> {
        try errorClasses(domainId: domainId, fileIds: [fileId])[fileId] ?? []
    }

    /// The poll interval, defaulted rather than optional: a domain with no row polls at
    /// `SyncSettings.defaultPollIntervalSeconds`, which is what the mock's default says, and the
    /// delta loop must never have to decide what "no setting" means.
    public func syncSettings(domainId: String) throws -> SyncSettings {
        try store.read { db in
            try SyncSettings.fetchOne(
                db,
                sql: "SELECT * FROM sync_settings WHERE domain_id = ?",
                arguments: [domainId]
            ) ?? SyncSettings(domainId: domainId)
        }
    }

    /// Optional, unlike `syncSettings`: "no status row" is a real state — nothing has enumerated
    /// yet — and it is what `currentSyncAnchor` returns nil for (clause 12).
    public func syncStatus(domainId: String) throws -> SyncStatus? {
        try store.read { db in
            try SyncStatus.fetchOne(
                db,
                sql: "SELECT * FROM sync_status WHERE domain_id = ?",
                arguments: [domainId]
            )
        }
    }

    /// Journal entries recorded **after** `afterGeneration`, oldest first. Bounded, so
    /// `enumerateChanges` pages with `moreComing: true` rather than composing one huge batch
    /// (clause 15).
    public func changeJournalPage(
        domainId: String,
        afterGeneration: Int64,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [ChangeJournalEntry] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            try ChangeJournalEntry.fetchAll(
                db,
                sql: """
                    SELECT * FROM change_journal
                    WHERE domain_id = ? AND generation > ?
                    ORDER BY generation, id
                    LIMIT \(limit)
                    """,
                arguments: [domainId, afterGeneration]
            )
        }
    }

    public func pageCursor(domainId: String, cursorKey: String) throws -> PageCursorRecord? {        try store.read { db in
            try PageCursorRecord.fetchOne(
                db,
                sql: "SELECT * FROM page_cursors WHERE domain_id = ? AND cursor_key = ?",
                arguments: [domainId, cursorKey]
            )
        }
    }

    /// Every change-log token row for a domain — the user log plus one per shared drive
    /// (clause 18). Bounded by the number of shared drives an account can see, which is why this
    /// one is not paged.
    public func itemAttributes(domainId: String, fileId: String) throws -> [String: Data] {
        try store.read { db in
            let rows = try ItemAttribute.fetchAll(
                db,
                sql: """
                    SELECT * FROM item_attributes
                    WHERE domain_id = ? AND file_id = ?
                    ORDER BY attribute_key
                    """,
                arguments: [domainId, fileId]
            )
            return Dictionary(
                rows.map { ($0.attributeKey, $0.attributeValue) },
                uniquingKeysWith: { _, latest in latest }
            )
        }
    }

    public func changeLogAnchors(domainId: String) throws -> [SyncAnchor] {
        try store.read { db in
            try SyncAnchor.fetchAll(
                db,
                sql: """
                    SELECT * FROM sync_anchors
                    WHERE domain_id = ? AND scope LIKE 'changes:%'
                    ORDER BY scope
                    """,
                arguments: [domainId]
            )
        }
    }

    /// One counter's value, or 0 when it has never been incremented — an absent row and a zero
    /// are the same fact and callers should not have to distinguish them.
    public func counter(domainId: String, key: CounterKey) throws -> Int64 {
        try store.read { db in
            try Int64.fetchOne(
                db,
                sql: "SELECT value FROM counters WHERE domain_id = ? AND key = ?",
                arguments: [domainId, key.rawValue]
            ) ?? 0
        }
    }

    /// Every counter for a domain, bounded and ordered by key like every other read here (R19).
    public func counterPage(
        domainId: String,
        after: String? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [CounterRecord] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT * FROM counters WHERE domain_id = ?"
            var arguments: [DatabaseValueConvertible?] = [domainId]
            if let after {
                sql += " AND key > ?"
                arguments.append(after)
            }
            sql += " ORDER BY key LIMIT \(limit)"
            return try CounterRecord.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    // MARK: - SCR-0011

    /// The whole export matrix for a domain, in one read.
    ///
    /// Unpaged, deliberately, and it is the exception R19 tolerates rather than a lapse: the row
    /// count is bounded by Google's own matrix — a handful of source MIME types by a handful of
    /// targets each — and it is not a function of the user's Drive. A paged read would hand the
    /// caller a partial matrix, which is a wrong answer to "can this be exported" rather than a
    /// slow one.
    public func exportFormats(domainId: String) throws -> [String: [String]] {
        let rows = try store.read { db in
            try ExportFormatRow.fetchAll(
                db,
                sql: """
                    SELECT * FROM export_formats WHERE domain_id = ?
                    ORDER BY source_mime_type, export_mime_type
                    """,
                arguments: [domainId]
            )
        }
        return rows.reduce(into: [String: [String]]()) { formats, row in
            formats[row.sourceMimeType, default: []].append(row.exportMimeType)
        }
    }

    public func shortcutResolution(
        domainId: String,
        shortcutFileId: String
    ) throws -> ShortcutResolution? {
        try store.read { db in
            try ShortcutResolution.fetchOne(
                db,
                sql: "SELECT * FROM shortcut_resolutions WHERE domain_id = ? AND shortcut_file_id = ?",
                arguments: [domainId, shortcutFileId]
            )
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

    static func chunked(_ fileIds: [String]) -> [[String]] {
        let size = StoreTuning.maximumBoundIdentifiers
        return stride(from: 0, to: fileIds.count, by: size).map {
            Array(fileIds[$0..<min($0 + size, fileIds.count)])
        }
    }
}
