import Foundation

/// The aggregate throughput readout the popover header renders (clauses 6, 14).
public struct ThroughputReadout: Equatable, Sendable {
    /// Every retained progress reports `isFinished` (clause 6). Idle carries no rate at all —
    /// not "0 B/s".
    public let isIdle: Bool
    /// `nil` until there are two samples to take a rate over, and `nil` whenever idle. Bytes/sec is
    /// a rate over two timestamped samples of `completedUnitCount`, never a snapshot value.
    public let bytesPerSecond: Double?
    public let bytesRemaining: Int64
    public let itemsRemaining: Int
    public let itemsInFlight: Int
    /// Remaining bytes over the rate. `nil` without a rate.
    public let eta: TimeInterval?

    public static let idle = ThroughputReadout(
        isIdle: true,
        bytesPerSecond: nil,
        bytesRemaining: 0,
        itemsRemaining: 0,
        itemsInFlight: 0,
        eta: nil
    )

    public init(
        isIdle: Bool,
        bytesPerSecond: Double?,
        bytesRemaining: Int64,
        itemsRemaining: Int,
        itemsInFlight: Int,
        eta: TimeInterval?
    ) {
        self.isIdle = isIdle
        self.bytesPerSecond = bytesPerSecond
        self.bytesRemaining = bytesRemaining
        self.itemsRemaining = itemsRemaining
        self.itemsInFlight = itemsInFlight
        self.eta = eta
    }
}

/// Clause 6 — aggregate throughput computed only from the retained progress objects.
///
/// Two timestamped samples, paired by readout id. A progress that finishes between two samples is
/// dropped from the rate rather than counted: the framework resets a finished progress to
/// `completedUnitCount == 1`, which as a delta would read as the transfer running backwards.
public struct ThroughputSampler: Sendable {
    private var previous: [String: ProgressReadout] = [:]
    private var previousSampledAt: Date?

    public init() {}

    public mutating func reset() {
        previous = [:]
        previousSampledAt = nil
    }

    /// Takes one sample and returns the readout it produces with the previous one.
    public mutating func ingest(_ readouts: [ProgressReadout], at now: Date) -> ThroughputReadout {
        defer {
            previous = Dictionary(readouts.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            previousSampledAt = now
        }

        // Clause 6: idle is `isFinished == true` on every retained progress.
        let inFlight = readouts.filter { !$0.isFinished }
        guard !inFlight.isEmpty else { return .idle }

        let bytesRemaining = inFlight.reduce(Int64(0)) { $0 + $1.bytesRemaining }
        let itemsRemaining = inFlight.reduce(Int64(0)) { $0 + $1.itemsRemaining }

        var rate: Double?
        if let last = previousSampledAt {
            let elapsed = now.timeIntervalSince(last)
            if elapsed > 0 {
                var delta: Int64 = 0
                var pairs = 0
                for readout in inFlight {
                    guard let before = previous[readout.id], !before.isFinished else { continue }
                    pairs += 1
                    delta += max(0, readout.completedUnitCount - before.completedUnitCount)
                }
                if pairs > 0 { rate = Double(delta) / elapsed }
            }
        }

        var eta: TimeInterval?
        if let rate, rate > 0 { eta = Double(bytesRemaining) / rate }

        return ThroughputReadout(
            isIdle: false,
            bytesPerSecond: rate,
            bytesRemaining: bytesRemaining,
            itemsRemaining: Int(itemsRemaining),
            itemsInFlight: inFlight.count,
            eta: eta
        )
    }
}
