#if SCRIM_PIN_SPIKE

    import Foundation

    /// One sample of the system's materialized set, reduced to the two counts a run is about.
    public struct SpikeMaterializationSample: Codable, Sendable, Equatable {
        public var at: Date
        /// Materialized folders under the pin root, scoped to the manifest's folder set.
        public var folders: Int
        /// Materialized blobs under the pin root, scoped to the manifest's blob set.
        public var blobs: Int

        public init(at: Date, folders: Int, blobs: Int) {
            self.at = at
            self.folders = folders
            self.blobs = blobs
        }
    }

    /// The start state a run asserts before it begins (AC2), read from the system's materialized set.
    public struct SpikeStartState: Codable, Sendable, Equatable {
        public var sample: SpikeMaterializationSample
        /// The manifest's folder count at the time of the assertion, carried so a record is
        /// readable without re-loading the manifest.
        public var expectedFolders: Int
        /// True only when `evictItem` returned no error of any kind.
        public var evictSucceeded: Bool
        public var evictFailureDescription: String?
        /// How long the two-phase reset took. Recorded separately and **not** part of either arm's
        /// wall clock — which is the cost AC2's refinement makes explicit rather than hiding.
        public var resetDuration: TimeInterval

        public init(
            sample: SpikeMaterializationSample,
            expectedFolders: Int,
            evictSucceeded: Bool,
            evictFailureDescription: String? = nil,
            resetDuration: TimeInterval
        ) {
            self.sample = sample
            self.expectedFolders = expectedFolders
            self.evictSucceeded = evictSucceeded
            self.evictFailureDescription = evictFailureDescription
            self.resetDuration = resetDuration
        }
    }

    /// A8 — what "complete" means, when it happened, and what an arm that stalls is called instead.
    public enum SpikeCompletion: Codable, Sendable, Equatable {
        /// The count reached *B* and held it across the stability window. `endedAt` is the
        /// timestamp of the **last observed increment**, not the end of the stability window: the
        /// window proves the value settled, it is not part of the work being timed.
        case complete(endedAt: Date, observedBlobs: Int)
        /// The count stalled below *B* for a full stability window. A recorded outcome, not a
        /// failed run — and not a completion run for R13 or AC4.
        case incomplete(stalledAt: Date, observedBlobs: Int)
        /// Still moving, or the window has not elapsed.
        case running(observedBlobs: Int)
    }

    /// The host-side witness. It defines "materialized" for this spike, and it is written before
    /// either arm on purpose — an arm built first would define the word from its own success.
    ///
    /// Membership is resolved against the **manifest**, never against Scrim's rows, so nothing the
    /// extension writes can move the count. `ingest` is a pure state transition over samples, which
    /// is what makes A8 assertable under `swift test` without a device: the device part is only
    /// where the identifier set comes from.
    public final class SpikeMaterializationWitness: @unchecked Sendable {
        private let blobScope: Set<String>
        private let folderScope: Set<String>
        private let targetBlobCount: Int
        private let stabilityWindow: TimeInterval

        private let lock = NSLock()
        private var samples: [SpikeMaterializationSample] = []
        private var peakBlobs = 0
        private var lastIncrementAt: Date?
        private var plateauSince: Date?

        public init(manifest: SpikeCorpusManifest, stabilityWindow: TimeInterval) {
            blobScope = manifest.blobIdentifiers
            folderScope = manifest.folderIdentifiers
            targetBlobCount = manifest.blobCount
            self.stabilityWindow = stabilityWindow
        }

        /// Every sample taken, in order. The R20 record wants the series, not just the verdict.
        public var series: [SpikeMaterializationSample] {
            lock.withLock { samples }
        }

        public var highWaterBlobCount: Int {
            lock.withLock { peakBlobs }
        }

        /// Reduce one raw observation to a scoped sample and fold it in.
        @discardableResult
        public func ingest(_ observation: SpikeMaterializedObservation) -> SpikeCompletion {
            let sample = SpikeMaterializationSample(
                at: observation.observedAt,
                folders: observation.identifiers.intersection(folderScope).count,
                blobs: observation.identifiers.intersection(blobScope).count
            )
            return ingest(sample)
        }

        @discardableResult
        public func ingest(_ sample: SpikeMaterializationSample) -> SpikeCompletion {
            lock.lock()
            defer { lock.unlock() }

            samples.append(sample)

            if sample.blobs > peakBlobs {
                peakBlobs = sample.blobs
                lastIncrementAt = sample.at
                plateauSince = sample.at
            } else if plateauSince == nil {
                plateauSince = sample.at
            }

            guard let plateauSince else { return .running(observedBlobs: peakBlobs) }
            let held = sample.at.timeIntervalSince(plateauSince)
            guard held >= stabilityWindow else { return .running(observedBlobs: peakBlobs) }

            if peakBlobs >= targetBlobCount {
                // `endedAt` is the last increment, never the end of the window.
                return .complete(
                    endedAt: lastIncrementAt ?? sample.at,
                    observedBlobs: peakBlobs
                )
            }
            return .incomplete(stalledAt: lastIncrementAt ?? sample.at, observedBlobs: peakBlobs)
        }

        /// The current verdict without folding a new sample in.
        public func completion(asOf now: Date) -> SpikeCompletion {
            lock.lock()
            defer { lock.unlock() }
            guard let plateauSince else { return .running(observedBlobs: peakBlobs) }
            guard now.timeIntervalSince(plateauSince) >= stabilityWindow else {
                return .running(observedBlobs: peakBlobs)
            }
            if peakBlobs >= targetBlobCount {
                return .complete(endedAt: lastIncrementAt ?? now, observedBlobs: peakBlobs)
            }
            return .incomplete(stalledAt: lastIncrementAt ?? now, observedBlobs: peakBlobs)
        }

        /// R6/AC3 — gate zero as a boolean plus the count over time.
        ///
        /// "Filled" is any increment in materialized blobs at all across the observation window.
        /// The bar is deliberately at *one blob*: the question is whether the system does this
        /// **ever**, not whether it does it quickly, and a threshold above one would turn a slow
        /// yes into a recorded no.
        public func gateZeroOutcome(observationWindow: TimeInterval) -> SpikeGateZeroOutcome {
            lock.lock()
            defer { lock.unlock() }
            let startingBlobs = samples.first?.blobs ?? 0
            return SpikeGateZeroOutcome(
                filled: peakBlobs > startingBlobs,
                observationWindow: observationWindow,
                startingBlobCount: startingBlobs,
                finalBlobCount: peakBlobs,
                series: samples
            )
        }
    }

    /// AC3 — recorded verbatim in the decision document, because a null result here is the most
    /// consequential finding this spike can produce (R20).
    public struct SpikeGateZeroOutcome: Codable, Sendable, Equatable {
        public var filled: Bool
        public var observationWindow: TimeInterval
        public var startingBlobCount: Int
        public var finalBlobCount: Int
        public var series: [SpikeMaterializationSample]

        public init(
            filled: Bool,
            observationWindow: TimeInterval,
            startingBlobCount: Int,
            finalBlobCount: Int,
            series: [SpikeMaterializationSample]
        ) {
            self.filled = filled
            self.observationWindow = observationWindow
            self.startingBlobCount = startingBlobCount
            self.finalBlobCount = finalBlobCount
            self.series = series
        }
    }

#endif
