import Foundation
import GRDB

/// SCR-0020 R1 — one row of the v9 `accounts` table.
///
/// It is deliberately **primitive**. `AppCore.AccountRecord` is the shape the product reasons
/// about, and it is built from `DomainIdentifier`, `AuthErrorClass` and `AccountDomainState` —
/// all `AppCore` types, and `AppCore` depends on `SyncStore` rather than the other way round. So
/// the store owns the columns and `AppCore.StoreAccountRecords` owns the mapping, exactly as
/// `SyncStoreDomainPurge` owns the mapping for `DomainPurging`.
///
/// Every state is stored as its `rawValue` text with a CHECK behind it, so a value from a newer
/// build is preserved verbatim rather than truncated to a neighbour, and a typo is rejected at
/// the boundary rather than read back as a default.
public struct AccountRecordRow: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    /// The three column values the reauthorization latch is written in, as literals.
    ///
    /// Literals rather than `AuthConnectionState.needsReauthorization.rawValue` for the reason
    /// every vocabulary in this file is frozen: these are compared against what is *on disk*,
    /// written by a possibly different build, and a value that follows a live enum stops matching
    /// the rows it is meant to match the moment somebody renames a case.
    static let needsReauthorizationState = "needsReauthorization"
    static let connectedState = "connected"
    static let terminalErrorClass = "terminal"
    static let noErrorClass = "none"

    public static let databaseTableName = "accounts"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy
        .convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy
        .convertFromSnakeCase

    public var accountId: String
    public var email: String
    public var displayName: String?
    public var domainIdentifier: String
    public var connectionState: String
    public var lastErrorClass: String
    /// The `AccountDomainState` case tag. Its associated value, when it has one, is
    /// `domainStateStep`.
    public var domainState: String
    public var domainStateStep: String?
    public var connectionEndedAt: Date?

    public init(
        accountId: String,
        email: String,
        displayName: String? = nil,
        domainIdentifier: String,
        connectionState: String,
        lastErrorClass: String,
        domainState: String,
        domainStateStep: String? = nil,
        connectionEndedAt: Date? = nil
    ) {
        self.accountId = accountId
        self.email = email
        self.displayName = displayName
        self.domainIdentifier = domainIdentifier
        self.connectionState = connectionState
        self.lastErrorClass = lastErrorClass
        self.domainState = domainState
        self.domainStateStep = domainStateStep
        self.connectionEndedAt = connectionEndedAt
    }
}

/// SCR-0020 R2 — the write half of the account table, host role only.
///
/// It is a **separate protocol rather than two more members on `HostStoring`**, and that is not
/// cosmetic. `HostStoring` carries SCR-0001 AC9's discipline: its declared surface is scanned by
/// `RoleDisciplineTests` and must stay `enqueue` plus R4a's one purge exception, because that is
/// what makes "the host cannot write sync state" checkable rather than asserted. An account
/// record is not sync state, but widening the scanned surface to say so would weaken the gate for
/// everything that *is*. `HostStore` conforms to this protocol; `ExtensionStore` does not, so the
/// extension has no writer to reach for even in principle.
public protocol AccountRecordWriting: Sendable {
    func upsertAccountRecord(_ row: AccountRecordRow) throws
    func deleteAccountRecord(accountId: String) throws
    /// The one call that may move an account out of `needsReauthorization`. See the note on
    /// `upsertAccountRecord` for why it is separate.
    func clearNeedsReauthorization(accountId: String) throws
}

/// `HostStore` adopts this — the adoption is declared on the class in `HostStore.swift`, because
/// a `Sendable`-refining protocol must be adopted in the class's own file.
extension HostStore {
    /// Insert-or-replace, keyed on `account_id`.
    ///
    /// `save` rather than `insert`: every writer here is re-stating the whole record — sign-in,
    /// the reauthorization latch, the domain-state marks SCR-0004 writes as a removal walks — and
    /// a partial update would need a column list per caller, which is how a field comes to be
    /// silently left behind.
    public func upsertAccountRecord(_ row: AccountRecordRow) throws {
        try store.writeAccountRecords("upsertAccountRecord") { db in
            // **This write cannot clear the reauthorization latch**, and that is the whole reason
            // the extension is allowed to set it (`ExtensionStore.latchAccountNeedsReauthorization`).
            //
            // A targeted three-column UPDATE from the extension does not, on its own, survive
            // contact with this method. WAL serialises writers; it does not merge columns. So:
            // the host holds a "connected" snapshot, the extension latches, the host re-states its
            // whole row from the snapshot, and the latch is gone — a logical lost update, on
            // exactly the three columns `validAccessToken` reads to decide whether to stop trying
            // a dead refresh token. Nothing about the row is torn; the fact is simply erased by a
            // writer that never knew it.
            //
            // Preserving it here rather than asking every caller to merge is deliberate: a rule
            // that lives in one place cannot be forgotten by the next caller, and every caller of
            // this method re-states a whole record by design (see the note above). Clearing is a
            // separate, explicitly-named call, so the only way to unlatch an account is to say so.
            var row = row
            if row.connectionState != AccountRecordRow.needsReauthorizationState,
                try Self.isLatched(db, accountId: row.accountId) {
                row.connectionState = AccountRecordRow.needsReauthorizationState
                row.lastErrorClass = AccountRecordRow.terminalErrorClass
            }
            try row.save(db)
        }
    }

    /// The only way out of the latch, and it is deliberately its own call.
    ///
    /// Call it where new credentials have actually been stored. A successful reauthorization is
    /// the one event that makes the latch stale; nothing else does, and in particular a routine
    /// re-statement of the record must not, which is what `upsertAccountRecord` now enforces.
    public func clearNeedsReauthorization(accountId: String) throws {
        try store.writeAccountRecords("clearNeedsReauthorization") { db in
            try db.execute(
                sql: """
                    UPDATE accounts
                    SET connection_state = ?, last_error_class = ?, connection_ended_at = NULL
                    WHERE account_id = ? AND connection_state = ?
                    """,
                arguments: [
                    AccountRecordRow.connectedState, AccountRecordRow.noErrorClass,
                    accountId, AccountRecordRow.needsReauthorizationState,
                ]
            )
        }
    }

    static func isLatched(_ db: Database, accountId: String) throws -> Bool {
        try String.fetchOne(
            db,
            sql: "SELECT connection_state FROM accounts WHERE account_id = ?",
            arguments: [accountId]
        ) == AccountRecordRow.needsReauthorizationState
    }

    public func deleteAccountRecord(accountId: String) throws {
        try store.writeAccountRecords("deleteAccountRecord") { db in
            try db.execute(
                sql: "DELETE FROM accounts WHERE account_id = ?",
                arguments: [accountId]
            )
        }
    }
}
