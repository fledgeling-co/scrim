#if SCRIM_PIN_SPIKE

    import Foundation

    /// A5/R18 — one run, as a machine-readable record committed to the repo.
    ///
    /// The point of committing these is that a re-run on a later macOS is *comparable* rather than
    /// anecdotal, which means the record has to carry everything that could make two numbers
    /// differ: the plan's parameters, the manifest digest, the OS build, and the fact that Drive
    /// reports no spend so the quota figure is a call count times a published table.
    public struct SpikeRunRecord: Codable, Sendable, Equatable {
        public static let schemaVersion = 1

        public var schemaVersion: Int
        public var runIdentifier: String
        public var recordedAt: Date
        public var plan: SpikeRunPlan
        /// Copied from the manifest at load. Two records are comparable only if these match.
        public var manifestDigest: String
        public var manifestBlobCount: Int
        public var manifestFolderCount: Int

        public var hostOSVersion: String
        public var hostModel: String

        public var startState: SpikeStartState
        public var armStartedAt: Date
        public var completion: SpikeCompletion
        /// R6/AC3/R20 — present on every Arm A record, nil on Arm B's.
        public var gateZero: SpikeGateZeroOutcome?

        public var quota: SpikeQuotaTally
        public var footprint: SpikeFootprintCoverage
        public var duplicates: SpikeDuplicateReport
        public var progressSignals: SpikeProgressSignals

        public var workspaceNativeSkipped: Int
        public var errored: Int
        public var pinSetByteTotal: Int64?
        public var pinSetFilesystemProbes: Int

        public var assessment: SpikeRunAssessment

        /// Stated on every record rather than in a README, because the caveat travels with the
        /// number or it does not travel.
        public var caveats: [String]

        public static let standingCaveats: [String] = [
            "Drive reports no quota spend. Every unit figure here is this harness's call count "
                + "multiplied by Drive's published per-method table; the call count is exact and "
                + "the price is inherited.",
            "Neither arm's wall clock includes discovery. The reset re-establishes a folder "
                + "skeleton before the clock starts (AC2), so both arms measure blob "
                + "materialization over a tree the system already knows — which understates Arm "
                + "B's real shipping cost, where discovery is its own pass.",
            "Corpus files are 4–64 KB (A2). The winner may reverse under large blobs where "
                + "transfer time dominates scheduling.",
            "One host, one macOS build. Nothing here generalises to another automatically.",
            "403 and 429 counts are metrics, never a pass/fail and never a reason to pick an arm "
                + "(Q3; DESIGN.md).",
            "Per-item isDownloading/isDownloaded transitions are not recorded: they are ignored on "
                + "a replicated extension, so an arm measured through them reports the same "
                + "non-signal whatever it did (R14).",
        ]

        public init(
            runIdentifier: String,
            recordedAt: Date = Date(),
            plan: SpikeRunPlan,
            manifest: SpikeCorpusManifest,
            hostOSVersion: String = SpikeRunRecord.currentOSVersion(),
            hostModel: String = SpikeRunRecord.currentModel(),
            startState: SpikeStartState,
            armStartedAt: Date,
            completion: SpikeCompletion,
            gateZero: SpikeGateZeroOutcome? = nil,
            quota: SpikeQuotaTally,
            footprint: SpikeFootprintCoverage,
            duplicates: SpikeDuplicateReport,
            progressSignals: SpikeProgressSignals,
            workspaceNativeSkipped: Int,
            errored: Int,
            pinSetByteTotal: Int64?,
            pinSetFilesystemProbes: Int,
            assessment: SpikeRunAssessment,
            extraCaveats: [String] = []
        ) {
            schemaVersion = Self.schemaVersion
            self.runIdentifier = runIdentifier
            self.recordedAt = recordedAt
            self.plan = plan
            manifestDigest = manifest.sourceDigest
            manifestBlobCount = manifest.blobCount
            manifestFolderCount = manifest.folderCount
            self.hostOSVersion = hostOSVersion
            self.hostModel = hostModel
            self.startState = startState
            self.armStartedAt = armStartedAt
            self.completion = completion
            self.gateZero = gateZero
            self.quota = quota
            self.footprint = footprint
            self.duplicates = duplicates
            self.progressSignals = progressSignals
            self.workspaceNativeSkipped = workspaceNativeSkipped
            self.errored = errored
            self.pinSetByteTotal = pinSetByteTotal
            self.pinSetFilesystemProbes = pinSetFilesystemProbes
            self.assessment = assessment
            caveats = Self.standingCaveats + extraCaveats
        }

        public static func currentOSVersion() -> String {
            ProcessInfo.processInfo.operatingSystemVersionString
        }

        public static func currentModel() -> String {
            var size = 0
            sysctlbyname("hw.model", nil, &size, nil, 0)
            guard size > 0 else { return "unknown" }
            var bytes = [CChar](repeating: 0, count: size)
            sysctlbyname("hw.model", &bytes, &size, nil, 0)
            return String(cString: bytes)
        }

        public func encoded() throws -> Data {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try encoder.encode(self)
        }

        public static func decode(_ data: Data) throws -> SpikeRunRecord {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(SpikeRunRecord.self, from: data)
        }
    }

    /// R13 — results as median and range, never a single figure.
    public struct SpikeArmSummary: Codable, Sendable, Equatable {
        public var arm: SpikeArm
        public var completionRuns: Int
        public var wallClockMedian: TimeInterval?
        public var wallClockRange: ClosedRange<TimeInterval>?
        public var peakRSSMedian: Int64?
        public var peakRSSRange: ClosedRange<Int64>?
        public var total403: Int
        public var total429: Int
        /// Set when the arm never reached the measurement phase. R13/AC4: that is a recorded
        /// outcome, not a shortfall, and it reads as one here.
        public var gateZeroFailure: String?

        public static func summarize(_ records: [SpikeRunRecord], arm: SpikeArm) -> SpikeArmSummary {
            let mine = records.filter { $0.plan.arm == arm }
            let completed = mine.filter { $0.assessment.verdict.isCompletionRun }

            var wallClocks: [TimeInterval] = []
            for record in completed {
                if case .complete(let seconds) = record.assessment.verdict {
                    wallClocks.append(seconds)
                }
            }
            let peaks = completed.map(\.footprint.peakBytes).sorted()
            let sortedClocks = wallClocks.sorted()

            let gateZeroFailure: String? = {
                guard arm == .declarative else { return nil }
                guard let outcome = mine.compactMap(\.gateZero).first else { return nil }
                guard !outcome.filled else { return nil }
                return
                    "gate zero: no materialized descendant appeared in \(Int(outcome.observationWindow))s "
                    + "(started at \(outcome.startingBlobCount) blobs, ended at \(outcome.finalBlobCount))"
            }()

            return SpikeArmSummary(
                arm: arm,
                completionRuns: completed.count,
                wallClockMedian: median(sortedClocks),
                wallClockRange: sortedClocks.first.flatMap { low in
                    sortedClocks.last.map { low...$0 }
                },
                peakRSSMedian: median(peaks),
                peakRSSRange: peaks.first.flatMap { low in peaks.last.map { low...$0 } },
                total403: mine.reduce(0) { $0 + $1.quota.count403 },
                total429: mine.reduce(0) { $0 + $1.quota.count429 },
                gateZeroFailure: gateZeroFailure
            )
        }

        /// Lower of the two middles on an even count — a deterministic choice rather than a mean,
        /// which would invent a figure no run produced.
        static func median<Value: Comparable>(_ sorted: [Value]) -> Value? {
            guard !sorted.isEmpty else { return nil }
            return sorted[(sorted.count - 1) / 2]
        }
    }

#endif
