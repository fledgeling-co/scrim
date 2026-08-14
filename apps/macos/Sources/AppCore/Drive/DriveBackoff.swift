import Foundation

/// Clause 23's backoff, which is **not** SCR-0002's.
///
/// The OAuth path uses full jitter (`Backoff`, sampling `0...ceiling`), where a delay may legally
/// go *down* between attempts. Drive's documented algorithm is different and this clause pins it
/// verbatim: `min(((2^n) + random_ms), maximum_backoff)` with `random_ms ≤ 1000` recalculated per
/// retry. The gap for attempt *n* is therefore in `[2^n, 2^n + 1]` seconds until the cap, which is
/// what AC10 asserts — a full-jitter delay would fail that assertion on its first sample, so
/// reusing `Backoff` here would have been a silent divergence from the clause.
///
/// `maximum_backoff` is **this feature's choice**, not a documented constant: Google says
/// "typically 32 or 64 seconds" and 64 is the value taken.
public struct DriveBackoff: Sendable {
    public static let maximumBackoffSeconds: TimeInterval = 64
    /// Google's `random_ms` bound, in seconds.
    public static let jitterCeilingSeconds: TimeInterval = 1

    public let cap: TimeInterval

    public init(cap: TimeInterval = DriveBackoff.maximumBackoffSeconds) {
        self.cap = cap
    }

    /// The deterministic part of the gap for a 0-based attempt index: `2^n`, before jitter and
    /// before the cap.
    public func exponentialTerm(forAttempt attempt: Int) -> TimeInterval {
        // Capped before `pow` so a long-running retry loop cannot overflow to infinity and make
        // `min` return a nonsense value.
        pow(2, Double(min(max(attempt, 0), 32)))
    }

    /// The range the gap for this attempt must fall in, cap included. AC10 asserts against this.
    public func range(forAttempt attempt: Int) -> ClosedRange<TimeInterval> {
        let base = exponentialTerm(forAttempt: attempt)
        return min(base, cap)...min(base + Self.jitterCeilingSeconds, cap)
    }

    public func delay(forAttempt attempt: Int, jitter: JitterSource) -> TimeInterval {
        let random = jitter.sample(in: 0...Self.jitterCeilingSeconds)
        return min(exponentialTerm(forAttempt: attempt) + random, cap)
    }
}
