import Foundation
import SyncStore

/// SCR-0020 R1/R2 — the durable `AccountRecordStore`, backed by SCR-0001's shared store.
///
/// SCR-0002 R16 depended on the *protocol* so the credential layer could be built ahead of a
/// concrete store, and SCR-0001 then shipped without ever conforming to it. This type is that
/// missing conformance, and it is why the record now survives a relaunch and why the File
/// Provider extension — a separate process — can see the account at all.
///
/// It sits in `AppCore` for the reason `SyncStoreDomainPurge` does: `AccountRecord` is built from
/// `DomainIdentifier`, `AuthErrorClass` and `AccountDomainState`, which are `AppCore` types, and
/// `AppCore` depends on `SyncStore` rather than the reverse. The store owns the columns; this
/// owns the mapping.
///
/// **The writer is optional, and that is R2.** The host is constructed with one and the extension
/// without: writes go through the host role and reads through the extension role (SCR-0001 R4).
/// An extension-side write therefore fails at the seam it was handed rather than at a runtime
/// role check three layers down — though `SyncStore.writeAccountRecords` refuses it there too.
public struct StoreAccountRecords: AccountRecordStore {
    private let reader: StoreReading
    private let writer: AccountRecordWriting?
    /// The extension's one permitted account write (SCR-0002 R22): latching an account as needing
    /// reauthorization. Nil in the host, which has a full writer and needs no narrow one.
    private let latch: AccountReauthorizationLatching?

    /// The host graph. Both handles are the same `HostStore`; they are separate parameters
    /// because the extension supplies only the first.
    public init(
        reader: StoreReading,
        writer: AccountRecordWriting?,
        latch: AccountReauthorizationLatching? = nil
    ) {
        self.reader = reader
        self.writer = writer
        self.latch = latch
    }

    /// The extension graph — read-only by construction (R2), apart from the one latch.
    public init(reader: StoreReading, latch: AccountReauthorizationLatching? = nil) {
        self.init(reader: reader, writer: nil, latch: latch)
    }

    public func record(for account: String) throws -> AccountRecord? {
        guard let row = try reader.accountRecordRow(accountId: account) else { return nil }
        return try Self.record(from: row)
    }

    /// The record that owns a registered domain — the read `FileProviderExtension.init(domain:)`
    /// performs, and the whole reason this store had to become durable.
    public func record(forDomain domainIdentifier: DomainIdentifier) throws -> AccountRecord? {
        guard let row = try reader.accountRecordRow(domainIdentifier: domainIdentifier.rawValue)
        else { return nil }
        return try Self.record(from: row)
    }

    /// Pages rather than reading the table in one statement, because `StoreReading` has no
    /// unbounded member (SCR-0001 R19) and this is not the place to introduce the first one.
    public func allRecords() throws -> [AccountRecord] {
        var records: [AccountRecord] = []
        var cursor: String?
        while true {
            let page = try reader.accountRecordPage(after: cursor, limit: Self.pageSize)
            records.append(contentsOf: try page.map(Self.record(from:)))
            guard page.count == Self.pageSize, let last = page.last else { break }
            cursor = last.accountId
        }
        return records
    }

    public func upsert(_ record: AccountRecord) throws {
        if let writer {
            try writer.upsertAccountRecord(Self.row(from: record))
            return
        }
        // R2 holds: there is no general write from this role. The single exception is the
        // reauthorization latch, which the extension is the only process able to learn while the
        // host is not running — and it goes through a three-column UPDATE that cannot touch
        // identity and cannot un-latch, never through this general path.
        guard record.connectionState == .needsReauthorization, let latch else {
            throw AccountRecordStoreError.notWritableFromThisRole
        }
        try latch.latchAccountNeedsReauthorization(
            accountId: record.accountID,
            at: record.connectionEndedAt ?? Date()
        )
    }

    public func clearReauthorization(account: String) throws {
        guard let writer else { throw AccountRecordStoreError.notWritableFromThisRole }
        try writer.clearNeedsReauthorization(accountId: account)
    }

    public func delete(account: String) throws {
        guard let writer else { throw AccountRecordStoreError.notWritableFromThisRole }
        try writer.deleteAccountRecord(accountId: account)
    }

    static let pageSize = 200

    // MARK: - Mapping

    static func row(from record: AccountRecord) -> AccountRecordRow {
        let (tag, step) = Self.domainStateColumns(record.domainState)
        return AccountRecordRow(
            accountId: record.accountID,
            email: record.email,
            displayName: record.displayName,
            domainIdentifier: record.domainIdentifier.rawValue,
            connectionState: record.connectionState.rawValue,
            lastErrorClass: record.lastErrorClass.rawValue,
            domainState: tag,
            domainStateStep: step,
            connectionEndedAt: record.connectionEndedAt
        )
    }

    /// Decoding is strict: an unrecognised value throws rather than falling back to a neighbour.
    ///
    /// The v9 CHECK constraints make every one of these unreachable from a database this build
    /// wrote, so reaching one means the row came from somewhere else — and silently reading an
    /// unknown `connection_state` as `.connected` would present an account as signed in when a
    /// newer build had recorded that it is not. This is the same choice `Command` already makes
    /// for `CommandName`. The one deliberate exception is the command drain, which reads names as
    /// raw text precisely so an unknown one can be left alone.
    static func record(from row: AccountRecordRow) throws -> AccountRecord {
        guard let domainIdentifier = DomainIdentifier(rawValue: row.domainIdentifier) else {
            throw AccountRecordStoreError.malformedRow(
                accountID: row.accountId,
                column: "domain_identifier",
                value: row.domainIdentifier
            )
        }
        guard let connectionState = AccountConnectionState(rawValue: row.connectionState) else {
            throw AccountRecordStoreError.malformedRow(
                accountID: row.accountId,
                column: "connection_state",
                value: row.connectionState
            )
        }
        guard let errorClass = AuthErrorClass(rawValue: row.lastErrorClass) else {
            throw AccountRecordStoreError.malformedRow(
                accountID: row.accountId,
                column: "last_error_class",
                value: row.lastErrorClass
            )
        }
        return AccountRecord(
            accountID: row.accountId,
            email: row.email,
            displayName: row.displayName,
            domainIdentifier: domainIdentifier,
            connectionState: connectionState,
            lastErrorClass: errorClass,
            domainState: try domainState(from: row),
            connectionEndedAt: row.connectionEndedAt
        )
    }

    /// `AccountDomainState` is one case with an associated value and two without, so it maps to a
    /// constrained tag column plus a nullable step. A `nil` step under `removalInterrupted` is a
    /// real state (SCR-0004 R21c: the sequence failed on its very first step), not a decode
    /// failure — a non-`nil` step naming no `RemovalStep` is.
    static func domainState(from row: AccountRecordRow) throws -> AccountDomainState {
        switch row.domainState {
        case "healthy":
            return .healthy
        case "unregisterable":
            return .unregisterable
        case "removalInterrupted":
            guard let raw = row.domainStateStep else { return .removalInterrupted(lastCompletedStep: nil) }
            guard let step = RemovalStep(rawValue: raw) else {
                throw AccountRecordStoreError.malformedRow(
                    accountID: row.accountId,
                    column: "domain_state_step",
                    value: raw
                )
            }
            return .removalInterrupted(lastCompletedStep: step)
        default:
            throw AccountRecordStoreError.malformedRow(
                accountID: row.accountId,
                column: "domain_state",
                value: row.domainState
            )
        }
    }

    static func domainStateColumns(_ state: AccountDomainState) -> (tag: String, step: String?) {
        switch state {
        case .healthy: return ("healthy", nil)
        case .unregisterable: return ("unregisterable", nil)
        case let .removalInterrupted(step): return ("removalInterrupted", step?.rawValue)
        }
    }
}

public enum AccountRecordStoreError: Error, Equatable, CustomStringConvertible {
    /// R2 — this handle was opened for reading only. The File Provider extension holds one.
    case notWritableFromThisRole
    case malformedRow(accountID: String, column: String, value: String)

    public var description: String {
        switch self {
        case .notWritableFromThisRole:
            return "account records are written by the host role only (SCR-0020 R2)"
        case let .malformedRow(accountID, column, value):
            return "account \(accountID) carries an unrecognised \(column): '\(value)'"
        }
    }
}

/// The extension's single permitted account-record write (SCR-0002 R22).
///
/// A protocol of exactly one member, so `AppCore` need not import the store's concrete type and so
/// the permitted surface is impossible to widen by accident: adding a second write to the extension
/// means adding a member here, in a file whose whole purpose is to say there is only one.
public protocol AccountReauthorizationLatching: Sendable {
    func latchAccountNeedsReauthorization(accountId: String, at: Date) throws
}
