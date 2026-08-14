#if SCRIM_PIN_SPIKE

    import Foundation

    /// Which implementation of "Keep Offline" a run is measuring.
    ///
    /// Two cases and no third. `NSFileProviderNamespacePolicy.materializeEagerly` does not exist in
    /// the shipping SDK (`SYNTHESIS.md` disagreement 2), which is what forces the comparison to
    /// exactly these.
    public enum SpikeArm: String, Codable, Sendable, CaseIterable {
        /// Mark the pin root `.downloadEagerlyAndKeepDownloaded`, leave descendants `.inherited`,
        /// own no recursion, issue no request.
        case declarative = "A"
        /// Two separately bounded durable queues issuing `requestDownloadForItem` per blob.
        case imperative = "B"
    }

    /// The run as data, not as constants at call sites.
    ///
    /// Every parameter that could change a number lives here and is copied into the record that
    /// reports it. A run record two macOS versions from now has to be able to say what produced it;
    /// a constant compiled into a call site cannot.
    public struct SpikeRunPlan: Codable, Sendable, Equatable {
        public var arm: SpikeArm
        /// 1-based within the arm. R13 wants three completed runs per arm, reported as median and
        /// range.
        public var runIndex: Int
        /// The digest of the manifest this run is measured against (`SpikeCorpusManifest`).
        public var manifestDigest: String

        // MARK: - A3

        /// Gate zero's observation window. 30 minutes, host awake, on AC power, Finder window for
        /// the pinned root closed.
        public var gateZeroObservationWindow: TimeInterval

        // MARK: - A4 — Arm B's caps

        /// `openai-gpt56.md`'s stated starting points, labelled `CONFIDENCE:LOW` there. Run
        /// parameters, not product defaults, and not tuned mid-comparison (Out of scope).
        public var concurrentFolderEnumerations: Int
        public var concurrentBlobDownloads: Int
        public var residentQueuedRecordCap: Int

        // MARK: - A8

        /// How long the materialized count must hold at *B* before a run is called complete.
        public var stabilityWindow: TimeInterval
        /// Footprint and witness sampling interval. AC13 wants ≥ 1 sample/second.
        public var samplingInterval: TimeInterval

        // MARK: - R12

        /// Whether this run performs the `SIGKILL`. One run per arm that reaches the measurement
        /// phase does.
        public var performsKill: Bool
        /// Completion fraction at which to kill, within the 40–60% R12 names.
        public var killAtCompletionFraction: Double

        public init(
            arm: SpikeArm,
            runIndex: Int,
            manifestDigest: String,
            gateZeroObservationWindow: TimeInterval = 30 * 60,
            concurrentFolderEnumerations: Int = 2,
            concurrentBlobDownloads: Int = 4,
            residentQueuedRecordCap: Int = 500,
            stabilityWindow: TimeInterval = 10 * 60,
            samplingInterval: TimeInterval = 1.0,
            performsKill: Bool = false,
            killAtCompletionFraction: Double = 0.5
        ) {
            self.arm = arm
            self.runIndex = runIndex
            self.manifestDigest = manifestDigest
            self.gateZeroObservationWindow = gateZeroObservationWindow
            self.concurrentFolderEnumerations = concurrentFolderEnumerations
            self.concurrentBlobDownloads = concurrentBlobDownloads
            self.residentQueuedRecordCap = residentQueuedRecordCap
            self.stabilityWindow = stabilityWindow
            self.samplingInterval = samplingInterval
            self.performsKill = performsKill
            self.killAtCompletionFraction = killAtCompletionFraction
        }

        /// A run identifier that is stable across a re-read of the record.
        public var runIdentifier: String { "SCR-0015-arm\(arm.rawValue)-run\(runIndex)" }
    }

#endif
