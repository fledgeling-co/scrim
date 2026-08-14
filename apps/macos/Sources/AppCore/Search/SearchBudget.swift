import Foundation

/// R17 and A4 — the per-domain quota budget, as a token bucket in `files.list` units.
///
/// **The ceiling this defends is the project's, not the user's.** A `files.list` is 100 quota
/// units; the per-user ceiling is 325,000 units/min (about 3,250 calls), which a single person
/// typing cannot approach. The 1,000,000 units/min *project* ceiling is shared across every Scrim
/// install, so a debounce regression turns one user's keystrokes into `403`s that degrade
/// enumeration for people who never searched. 3,000 units/min per domain is roughly 1% of the user
/// ceiling and leaves enumeration and change polling their share.
///
/// An empty bucket finishes the page with no results. It never queues: a queued search is answered
/// after the user has moved on, having spent the quota anyway.
public struct SearchBudget: Sendable, Equatable {
    /// What one `files.list` costs (Drive's usage-limits guide).
    public static let filesListUnits = 100.0
    /// A4 — 3,000 units/min, which is 30 `files.list` calls a minute for one account.
    public static let defaultCapacityUnits = 3_000.0
    public static let defaultRefillWindow: TimeInterval = 60

    public let capacityUnits: Double
    /// Units restored per second. The bucket refills continuously rather than resetting on a
    /// minute boundary, so a burst at 59 seconds followed by one at 61 is not two full budgets.
    public let refillUnitsPerSecond: Double

    private var available: Double
    private var lastRefill: Date

    public init(
        capacityUnits: Double = SearchBudget.defaultCapacityUnits,
        refillWindow: TimeInterval = SearchBudget.defaultRefillWindow,
        now: Date
    ) {
        self.capacityUnits = capacityUnits
        self.refillUnitsPerSecond = refillWindow > 0 ? capacityUnits / refillWindow : capacityUnits
        self.available = capacityUnits
        self.lastRefill = now
    }

    public func availableUnits(at now: Date) -> Double {
        min(capacityUnits, available + max(0, now.timeIntervalSince(lastRefill)) * refillUnitsPerSecond)
    }

    /// Takes `units` if they are there. Returns false and takes nothing otherwise — a partial
    /// deduction would let a bucket that cannot fund a call still be drained by trying.
    public mutating func consume(_ units: Double = SearchBudget.filesListUnits, at now: Date) -> Bool {
        available = availableUnits(at: now)
        lastRefill = now
        guard available >= units else { return false }
        available -= units
        return true
    }
}

/// The bucket's lifetime is the domain's, not one enumerator's.
///
/// The system hands out a fresh `NSFileProviderSearchEnumerator` per query string (the header
/// documents `invalidate` on query change), so a budget owned by an enumerator would be a fresh
/// full budget on every keystroke — which is exactly the state it exists to prevent. One of these
/// lives on the extension instance, and there is one extension instance per domain.
public final class SearchBudgetKeeper: @unchecked Sendable {
    private let lock = NSLock()
    private var budget: SearchBudget
    private let clock: @Sendable () -> Date

    public init(
        budget: SearchBudget? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.clock = clock
        self.budget = budget ?? SearchBudget(now: clock())
    }

    public func consume(_ units: Double = SearchBudget.filesListUnits) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return budget.consume(units, at: clock())
    }

    public func availableUnits() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return budget.availableUnits(at: clock())
    }
}
