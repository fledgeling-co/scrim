#if SCRIM_PIN_SPIKE

    import Foundation

    /// Drive operations this spike performs, and what each costs.
    ///
    /// The unit figures are Drive's published per-method costs as `SYNTHESIS.md` lists them
    /// (`files.list` = 100, download = 200, `files.get` = 5, `files.update` = 50), corroborated for
    /// list and download by `claude-local.md` line 22.
    ///
    /// **Drive reports no spend.** Nothing in the API returns units charged, so this ledger is our
    /// call count multiplied by a published table, and every record says so. It is an estimate that
    /// is exact in call count and inherited in price.
    public enum SpikeDriveOperation: String, Codable, Sendable, CaseIterable {
        case filesList
        case download
        case filesGet
        case filesUpdate

        public var quotaUnits: Int {
            switch self {
            case .filesList: return 100
            case .download: return 200
            case .filesGet: return 5
            case .filesUpdate: return 50
            }
        }
    }

    /// A 403 or 429 as it arrived, with Drive's own `reason` string.
    ///
    /// **A metric, never a verdict.** Q3 settled it and `DESIGN.md` is explicit: rate limiting is
    /// normal operation, and presenting it as an error generates support load for a system working
    /// correctly. Nothing in `SpikeRunValidity` reads this, and no test may fail on one.
    public struct SpikeThrottleEvent: Codable, Sendable, Equatable {
        public var at: Date
        public var status: Int
        /// Drive's `error.errors[].reason` — `userRateLimitExceeded`, `rateLimitExceeded`,
        /// `dailyLimitExceeded` and so on. Recorded raw; classification is SCR-0018's job.
        public var reason: String
        public var operation: SpikeDriveOperation

        public init(at: Date, status: Int, reason: String, operation: SpikeDriveOperation) {
            self.at = at
            self.status = status
            self.reason = reason
            self.operation = operation
        }
    }

    /// R11's quota half, as a record.
    public struct SpikeQuotaTally: Codable, Sendable, Equatable {
        public var callsByOperation: [String: Int]
        public var throttleEvents: [SpikeThrottleEvent]

        public init(
            callsByOperation: [String: Int] = [:],
            throttleEvents: [SpikeThrottleEvent] = []
        ) {
            self.callsByOperation = callsByOperation
            self.throttleEvents = throttleEvents
        }

        public func calls(_ operation: SpikeDriveOperation) -> Int {
            callsByOperation[operation.rawValue] ?? 0
        }

        /// AC6's figure. **Download units only** — the floor is per blob because folders cost
        /// enumeration rather than download, and folding enumeration into this total would let an
        /// arm clear a download floor by listing.
        public var downloadUnits: Int {
            calls(.download) * SpikeDriveOperation.download.quotaUnits
        }

        /// AC5's total, across every operation type.
        public var totalUnits: Int {
            SpikeDriveOperation.allCases.reduce(0) { $0 + calls($1) * $1.quotaUnits }
        }

        public var count403: Int { throttleEvents.filter { $0.status == 403 }.count }
        public var count429: Int { throttleEvents.filter { $0.status == 429 }.count }
    }

    /// Accumulates the tally. Thread-safe because both of Arm B's queues feed it.
    public final class SpikeQuotaLedger: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [String: Int] = [:]
        private var throttles: [SpikeThrottleEvent] = []

        public init() {}

        public func record(_ operation: SpikeDriveOperation, count: Int = 1) {
            lock.withLock { calls[operation.rawValue, default: 0] += count }
        }

        /// Records the throttle **and** the call: a 403 or 429 still spent the request.
        public func recordThrottle(
            status: Int,
            reason: String,
            operation: SpikeDriveOperation,
            at: Date = Date()
        ) {
            lock.withLock {
                calls[operation.rawValue, default: 0] += 1
                throttles.append(
                    SpikeThrottleEvent(
                        at: at,
                        status: status,
                        reason: reason,
                        operation: operation
                    )
                )
            }
        }

        public func tally() -> SpikeQuotaTally {
            lock.withLock {
                SpikeQuotaTally(callsByOperation: calls, throttleEvents: throttles)
            }
        }
    }

#endif
