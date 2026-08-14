import Foundation
import GRDB

/// What clearing a pin root actually removed (R29, AC13).
///
/// Two lists rather than a boolean because the two are different facts and only one of them is
/// about the working set: an item covered by a *second* pin root loses its membership row for this
/// root and keeps its `pinned` reason, and a test that could not tell those apart would pass while
/// unpinning an ancestor silently took a descendant's separate choice with it.
public struct PinClearOutcome: Sendable, Equatable {
    /// Members whose row for this root went.
    public var removedMembers: [String]
    /// Members that lost the `pinned` working-set reason, because no other root still covers them.
    public var clearedWorkingSetReasons: [String]
    /// Members that kept it, because another root does.
    public var retainedByOtherRoots: [String]

    public init(
        removedMembers: [String] = [],
        clearedWorkingSetReasons: [String] = [],
        retainedByOtherRoots: [String] = []
    ) {
        self.removedMembers = removedMembers
        self.clearedWorkingSetReasons = clearedWorkingSetReasons
        self.retainedByOtherRoots = retainedByOtherRoots
    }
}

extension ExtensionStore {
    // MARK: - The pin set (SCR-0019 R6, R7, R29)

    /// R6 — the whole commitment, in one transaction: the `pins` row, the root's own
    /// `pin_membership` row, and the `pinned` working-set membership reason.
    ///
    /// **The membership write is inside this transaction and the signal is not.** R7: an item that
    /// is not in the working set has no channel by which its changed content policy reaches the
    /// system, so the row has to be committed before `signalEnumerator` is called — and the signal
    /// is not a store operation, so it belongs to the engine rather than here.
    ///
    /// An already-pinned root is a no-op on the `pins` row and leaves the member's fill state
    /// alone: re-pinning must not restart a fill that is halfway through (R10).
    public func applyPinRoot(
        _ pin: Pin,
        rootState: PinMembershipState = .pendingEnumeration,
        rootByteSize: Int64? = nil
    ) throws {
        let now = store.clock.now()
        try store.writeSyncState("applyPinRoot") { db in
            var record = pin
            record.pinnedAt = now
            try record.upsert(db)
            let existing = try PinMembership.fetchOne(
                db,
                key: [
                    "domain_id": pin.domainId,
                    "pin_root_id": pin.fileId,
                    "file_id": pin.fileId,
                ]
            )
            if existing == nil {
                try PinMembership(
                    pinRootId: pin.fileId,
                    fileId: pin.fileId,
                    domainId: pin.domainId,
                    state: rootState,
                    byteSize: rootByteSize,
                    stateChangedAt: now
                ).insert(db)
            }
            try WorkingSetMembership(
                domainId: pin.domainId,
                fileId: pin.fileId,
                reason: .pinned,
                addedAt: now
            ).upsert(db)
        }
    }

    /// R29 — the pin goes, its membership goes, and the `pinned` reason goes from every item **no
    /// other pin root covers**.
    ///
    /// Local bytes are not touched. Unpinning ends a commitment; it does not reclaim disk (D8), and
    /// a menu action that silently freed space would make Keep Offline and Free Up Space the pair
    /// `DESIGN.md` says they are not.
    ///
    /// The order matters: the members are read first, the cascade then removes their rows, and the
    /// "is anything left covering this item" question is asked afterwards — so what remains is by
    /// construction another root's, and no set arithmetic can get it wrong.
    @discardableResult
    public func clearPinRoot(domainId: String, pinRootId: String) throws -> PinClearOutcome {
        try store.writeSyncState("clearPinRoot") { db in
            let members = try String.fetchAll(
                db,
                sql: """
                    SELECT file_id FROM pin_membership
                    WHERE domain_id = ? AND pin_root_id = ?
                    ORDER BY file_id
                    """,
                arguments: [domainId, pinRootId]
            )
            // The membership rows cascade from this delete (the composite foreign key), so the
            // pins row is what is deleted and the members go with it.
            _ = try Pin.deleteOne(db, key: ["domain_id": domainId, "file_id": pinRootId])
            // A root whose `pins` row was already gone still has membership rows to clear.
            try db.execute(
                sql: "DELETE FROM pin_membership WHERE domain_id = ? AND pin_root_id = ?",
                arguments: [domainId, pinRootId]
            )

            var outcome = PinClearOutcome(removedMembers: members)
            for fileId in members {
                let stillCovered =
                    try Int.fetchOne(
                        db,
                        sql: """
                            SELECT COUNT(*) FROM pin_membership
                            WHERE domain_id = ? AND file_id = ?
                            """,
                        arguments: [domainId, fileId]
                    ) ?? 0
                if stillCovered > 0 {
                    outcome.retainedByOtherRoots.append(fileId)
                    continue
                }
                // One reason, never the row set: an item that is also materialized or carrying an
                // upload stays in the working set (SCR-0005 clause 20).
                try db.execute(
                    sql: """
                        DELETE FROM working_set_membership
                        WHERE domain_id = ? AND file_id = ? AND reason = ?
                        """,
                    arguments: [domainId, fileId, WorkingSetReason.pinned.rawValue]
                )
                outcome.clearedWorkingSetReasons.append(fileId)
            }
            return outcome
        }
    }

    /// Members discovered under a root, written with the `pinned` reason in the same transaction
    /// (R7, R15).
    ///
    /// Insert-if-absent rather than upsert: a member already in the set has a fill state that a
    /// rediscovery must not reset. Returns how many rows were actually new, so a caller can tell
    /// "the subtree grew" from "we enumerated the same page twice".
    @discardableResult
    public func addPinMembers(_ members: [PinMembership]) throws -> Int {
        guard !members.isEmpty else { return 0 }
        let now = store.clock.now()
        return try store.writeSyncState("addPinMembers") { db in
            var inserted = 0
            for member in members {
                var record = member
                record.stateChangedAt = member.stateChangedAt ?? now
                try record.insert(db, onConflict: .ignore)
                guard db.changesCount > 0 else { continue }
                inserted += 1
                try WorkingSetMembership(
                    domainId: member.domainId,
                    fileId: member.fileId,
                    reason: .pinned,
                    addedAt: now
                ).upsert(db)
            }
            return inserted
        }
    }

    /// R12 — one state transition, committed with whatever caused it.
    ///
    /// **The legality check is here rather than at the call sites**, and it is what makes R13
    /// structural: `PinTransitionOrigin.fill` has no edge into `materialized`, so a fill that
    /// believed a download succeeded cannot write the state that claims local bytes however it is
    /// called. An illegal transition throws rather than returning false — a caller attempting one
    /// has a bug, and swallowing it would leave the row silently unmoved.
    ///
    /// Returns false when there is no such member: a row cleared by an unpin that raced a fill is
    /// an expected outcome, not an error.
    @discardableResult
    public func advancePinMembership(
        domainId: String,
        pinRootId: String,
        fileId: String,
        to state: PinMembershipState,
        origin: PinTransitionOrigin,
        byteSize: Int64? = nil
    ) throws -> Bool {
        let now = store.clock.now()
        return try store.writeSyncState("advancePinMembership") { db in
            guard
                var member = try PinMembership.fetchOne(
                    db,
                    key: [
                        "domain_id": domainId, "pin_root_id": pinRootId, "file_id": fileId,
                    ]
                )
            else { return false }
            guard
                PinMembershipTransition.isLegal(from: member.state, to: state, origin: origin)
            else {
                throw StoreError.illegalPinTransition(
                    from: member.state.rawValue,
                    to: state.rawValue,
                    origin: origin.rawValue
                )
            }
            member.state = state
            if let byteSize { member.byteSize = byteSize }
            member.stateChangedAt = now
            try member.update(db)
            return true
        }
    }
}

extension StoreReading {
    /// One page of membership rows, ordered so the scan is resumable (SCR-0001 R19).
    ///
    /// `pinRootId` nil scans the whole domain — the shape the fill uses, because the queue is
    /// per-domain-bounded (A4) rather than per-root. `states` empty means every state.
    public func pinMembershipPage(
        domainId: String,
        pinRootId: String? = nil,
        states: [PinMembershipState] = [],
        after: PinMembershipCursor? = nil,
        limit: Int = StoreTuning.defaultPageSize
    ) throws -> [PinMembership] {
        let limit = try Paging.validate(limit)
        return try store.read { db in
            var sql = "SELECT * FROM pin_membership WHERE domain_id = ?"
            var arguments: [DatabaseValueConvertible?] = [domainId]
            if let pinRootId {
                sql += " AND pin_root_id = ?"
                arguments.append(pinRootId)
            }
            if !states.isEmpty {
                let placeholders = states.map { _ in "?" }.joined(separator: ", ")
                sql += " AND state IN (\(placeholders))"
                arguments.append(contentsOf: states.map { $0.rawValue })
            }
            if let after {
                sql += " AND (pin_root_id, file_id) > (?, ?)"
                arguments.append(after.pinRootId)
                arguments.append(after.fileId)
            }
            sql += " ORDER BY pin_root_id, file_id LIMIT \(limit)"
            return try PinMembership.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    /// One member. **Keyed by all three columns**, because `pin_membership` has a composite
    /// primary key: GRDB's `fetchOne(db, key: <scalar>)` throws "Filtering by primary key requires
    /// a single-column primary key" against one, and a two-column lookup would return whichever
    /// overlapping root's row SQLite handed back first.
    public func pinMembership(
        domainId: String,
        pinRootId: String,
        fileId: String
    ) throws -> PinMembership? {
        try store.read { db in
            try PinMembership.fetchOne(
                db,
                key: ["domain_id": domainId, "pin_root_id": pinRootId, "file_id": fileId]
            )
        }
    }

    /// R27 — a root's progress, counted from rows in one query.
    ///
    /// The denominator excludes Workspace docs on both sides (R20). `knownByteTotal` is nil rather
    /// than zero when no member has a known size, which is what a root whose subtree has not begun
    /// enumeration looks like — SCR-0008 clause 17 renders that `—` rather than a bar at zero.
    public func pinRootProgress(domainId: String, pinRootId: String) throws -> PinRootProgress {
        try store.read { db in
            let nonTerminal = PinMembershipState.nonTerminal
                .map { "'\($0.rawValue)'" }
                .joined(separator: ", ")
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT
                        COUNT(*) AS total,
                        SUM(CASE WHEN state = 'skippedWorkspaceDoc' THEN 1 ELSE 0 END) AS skipped,
                        SUM(CASE WHEN state = 'materialized' THEN 1 ELSE 0 END) AS materialized,
                        SUM(CASE WHEN state = 'failed' THEN 1 ELSE 0 END) AS failed,
                        SUM(CASE WHEN state IN (\(nonTerminal)) THEN 1 ELSE 0 END) AS pending,
                        SUM(CASE WHEN byte_size IS NOT NULL THEN 1 ELSE 0 END) AS sized,
                        COALESCE(SUM(byte_size), 0) AS byte_total
                    FROM pin_membership
                    WHERE domain_id = ? AND pin_root_id = ?
                    """,
                arguments: [domainId, pinRootId]
            )
            let total: Int = row?["total"] ?? 0
            let skipped: Int = row?["skipped"] ?? 0
            let sized: Int = row?["sized"] ?? 0
            return PinRootProgress(
                pinRootId: pinRootId,
                domainId: domainId,
                knownCount: max(0, total - skipped),
                materializedCount: row?["materialized"] ?? 0,
                skippedWorkspaceDocCount: skipped,
                failedCount: row?["failed"] ?? 0,
                nonTerminalCount: row?["pending"] ?? 0,
                knownByteTotal: sized > 0 ? (row?["byte_total"] ?? 0) : nil
            )
        }
    }

    /// Which pin roots cover each of these items (R9, R15).
    ///
    /// The answer is a set per item rather than one root, because pins overlap and an item covered
    /// by two roots is in the pin set until both are cleared. It is also how a Drive-side create
    /// landing under a pinned folder finds the roots it should join: the parent's roots are the
    /// child's.
    public func pinRootsCovering(
        domainId: String,
        fileIds: [String]
    ) throws -> [String: Set<String>] {
        guard !fileIds.isEmpty else { return [:] }
        return try store.read { db in
            var byFile: [String: Set<String>] = [:]
            for chunk in Paging.chunked(fileIds) {
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT file_id, pin_root_id FROM pin_membership
                        WHERE domain_id = ? AND file_id IN (\(placeholders))
                        """,
                    arguments: StatementArguments([domainId] + chunk)
                )
                for row in rows {
                    let fileId: String = row["file_id"]
                    byFile[fileId, default: []].insert(row["pin_root_id"])
                }
            }
            return byFile
        }
    }

    /// Which of these items are pin **roots** — the one question `pinMembers` cannot answer, and
    /// the one `ContentPolicyResolver` needs (R5).
    ///
    /// Membership says "covered by a pin"; the eager content policy belongs to the root alone and
    /// every descendant answers `.inherited`. Reading membership here would mark 10,000 children
    /// eager individually, which is the per-descendant policy R5 exists to forbid.
    public func pinRoots(domainId: String, fileIds: [String]) throws -> Set<String> {
        guard !fileIds.isEmpty else { return [] }
        return try store.read { db in
            var found = Set<String>()
            for chunk in Paging.chunked(fileIds) {
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                found.formUnion(
                    try String.fetchAll(
                        db,
                        sql: """
                            SELECT file_id FROM pins
                            WHERE domain_id = ? AND file_id IN (\(placeholders))
                            """,
                        arguments: StatementArguments([domainId] + chunk)
                    )
                )
            }
            return found
        }
    }
}

/// The cursor a membership page resumes from. Both columns, because the ordering key is both:
/// paging on `file_id` alone would skip the second root's copy of an overlapping item.
public struct PinMembershipCursor: Sendable, Equatable {
    public var pinRootId: String
    public var fileId: String

    public init(pinRootId: String, fileId: String) {
        self.pinRootId = pinRootId
        self.fileId = fileId
    }

    public init(_ member: PinMembership) {
        self.init(pinRootId: member.pinRootId, fileId: member.fileId)
    }
}
