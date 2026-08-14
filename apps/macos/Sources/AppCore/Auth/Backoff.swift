import Foundation

/// The clock boundary, so expiry arithmetic is assertable without waiting (spec A8).
public protocol DateProviding: Sendable {
    func now() -> Date
}

public struct SystemClock: DateProviding {
    public init() {}
    public func now() -> Date { Date() }
}

/// The sleep boundary — a recording double turns R21's backoff into an assertion (spec A10).
public protocol Sleeping: Sendable {
    func sleep(_ duration: TimeInterval) async throws
}

public struct TaskSleeper: Sleeping {
    public init() {}
    public func sleep(_ duration: TimeInterval) async throws {
        guard duration > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
    }
}

/// Full jitter samples the whole `[0, ceiling]` range, so the delay legitimately goes down
/// between attempts. Injectable so A10 can record the ranges rather than the wall clock.
public protocol JitterSource: Sendable {
    func sample(in range: ClosedRange<TimeInterval>) -> TimeInterval
}

public struct SystemJitter: JitterSource {
    public init() {}
    public func sample(in range: ClosedRange<TimeInterval>) -> TimeInterval {
        guard range.upperBound > range.lowerBound else { return range.lowerBound }
        return TimeInterval.random(in: range)
    }
}

/// Spec R21 — truncated exponential backoff with full jitter, capped at 64 s.
public struct Backoff: Sendable {
    public let base: TimeInterval
    public let cap: TimeInterval

    public init(base: TimeInterval, cap: TimeInterval) {
        self.base = base
        self.cap = cap
    }

    /// The sampling ceiling for attempt *n* (0-based): `min(cap, base × 2^n)`. Non-decreasing
    /// and saturating at `cap`, which is what A10 asserts — the delays themselves are not
    /// monotone, and cannot be, because full jitter samples from zero every time.
    public func ceiling(forAttempt attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return min(cap, base) }
        // Exponent is capped before `pow` so a long-running retry loop cannot overflow into
        // infinity and make `min` return a nonsense ceiling.
        let exponent = Double(min(attempt, 32))
        return min(cap, base * pow(2, exponent))
    }

    public func range(forAttempt attempt: Int) -> ClosedRange<TimeInterval> {
        0...ceiling(forAttempt: attempt)
    }

    public func delay(forAttempt attempt: Int, jitter: JitterSource) -> TimeInterval {
        jitter.sample(in: range(forAttempt: attempt))
    }
}
