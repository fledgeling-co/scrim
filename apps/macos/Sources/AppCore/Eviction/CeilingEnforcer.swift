import Foundation
import SyncStore

/// Clauses 15–17 — the cache ceiling, which has no OS equivalent.
///
/// macOS evicts only under *urgent* disk need and reclaims the minimum least-recently-used set
/// across every purgeable source (WWDC21 10182). There is no system knob for "keep this domain
/// under 10 GB", so a ceiling can only be enforced by us — and, because it fights the OS's own
/// policy if it runs eagerly, it is **off by default** (clause 15) and floored at five minutes
/// between passes (clause 16).
/// - Composition: unreachable - nothing in `Sources/` constructs this. SCR-0012 specified a
///   cache ceiling and tested the enforcer; no root runs it, so the ceiling is not enforced at
///   runtime. Recorded in `ReachabilityTests.knownUnreachable`.
public actor CeilingEnforcer {
    private let domainId: String
    private let engine: EvictionEngine
    private let store: StoreReading
    private let clock: StoreClock
    private let minimumInterval: TimeInterval
    /// How many candidates one pass may consider. A bound rather than the whole materialized set,
    /// because the pass is proactive and a proactive pass that walks 100,000 rows is a background
    /// job the user did not ask for.
    private let candidateLimit: Int

    private var lastPassAt: Date?

    public init(
        domainId: String,
        engine: EvictionEngine,
        store: StoreReading,
        clock: StoreClock = EvictionWallClock(),
        minimumInterval: TimeInterval = 300,
        candidateLimit: Int = 500
    ) {
        self.domainId = domainId
        self.engine = engine
        self.store = store
        self.clock = clock
        self.minimumInterval = minimumInterval
        self.candidateLimit = candidateLimit
    }

    /// What a pass did. A value rather than a log line, because clause 17's state is something the
    /// user is shown and a state nobody can render is a state that fails silently.
    public enum Outcome: Equatable, Sendable {
        /// Clause 15's default. Scrim performed no proactive eviction whatsoever.
        case systemManaged
        /// Clause 16's floor. The pass was not due.
        case throttled(nextEligibleAt: Date)
        case alreadyUnderCeiling(materializedBytes: Int64, ceiling: Int64)
        /// Clause 17 — the pin set alone is over the ceiling. **Zero** `evictItem` calls: evicting
        /// cached items could not get under it and would cost the user their cache for nothing.
        case pinnedExceedsCeiling(pinnedBytes: Int64, ceiling: Int64)
        /// Clause 16 ran. The run carries what it freed and what it could not.
        case enforced(EvictionRunReport)
        /// Over the ceiling with nothing evictable left — every remaining byte is pinned, held
        /// open, or carrying an unfinished upload. Reported rather than retried in a loop.
        case noEvictableCandidates(materializedBytes: Int64, ceiling: Int64)
    }

    @discardableResult
    public func enforce(ceiling: CacheCeiling) async throws -> Outcome {
        guard let limit = ceiling.limit else {
            // AC8 — the default issues no `evictItem` call regardless of materialized bytes. It
            // returns before reading anything, so there is no path from here to the engine at all.
            return .systemManaged
        }
        let now = clock.now()
        if let lastPassAt, now.timeIntervalSince(lastPassAt) < minimumInterval {
            return .throttled(nextEligibleAt: lastPassAt.addingTimeInterval(minimumInterval))
        }

        let totals = try store.materializedByteTotals(domainId: domainId)
        if totals.total <= limit {
            return .alreadyUnderCeiling(materializedBytes: totals.total, ceiling: limit)
        }
        if totals.pinned > limit {
            // Clause 17 — and the floor is *not* stamped, because nothing was done and a state
            // the user has to act on should not be rate-limited into invisibility.
            return .pinnedExceedsCeiling(pinnedBytes: totals.pinned, ceiling: limit)
        }

        // Clause 12 — pinned rows are excluded **in the query's `WHERE`**, not filtered after the
        // fact. The two only differ on one fixture: where the pinned item is itself the least
        // recently used item, which is exactly the shape a month-old kept-offline folder takes.
        let candidates = try store.evictionLRUCandidates(
            domainId: domainId,
            limit: candidateLimit
        )
        guard !candidates.isEmpty else {
            return .noEvictableCandidates(materializedBytes: totals.total, ceiling: limit)
        }

        // Ascending last-access order, taking only as many as the ceiling needs. Taking the whole
        // candidate list would evict past the ceiling — which is a cache the user then pays to
        // refill for no benefit.
        var remaining = totals.total
        var targets: [String] = []
        for candidate in candidates {
            targets.append(candidate.fileId)
            remaining -= candidate.bytes
            if remaining <= limit { break }
        }

        lastPassAt = now
        let report = try await engine.freeUpSpace(targets: targets, trigger: .cacheCeiling)
        return .enforced(report)
    }
}
