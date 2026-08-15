import Foundation

public enum AccountConnectionState: String, Sendable, Equatable, Codable, CaseIterable {
    case connected
    case needsReauthorization
    case signedOut
}

/// The non-secret facts about a connected account (spec R16).
///
/// This is the shape that goes to the SCR-0001 shared store and that SCR-0008 renders. It
/// carries no token material of any kind — deliberately, because the shared store is not the
/// Keychain and has neither its access control nor its accessibility class.
///
/// **Amended by SCR-0004's out-of-family review:** `domainIdentifier` is a required field, and
/// sign-out no longer clears the record (see `AuthCoordinator.signOut`). SCR-0004 clause 2 needs
/// somewhere to persist the per-account domain UUID, and SCR-0001's tables — `items`,
/// `sync_anchors`, `transfers`, `pins`, `conflicts`, `errors`, `commands` — carry no account
/// identity at all, so an earlier reading of that clause pointed at a column that does not exist.
/// The account record is where it lives.
public struct AccountRecord: Sendable, Equatable, Codable {
    public var accountID: String
    public var email: String
    public var displayName: String?
    /// SCR-0004 R2 — the identity of this account's Finder sidebar entry, minted at first
    /// sign-in and stable thereafter. Required, not optional: an account without one cannot be
    /// reconciled against the registered domains, and a default would let a caller create that
    /// state by omission.
    public var domainIdentifier: DomainIdentifier
    public var connectionState: AccountConnectionState
    public var lastErrorClass: AuthErrorClass
    /// SCR-0004 R16/R21 — how this account's *domain registration* stands, which is a different
    /// axis from `connectionState`: an account can be connected and unregisterable, or signed out
    /// and perfectly registered.
    public var domainState: AccountDomainState
    /// When the connection ended, for R27's "Google ended the connection 2 hours ago".
    public var connectionEndedAt: Date?

    public init(
        accountID: String,
        email: String,
        displayName: String? = nil,
        domainIdentifier: DomainIdentifier,
        connectionState: AccountConnectionState = .connected,
        lastErrorClass: AuthErrorClass = .none,
        domainState: AccountDomainState = .healthy,
        connectionEndedAt: Date? = nil
    ) {
        self.accountID = accountID
        self.email = email
        self.displayName = displayName
        self.domainIdentifier = domainIdentifier
        self.connectionState = connectionState
        self.lastErrorClass = lastErrorClass
        self.domainState = domainState
        self.connectionEndedAt = connectionEndedAt
    }

    /// Spec R23 — any access-group process answers this from the record alone, before it
    /// issues a token request.
    public var needsReauthorization: Bool { connectionState == .needsReauthorization }
}

/// Spec R16 — SCR-0001 supplies the concrete shared store; this feature only depends on the
/// protocol so the credential layer can be built and tested ahead of it.
public protocol AccountRecordStore: Sendable {
    /// Move an account out of `needsReauthorization`. See `upsert` — that call deliberately cannot
    /// do it, so this is the only way, and it belongs on the one path where new credentials have
    /// actually been stored.
    func clearReauthorization(account: String) throws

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
        // Mirrors the durable store's rule, so a test using this double sees the same behaviour:
        // a general re-statement of the record cannot clear the reauthorization latch. A double
        // that were more permissive than the real thing would make the lost-update bug untestable
        // in exactly the tests most likely to look for it.
        if record.connectionState != .needsReauthorization,
            records[record.accountID]?.connectionState == .needsReauthorization {
            var preserved = record
            preserved.connectionState = .needsReauthorization
            preserved.lastErrorClass = .terminal
            records[record.accountID] = preserved
            return
        }
        records[record.accountID] = record
    }

    public func clearReauthorization(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard var record = records[account],
            record.connectionState == .needsReauthorization
        else { return }
        record.connectionState = .connected
        record.lastErrorClass = .none
        record.connectionEndedAt = nil
        records[account] = record
    }

    public func delete(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        records[account] = nil
    }
}
