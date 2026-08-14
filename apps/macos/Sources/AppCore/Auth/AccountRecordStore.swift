import Foundation

public enum AccountConnectionState: String, Sendable, Equatable, Codable {
    case connected
    case needsReauthorization
    case signedOut
}

/// The non-secret facts about a connected account (spec R16).
///
/// This is the shape that goes to the SCR-0001 shared store and that SCR-0008 renders. It
/// carries no token material of any kind — deliberately, because the shared store is not the
/// Keychain and has neither its access control nor its accessibility class.
public struct AccountRecord: Sendable, Equatable, Codable {
    public var accountID: String
    public var email: String
    public var displayName: String?
    public var connectionState: AccountConnectionState
    public var lastErrorClass: AuthErrorClass
    /// When the connection ended, for R27's "Google ended the connection 2 hours ago".
    public var connectionEndedAt: Date?

    public init(
        accountID: String,
        email: String,
        displayName: String? = nil,
        connectionState: AccountConnectionState = .connected,
        lastErrorClass: AuthErrorClass = .none,
        connectionEndedAt: Date? = nil
    ) {
        self.accountID = accountID
        self.email = email
        self.displayName = displayName
        self.connectionState = connectionState
        self.lastErrorClass = lastErrorClass
        self.connectionEndedAt = connectionEndedAt
    }

    /// Spec R23 — any access-group process answers this from the record alone, before it
    /// issues a token request.
    public var needsReauthorization: Bool { connectionState == .needsReauthorization }
}

/// Spec R16 — SCR-0001 supplies the concrete shared store; this feature only depends on the
/// protocol so the credential layer can be built and tested ahead of it.
public protocol AccountRecordStore: Sendable {
    func record(for account: String) throws -> AccountRecord?
    func allRecords() throws -> [AccountRecord]
    func upsert(_ record: AccountRecord) throws
    func delete(account: String) throws
}

public final class InMemoryAccountRecordStore: AccountRecordStore, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [String: AccountRecord] = [:]

    public init(seed: [AccountRecord] = []) {
        for record in seed { records[record.accountID] = record }
    }

    public func record(for account: String) throws -> AccountRecord? {
        lock.lock()
        defer { lock.unlock() }
        return records[account]
    }

    public func allRecords() throws -> [AccountRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records.values.sorted { $0.accountID < $1.accountID }
    }

    public func upsert(_ record: AccountRecord) throws {
        lock.lock()
        defer { lock.unlock() }
        records[record.accountID] = record
    }

    public func delete(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        records[account] = nil
    }
}
