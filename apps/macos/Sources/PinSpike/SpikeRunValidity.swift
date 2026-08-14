#if SCRIM_PIN_SPIKE

    import Foundation

    /// Why a run's numbers cannot be believed. Distinct from "the arm did badly": an invalid run is
    /// a measurement failure and is excluded from the comparison, whereas a slow arm or a stalled
    /// arm is a finding.
    public enum SpikeInvalidity: Codable, Sendable, Equatable, CustomStringConvertible {
        /// The run cited a manifest other than the one it was measured against.
        case manifestDigestMismatch(planned: String, loaded: String)
        /// AC1 — the corpus itself is below the floors.
        case corpusBelowFloor(String)
        /// R5 — `evictItem` returned an error of any kind, `nonEvictableChildren` included. The
        /// header says the remaining items "may be either materialized or evicted, depending on the
        /// traversal order", so a partial evict is indistinguishable from a clean one by return
        /// value and the only safe reading is to refuse the run.
        case evictFailed(String)
        /// AC2 — the folder skeleton is short. This is the guard against the experiment's worst
        /// failure: a subtree the system has forgotten produces exactly the null gate-zero result
        /// Q1 predicts, for the wrong reason.
        case skeletonIncomplete(observedFolders: Int, expectedFolders: Int)
        /// AC2 — blobs were already materialized when the clock started.
        case startedWithMaterializedBlobs(Int)
        /// AC6 — the download spend is below *B* × 200. A run that finishes materially faster than
        /// the download floor did not materialize the tree.
        case quotaFloorNotMet(observedUnits: Int, requiredUnits: Int, blobCount: Int)
        /// AC13 — a sampling segment thinner than the run asked for.
        case footprintSamplingBelowRate(segmentIndex: Int, observed: Double, required: Double)
        /// No RSS evidence at all.
        case noFootprintSamples

        public var description: String {
            switch self {
            case .manifestDigestMismatch(let planned, let loaded):
                return "run plan cites manifest \(planned) but \(loaded) was loaded"
            case .corpusBelowFloor(let detail):
                return "corpus below AC1 floor: \(detail)"
            case .evictFailed(let message):
                return "reset evictItem failed: \(message)"
            case .skeletonIncomplete(let observed, let expected):
                return
                    "start state has \(observed) materialized folders, manifest records \(expected)"
            case .startedWithMaterializedBlobs(let count):
                return "start state has \(count) materialized blobs, expected 0"
            case .quotaFloorNotMet(let observed, let required, let blobs):
                return
                    "download spend \(observed) units is below the \(required)-unit floor for B=\(blobs)"
            case .footprintSamplingBelowRate(let index, let observed, let required):
                return
                    "footprint segment \(index) sampled at \(observed)/s, below the \(required)/s floor"
            case .noFootprintSamples:
                return "no footprint samples recorded"
            }
        }
    }

    public enum SpikeRunVerdict: Codable, Sendable, Equatable {
        /// The measurement cannot be believed. Excluded from R13's median and range.
        case invalid([SpikeInvalidity])
        /// A8 — the count stalled below *B* for a full stability window. A recorded outcome, not a
        /// completion run for R13 or AC4, and its quota spend is reported but not measured against
        /// AC6.
        case incomplete(observedBlobs: Int, expectedBlobs: Int)
        /// A8 — the count reached *B* and held it.
        case complete(wallClock: TimeInterval)
        /// Not settled yet.
        case running(observedBlobs: Int)

        public var isCompletionRun: Bool {
            if case .complete = self { return true }
            return false
        }
    }

    /// One acceptance criterion's outcome for one run. `passed == nil` means the criterion does not
    /// apply to this run — an arm that failed gate zero never reaches AC6, and reporting that as a
    /// failure would read as a shortfall rather than as the recorded outcome R13 and AC4 name.
    public struct SpikeCriterionOutcome: Codable, Sendable, Equatable {
        public var id: String
        public var passed: Bool?
        public var detail: String

        public init(id: String, passed: Bool?, detail: String) {
            self.id = id
            self.passed = passed
            self.detail = detail
        }
    }

    public struct SpikeRunAssessment: Codable, Sendable, Equatable {
        public var verdict: SpikeRunVerdict
        public var criteria: [SpikeCriterionOutcome]

        public func criterion(_ id: String) -> SpikeCriterionOutcome? {
            criteria.first { $0.id == id }
        }
    }

    /// Everything a verdict is computed from, gathered so the function has no ambient inputs.
    ///
    /// The three that decide validity come from three independent places, and that separation is
    /// the whole design: **`manifest` is the only source of *B***, parsed from a file recorded
    /// before the code under test existed; `completion` comes from the system's materialized set,
    /// host-side; `quota` comes from the HTTP layer. A run is valid only when all three agree.
    public struct SpikeRunObservations: Sendable {
        public var plan: SpikeRunPlan
        public var manifest: SpikeCorpusManifest
        public var startState: SpikeStartState
        /// When the arm's clock started — after the reset and the skeleton, never before.
        public var armStartedAt: Date
        public var completion: SpikeCompletion
        public var quota: SpikeQuotaTally
        public var footprint: SpikeFootprintCoverage
        public var duplicates: SpikeDuplicateReport
        /// Items counted skipped for being Workspace-native (R10). Separate from errored.
        public var workspaceNativeSkipped: Int
        public var errored: Int
        /// AC9 — the pin-set byte total, and the number of filesystem probes it took. A value here
        /// with a non-zero probe count is a failed criterion, not a passed one.
        public var pinSetByteTotal: Int64?
        public var pinSetFilesystemProbes: Int

        public init(
            plan: SpikeRunPlan,
            manifest: SpikeCorpusManifest,
            startState: SpikeStartState,
            armStartedAt: Date,
            completion: SpikeCompletion,
            quota: SpikeQuotaTally,
            footprint: SpikeFootprintCoverage,
            duplicates: SpikeDuplicateReport,
            workspaceNativeSkipped: Int = 0,
            errored: Int = 0,
            pinSetByteTotal: Int64? = nil,
            pinSetFilesystemProbes: Int = 0
        ) {
            self.plan = plan
            self.manifest = manifest
            self.startState = startState
            self.armStartedAt = armStartedAt
            self.completion = completion
            self.quota = quota
            self.footprint = footprint
            self.duplicates = duplicates
            self.workspaceNativeSkipped = workspaceNativeSkipped
            self.errored = errored
            self.pinSetByteTotal = pinSetByteTotal
            self.pinSetFilesystemProbes = pinSetFilesystemProbes
        }
    }

    /// The single place AC1–AC8 are decided.
    ///
    /// Written **before either arm** on purpose (plan, Order 1): a verdict function written after
    /// the arms is a verdict function written to fit them.
    public enum SpikeRunValidity {
        /// AC6's multiplier. Drive's published download cost, from `SYNTHESIS.md`.
        public static let downloadUnitsPerBlob = SpikeDriveOperation.download.quotaUnits

        public static func assess(_ observations: SpikeRunObservations) -> SpikeRunAssessment {
            let manifest = observations.manifest
            let plan = observations.plan
            // *B*, from the manifest and from nowhere else. There is no parameter on this function
            // through which a run could supply its own item count.
            let blobCount = manifest.blobCount

            var invalidities: [SpikeInvalidity] = []

            if !plan.manifestDigest.isEmpty, !manifest.sourceDigest.isEmpty,
                plan.manifestDigest != manifest.sourceDigest
            {
                invalidities.append(
                    .manifestDigestMismatch(
                        planned: plan.manifestDigest,
                        loaded: manifest.sourceDigest
                    )
                )
            }
            for failure in manifest.floorFailures() {
                invalidities.append(.corpusBelowFloor(failure.description))
            }
            if !observations.startState.evictSucceeded {
                invalidities.append(
                    .evictFailed(observations.startState.evictFailureDescription ?? "unspecified")
                )
            }
            if observations.startState.sample.folders != manifest.folderCount {
                invalidities.append(
                    .skeletonIncomplete(
                        observedFolders: observations.startState.sample.folders,
                        expectedFolders: manifest.folderCount
                    )
                )
            }
            if observations.startState.sample.blobs != 0 {
                invalidities.append(
                    .startedWithMaterializedBlobs(observations.startState.sample.blobs)
                )
            }
            invalidities.append(
                contentsOf: footprintInvalidities(
                    observations.footprint,
                    samplingInterval: plan.samplingInterval
                )
            )

            // AC6 applies to a completed run only. A8: an incomplete run's "quota spend is reported
            // but not measured against AC6" — measuring it there would report a partial
            // materialization as a fabricated result rather than as the stall it is.
            var wallClock: TimeInterval?
            var observedBlobs = 0
            switch observations.completion {
            case .complete(let endedAt, let blobs):
                observedBlobs = blobs
                wallClock = endedAt.timeIntervalSince(observations.armStartedAt)
                let required = blobCount * downloadUnitsPerBlob
                if observations.quota.downloadUnits < required {
                    invalidities.append(
                        .quotaFloorNotMet(
                            observedUnits: observations.quota.downloadUnits,
                            requiredUnits: required,
                            blobCount: blobCount
                        )
                    )
                }
            case .incomplete(_, let blobs):
                observedBlobs = blobs
            case .running(let blobs):
                observedBlobs = blobs
            }

            let verdict: SpikeRunVerdict
            if !invalidities.isEmpty {
                verdict = .invalid(invalidities)
            } else {
                switch observations.completion {
                case .complete:
                    verdict = .complete(wallClock: wallClock ?? 0)
                case .incomplete(_, let blobs):
                    verdict = .incomplete(observedBlobs: blobs, expectedBlobs: blobCount)
                case .running(let blobs):
                    verdict = .running(observedBlobs: blobs)
                }
            }

            return SpikeRunAssessment(
                verdict: verdict,
                criteria: criteria(
                    observations,
                    blobCount: blobCount,
                    observedBlobs: observedBlobs,
                    wallClock: wallClock
                )
            )
        }

        /// Whether the **witness** saw the tree fill, independent of whether the run is valid.
        ///
        /// AC5 and AC6 key off this rather than off the verdict: a run whose spend is below the
        /// floor is invalid *because AC6 failed*, and reporting AC6 as "not applicable" there would
        /// hide the reason the run was rejected behind the rejection itself.
        static func witnessSawCompletion(_ completion: SpikeCompletion) -> Bool {
            if case .complete = completion { return true }
            return false
        }

        static func footprintInvalidities(
            _ coverage: SpikeFootprintCoverage,
            samplingInterval: TimeInterval
        ) -> [SpikeInvalidity] {
            guard !coverage.segments.isEmpty else { return [.noFootprintSamples] }
            let required = samplingInterval > 0 ? 1.0 / samplingInterval : 1.0
            var failures: [SpikeInvalidity] = []
            for (index, segment) in coverage.segments.enumerated() {
                // A segment of one sample has no rate. It is not evidence of thin sampling; it is a
                // segment the kill cut short, and the discontinuity is already recorded.
                guard let rate = segment.samplesPerSecond else { continue }
                // A small tolerance: `DispatchSourceTimer` leeway means an exactly-1 Hz timer lands
                // a hair under 1.0 over a long run, and failing a valid measurement on scheduler
                // jitter would be a gate that fires on the instrument rather than on the thing.
                if rate < required * 0.95 {
                    failures.append(
                        .footprintSamplingBelowRate(
                            segmentIndex: index,
                            observed: rate,
                            required: required
                        )
                    )
                }
            }
            return failures
        }

        private static func criteria(
            _ observations: SpikeRunObservations,
            blobCount: Int,
            observedBlobs: Int,
            wallClock: TimeInterval?
        ) -> [SpikeCriterionOutcome] {
            var outcomes: [SpikeCriterionOutcome] = []
            let manifest = observations.manifest
            let witnessedCompletion = witnessSawCompletion(observations.completion)

            let floorFailures = manifest.floorFailures()
            outcomes.append(
                SpikeCriterionOutcome(
                    id: "AC1",
                    passed: floorFailures.isEmpty,
                    detail:
                        "manifest B=\(blobCount), folders=\(manifest.folderCount), maxDepth=\(manifest.maximumDepth)"
                )
            )

            let startClean =
                observations.startState.evictSucceeded
                && observations.startState.sample.folders == manifest.folderCount
                && observations.startState.sample.blobs == 0
            outcomes.append(
                SpikeCriterionOutcome(
                    id: "AC2",
                    passed: startClean,
                    detail:
                        "evict ok=\(observations.startState.evictSucceeded), folders \(observations.startState.sample.folders)/\(manifest.folderCount), blobs \(observations.startState.sample.blobs)"
                )
            )

            // AC5 — non-null on a completed run. On an incomplete or invalid one the figures are
            // reported but the criterion does not apply.
            if witnessedCompletion {
                let hasAll =
                    wallClock != nil && observations.footprint.peakBytes > 0
                    && !observations.footprint.segments.isEmpty
                outcomes.append(
                    SpikeCriterionOutcome(
                        id: "AC5",
                        passed: hasAll,
                        detail:
                            "wallClock=\(wallClock.map { String(format: "%.1fs", $0) } ?? "nil"), peakRSS=\(observations.footprint.peakBytes)B, 403=\(observations.quota.count403), 429=\(observations.quota.count429), units=\(observations.quota.totalUnits)"
                    )
                )
                let required = blobCount * downloadUnitsPerBlob
                outcomes.append(
                    SpikeCriterionOutcome(
                        id: "AC6",
                        passed: observations.quota.downloadUnits >= required,
                        detail:
                            "download \(observations.quota.downloadUnits) units against a \(required)-unit floor (B=\(blobCount) from the manifest)"
                    )
                )
            } else {
                outcomes.append(
                    SpikeCriterionOutcome(
                        id: "AC5",
                        passed: nil,
                        detail: "not a completion run"
                    )
                )
                outcomes.append(
                    SpikeCriterionOutcome(
                        id: "AC6",
                        passed: nil,
                        detail:
                            "not a completion run — spend reported (\(observations.quota.downloadUnits) download units), not measured against the floor (A8)"
                    )
                )
            }

            if observations.plan.performsKill {
                outcomes.append(
                    SpikeCriterionOutcome(
                        id: "AC7",
                        passed: observations.duplicates.count == 0,
                        detail:
                            "\(observations.duplicates.count) duplicate transfer(s), \(observations.duplicates.totalDuplicateBytes) bytes: \(observations.duplicates.duplicates.map(\.fileID).joined(separator: ", "))"
                    )
                )
                outcomes.append(
                    SpikeCriterionOutcome(
                        id: "AC8",
                        passed: observations.duplicates.regressedItems.isEmpty,
                        detail:
                            "\(observations.duplicates.regressedItems.count) item(s) regressed from terminal: \(observations.duplicates.regressedItems.joined(separator: ", "))"
                    )
                )
            } else {
                outcomes.append(
                    SpikeCriterionOutcome(id: "AC7", passed: nil, detail: "not the kill run")
                )
                outcomes.append(
                    SpikeCriterionOutcome(id: "AC8", passed: nil, detail: "not the kill run")
                )
            }

            outcomes.append(
                SpikeCriterionOutcome(
                    id: "AC9",
                    passed: observations.pinSetByteTotal != nil
                        && observations.pinSetFilesystemProbes == 0,
                    detail:
                        "pin-set bytes=\(observations.pinSetByteTotal.map(String.init) ?? "nil"), filesystem probes=\(observations.pinSetFilesystemProbes)"
                )
            )

            outcomes.append(
                SpikeCriterionOutcome(
                    id: "AC13",
                    passed: footprintInvalidities(
                        observations.footprint,
                        samplingInterval: observations.plan.samplingInterval
                    ).isEmpty,
                    detail:
                        "\(observations.footprint.segments.count) segment(s), \(observations.footprint.segments.map { "\($0.sampleCount) samples/\(String(format: "%.1f", $0.duration))s" }.joined(separator: " + "))"
                )
            )

            // Reported, never scored. Q3: rate limiting is normal operation and no criterion may
            // fail on one.
            outcomes.append(
                SpikeCriterionOutcome(
                    id: "R11-throttle",
                    passed: nil,
                    detail:
                        "403=\(observations.quota.count403), 429=\(observations.quota.count429); reasons: \(Set(observations.quota.throttleEvents.map(\.reason)).sorted().joined(separator: ", "))"
                )
            )
            outcomes.append(
                SpikeCriterionOutcome(
                    id: "R10-skipped",
                    passed: nil,
                    detail:
                        "\(observations.workspaceNativeSkipped) Workspace-native skipped, \(observations.errored) errored, \(observedBlobs)/\(blobCount) blobs materialized"
                )
            )

            return outcomes
        }
    }

#endif
