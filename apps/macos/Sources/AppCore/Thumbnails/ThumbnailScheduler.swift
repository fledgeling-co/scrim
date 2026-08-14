import Foundation

/// R13's rate limiter. One per scheduler, and never shared: two schedulers sharing a bucket would
/// be one scheduler wearing two names, which is the shape AC6b exists to reject.
public final class TokenBucket: @unchecked Sendable {
    public let capacity: Double
    public let refillPerSecond: Double
    private let lock = NSLock()
    private var tokens: Double
    private var lastRefill: Date

    public init(capacity: Double, refillPerSecond: Double, now: Date = Date()) {
        self.capacity = capacity
        self.refillPerSecond = refillPerSecond
        tokens = capacity
        lastRefill = now
    }

    /// True when a token was available and taken.
    public func take(now: Date) -> Bool {
        lock.withLock {
            let elapsed = max(0, now.timeIntervalSince(lastRefill))
            tokens = min(capacity, tokens + elapsed * refillPerSecond)
            lastRefill = now
            guard tokens >= 1 else { return false }
            tokens -= 1
            return true
        }
    }

    public var available: Double { lock.withLock { tokens } }
}

/// R13, R14, R17 — the dedicated, bounded, low-priority thumbnail scheduler.
///
/// Three properties are load-bearing and each has a criterion:
///
/// 1. **It is a separate instance holding a separate `URLSession` and a separate token bucket**
///    (R13/AC6b). Saturating it to its cap leaves another scheduler's admitted count unchanged, and
///    the reverse. Asserting merely that two objects exist would also pass on a design that shares
///    one session, which is the thing R13 forbids.
/// 2. **Admission control is strict** (R14/AC7). While the count of in-flight *user-initiated*
///    content downloads is above zero, no new network request is admitted. Cache hits (R8) never
///    reach here, so they are still served during a download.
/// 3. **A system-initiated fetch does not freeze it** (AC7b). `interactiveFetchesInFlight` counts
///    non-system fetches only, so a background fill — which the system does constantly — cannot
///    stall previews for its whole duration. A scheduler that yielded to every fetch would never
///    run.
public final class ThumbnailScheduler: @unchecked Sendable {
    public struct Counters: Sendable, Equatable {
        public var admitted: Int
        public var maximumObservedConcurrency: Int
        public var admissionsDeferredForDownloads: Int
        public var rateLimitBackoffs: Int
    }

    /// Names the instance in diagnostics; two schedulers are told apart by identity, not by this.
    public let label: String
    public let configuration: ThumbnailConfiguration
    public let transport: ThumbnailStreaming
    public let bucket: TokenBucket

    private let interactiveFetches: InteractiveFetchCounting
    private let clock: DateProviding
    private let sleeper: Sleeping
    private let jitter: JitterSource

    private let lock = NSLock()
    private var inFlight = 0
    private var counters = Counters(
        admitted: 0,
        maximumObservedConcurrency: 0,
        admissionsDeferredForDownloads: 0,
        rateLimitBackoffs: 0
    )
    private var notBefore: Date?
    private var rateLimitAttempt = 0

    public init(
        label: String,
        configuration: ThumbnailConfiguration = ThumbnailConfiguration(),
        transport: ThumbnailStreaming,
        interactiveFetches: InteractiveFetchCounting = MutableInteractiveFetchCount(),
        bucket: TokenBucket? = nil,
        clock: DateProviding = SystemClock(),
        sleeper: Sleeping = TaskSleeper(),
        jitter: JitterSource = SystemJitter()
    ) {
        self.label = label
        self.configuration = configuration
        self.transport = transport
        self.interactiveFetches = interactiveFetches
        // A bucket generous enough not to be the binding constraint in ordinary use: the binding
        // constraints are `maxInFlightThumbnails` and R14's freeze. It exists so a runaway gallery
        // scroll has a ceiling that is not the concurrency limit.
        self.bucket = bucket ?? TokenBucket(capacity: 32, refillPerSecond: 16, now: clock.now())
        self.clock = clock
        self.sleeper = sleeper
        self.jitter = jitter
    }

    public var snapshot: Counters { lock.withLock { counters } }

    /// Identity, for AC6b. Two schedulers must not share a transport object.
    public var transportIdentity: ObjectIdentifier { ObjectIdentifier(transport as AnyObject) }
    public var bucketIdentity: ObjectIdentifier { ObjectIdentifier(bucket) }

    /// Runs `body` once every gate opens, holding one concurrency slot for its duration.
    ///
    /// The `files.get` fallback goes through here too, deliberately. A `thumbnailLink` GET is not a
    /// priced Drive method, but a `files.get` is 5 units — and a cold gallery scroll during a user
    /// download is exactly the burst R14 exists to prevent.
    public func withAdmission<T>(_ body: () async throws -> T) async rethrows -> T {
        await waitForAdmission()
        defer { releaseSlot() }
        return try await body()
    }

    private func waitForAdmission() async {
        while true {
            if Task.isCancelled { return }
            let now = clock.now()

            // R14 — strict. Not a weighted share: bandwidth sharing is not observable at this seam
            // and so could not be asserted, whereas "no new request at all" can be.
            if interactiveFetches.interactiveFetchesInFlight > 0 {
                lock.withLock { counters.admissionsDeferredForDownloads += 1 }
                try? await sleeper.sleep(configuration.admissionPollInterval)
                continue
            }

            let wait: TimeInterval? = lock.withLock {
                guard let notBefore, notBefore > now else { return nil }
                return notBefore.timeIntervalSince(now)
            }
            if let wait {
                try? await sleeper.sleep(wait)
                continue
            }

            guard bucket.take(now: now) else {
                try? await sleeper.sleep(configuration.admissionPollInterval)
                continue
            }

            let admitted: Bool = lock.withLock {
                guard inFlight < configuration.maxInFlightThumbnails else { return false }
                inFlight += 1
                counters.admitted += 1
                counters.maximumObservedConcurrency = max(
                    counters.maximumObservedConcurrency,
                    inFlight
                )
                return true
            }
            if admitted { return }
            try? await sleeper.sleep(configuration.admissionPollInterval)
        }
    }

    private func releaseSlot() {
        lock.withLock { inFlight = max(0, inFlight - 1) }
    }

    /// R17 — a 429 backs off **this scheduler only**, raises no user-visible error state, and does
    /// not touch content transfers. `DESIGN.md`: rate limiting is normal operation, and presenting
    /// it as an error generates support load for a system working correctly.
    ///
    /// A `Retry-After` is honoured as a floor; without one the ladder is SCR-0002's `Backoff` with
    /// full jitter.
    public func noteRateLimited(retryAfter: TimeInterval?) {
        let now = clock.now()
        lock.withLock {
            let laddered = configuration.backoff.delay(forAttempt: rateLimitAttempt, jitter: jitter)
            rateLimitAttempt += 1
            counters.rateLimitBackoffs += 1
            let delay = max(retryAfter ?? 0, laddered)
            let candidate = now.addingTimeInterval(delay)
            if let existing = notBefore, existing > candidate { return }
            notBefore = candidate
        }
    }

    /// A success clears the ladder, so one 429 in a long session does not permanently slow it.
    public func noteSucceeded() {
        lock.withLock { rateLimitAttempt = 0 }
    }

    /// When the scheduler will next admit, or nil when it is open. AC8 reads this.
    public var admittingNoEarlierThan: Date? { lock.withLock { notBefore } }
}
