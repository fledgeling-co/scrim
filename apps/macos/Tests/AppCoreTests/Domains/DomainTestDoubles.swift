import Foundation

@testable import AppCore

/// Stores that can be told to fail one operation, so AC8 can inject a failure at *every* step of
/// the removal sequence rather than only at the steps whose double happens to be fallible.
///
/// They wrap the shipped in-memory doubles rather than replacing them: the behaviour under test
/// is the coordinator's bookkeeping, and a second implementation of a store would be a second
/// thing that could be wrong.
final class FailableAccountRecordStore: AccountRecordStore, @unchecked Sendable {
    private let inner: InMemoryAccountRecordStore
    var deleteFailure: Error?

    init(seed: [AccountRecord] = []) {
        inner = InMemoryAccountRecordStore(seed: seed)
    }

    func record(for account: String) throws -> AccountRecord? { try inner.record(for: account) }
    func allRecords() throws -> [AccountRecord] { try inner.allRecords() }
    func upsert(_ record: AccountRecord) throws { try inner.upsert(record) }
    func clearReauthorization(account: String) throws {
        try inner.clearReauthorization(account: account)
    }

    func delete(account: String) throws {
        if let deleteFailure { throw deleteFailure }
        try inner.delete(account: account)
    }
}

final class FailableCredentialStore: CredentialStore, @unchecked Sendable {
    private let inner: InMemoryCredentialStore
    var deleteFailure: Error?

    init(seed: [StoredCredential] = []) {
        inner = InMemoryCredentialStore(seed: seed)
    }

    func load(account: String) throws -> StoredCredential? { try inner.load(account: account) }
    func save(_ credential: StoredCredential) throws { try inner.save(credential) }

    func delete(account: String) throws {
        if let deleteFailure { throw deleteFailure }
        try inner.delete(account: account)
    }
}
