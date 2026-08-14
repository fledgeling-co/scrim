import Foundation

/// A test-injectable clock. Lease reclaim and error coalescing compare against it, so AC3 can
/// advance time instead of sleeping.
public protocol StoreClock: Sendable {
    func now() -> Date
}

public struct SystemClock: StoreClock {
    public init() {}
    public func now() -> Date { Date() }
}

/// A clock whose reading the test sets. `Sendable` via a lock because the spike helper reads it
/// from more than one queue.
public final class MutableClock: StoreClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    public init(_ start: Date = Date()) { current = start }

    public func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public func set(_ date: Date) {
        lock.lock()
        current = date
        lock.unlock()
    }

    public func advance(by interval: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(interval)
        lock.unlock()
    }
}
