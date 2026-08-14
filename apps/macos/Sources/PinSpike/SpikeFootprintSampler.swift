#if SCRIM_PIN_SPIKE

    import Darwin
    import Foundation

    /// One footprint reading. `sequence` is the sampler's own monotonic counter, reset to 0 on a
    /// fresh process — which is how a restart is detected without trusting a clock.
    public struct SpikeFootprintSample: Codable, Sendable, Equatable {
        public var at: Date
        public var physFootprintBytes: Int64
        public var sequence: Int
        /// The sampler's process-lifetime id. A new value across consecutive records is the
        /// discontinuity the `SIGKILL` leaves behind.
        public var sessionID: String

        public init(at: Date, physFootprintBytes: Int64, sequence: Int, sessionID: String) {
            self.at = at
            self.physFootprintBytes = physFootprintBytes
            self.sequence = sequence
            self.sessionID = sessionID
        }
    }

    /// A stretch of continuous sampling by one process lifetime.
    public struct SpikeFootprintSegment: Codable, Sendable, Equatable {
        public var sessionID: String
        public var startedAt: Date
        public var endedAt: Date
        public var sampleCount: Int
        public var peakBytes: Int64

        public var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }
        /// AC13's figure, per segment. A single sample has no rate; it is reported as such rather
        /// than as an infinite one.
        public var samplesPerSecond: Double? {
            guard sampleCount > 1, duration > 0 else { return nil }
            return Double(sampleCount - 1) / duration
        }
    }

    /// The whole of a run's RSS evidence, split at every discontinuity.
    ///
    /// **Never one interpolated series.** The in-process sampler dies with the `SIGKILL` by
    /// construction, so the gap is real; a sampler that smooths across it reports a peak that was
    /// never measured, and AC13's "≥ 1 sample/second for the duration of the run" would then be
    /// satisfied by arithmetic rather than by sampling.
    public struct SpikeFootprintCoverage: Codable, Sendable, Equatable {
        public var segments: [SpikeFootprintSegment]

        public var hasDiscontinuity: Bool { segments.count > 1 }
        /// The peak across every segment. Valid because it is a maximum of measured values.
        public var peakBytes: Int64 { segments.map(\.peakBytes).max() ?? 0 }
        /// Time actually covered by sampling — the sum of the segments, never end-minus-start.
        public var coveredDuration: TimeInterval { segments.reduce(0) { $0 + $1.duration } }

        public init(segments: [SpikeFootprintSegment]) {
            self.segments = segments
        }

        /// Rebuild the segments from a durable log. Consecutive samples belong to the same segment
        /// only when the session id matches and the sequence advances by one.
        public static func from(samples: [SpikeFootprintSample]) -> SpikeFootprintCoverage {
            var segments: [SpikeFootprintSegment] = []
            var current: SpikeFootprintSegment?
            var previous: SpikeFootprintSample?

            for sample in samples {
                let continues =
                    previous.map { $0.sessionID == sample.sessionID && sample.sequence == $0.sequence + 1 }
                    ?? false
                if continues, var open = current {
                    open.endedAt = sample.at
                    open.sampleCount += 1
                    open.peakBytes = max(open.peakBytes, sample.physFootprintBytes)
                    current = open
                } else {
                    if let open = current { segments.append(open) }
                    current = SpikeFootprintSegment(
                        sessionID: sample.sessionID,
                        startedAt: sample.at,
                        endedAt: sample.at,
                        sampleCount: 1,
                        peakBytes: sample.physFootprintBytes
                    )
                }
                previous = sample
            }
            if let open = current { segments.append(open) }
            return SpikeFootprintCoverage(segments: segments)
        }
    }

    /// R11 — peak extension-process RSS at ≥ 1 Hz.
    ///
    /// **Sampled in-process.** The extension is the process under measurement, and a host-side
    /// sampler would be measuring the wrong task. The consequence is that the sampler dies with the
    /// `SIGKILL`, which is why every sample carries a session id and a sequence and why the
    /// coverage is reported as segments.
    public final class SpikeFootprintSampler: @unchecked Sendable {
        private let sessionID: String
        private let interval: TimeInterval
        private let sink: SpikeAppendOnlyLog
        private let read: @Sendable () -> Int64

        private let lock = NSLock()
        private var sequence = 0
        private var timerSource: DispatchSourceTimer?

        public init(
            sessionID: String = UUID().uuidString,
            interval: TimeInterval,
            sink: SpikeAppendOnlyLog,
            read: @escaping @Sendable () -> Int64 = { SpikeFootprintSampler.residentBytes() }
        ) {
            self.sessionID = sessionID
            self.interval = interval
            self.sink = sink
            self.read = read
        }

        /// Takes one sample and appends it durably. Public so a test can drive the sampler without
        /// a timer, and so the run driver can force a sample at a phase boundary.
        @discardableResult
        public func sampleNow(at now: Date = Date()) throws -> SpikeFootprintSample {
            lock.lock()
            let next = sequence
            sequence += 1
            lock.unlock()
            let sample = SpikeFootprintSample(
                at: now,
                physFootprintBytes: read(),
                sequence: next,
                sessionID: sessionID
            )
            try sink.append(sample)
            return sample
        }

        public func start() {
            let source = DispatchSource.makeTimerSource(
                queue: DispatchQueue(label: "app.scrim.pinspike.footprint")
            )
            source.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(50))
            source.setEventHandler { [weak self] in
                // A failed append is dropped rather than raised: the timer runs on the process
                // under measurement, and a sampler that can take that process down would be an
                // instrument that changes the thing. The gap shows up as a thin segment, which
                // AC13 already refuses.
                _ = try? self?.sampleNow()
            }
            source.resume()
            lock.withLock { timerSource = source }
        }

        public func stop() {
            let source = lock.withLock { () -> DispatchSourceTimer? in
                let existing = timerSource
                timerSource = nil
                return existing
            }
            source?.cancel()
        }

        /// Resident pages as the kernel counts them — the figure an OOM is decided on. Same
        /// instrument `MemoryCurveTests` uses, so the two measurements are comparable.
        public static func residentBytes() -> Int64 {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(
                MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
            )
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { return 0 }
            return Int64(info.phys_footprint)
        }
    }

#endif
