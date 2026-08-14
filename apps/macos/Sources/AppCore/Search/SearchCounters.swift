import Foundation
import SyncStore

/// R21 and R25 — what the search path records, and the reason it can only record keys.
///
/// The protocol takes a `CounterKey` and an amount. There is no member that accepts a string, so
/// the user's query cannot reach diagnostics even by accident: "the query string is never logged"
/// is a property of this signature rather than a rule about call sites. That matters more here
/// than elsewhere — the query is the most sensitive thing this feature touches, and a log line
/// written "just for debugging" is how it would escape.
public protocol SearchCounting: Sendable {
    func increment(_ key: CounterKey, by amount: Int64)
}

extension SearchCounting {
    public func increment(_ key: CounterKey) { increment(key, by: 1) }
}

/// The shipping recorder: the shared store's `counters` table.
///
/// A failed write is swallowed. A diagnostics counter is not worth failing a user's search over,
/// and the two conditions that would make this throw — a tombstoned domain, a store that will not
/// open — are already visible everywhere else.
public struct StoreSearchCounters: SearchCounting {
    private let domainId: String
    private let store: ExtensionStoring

    public init(domainId: String, store: ExtensionStoring) {
        self.domainId = domainId
        self.store = store
    }

    public func increment(_ key: CounterKey, by amount: Int64) {
        try? store.incrementCounter(domainId: domainId, key: key, by: amount)
    }
}

/// A recorder that drops everything, for a path with no counters wired.
public struct NullSearchCounters: SearchCounting {
    public init() {}
    public func increment(_ key: CounterKey, by amount: Int64) {}
}
