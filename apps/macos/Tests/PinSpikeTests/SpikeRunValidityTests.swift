import Foundation
import XCTest

@testable import PinSpike

#if SCRIM_PIN_SPIKE

    /// What would let an **invalid** run report as valid.
    ///
    /// Every test here is a defect that produces a clean-looking number, which is the only kind
    /// worth guarding in a measurement spike: a run that crashes is obvious, and a run that reports
    /// 4.1 minutes over a tree it never touched is not.
    final class SpikeRunValidityTests: XCTestCase {

        // MARK: - The self-computed floor (AC6)

        /// The defect an out-of-family review found: AC6 gating on a figure the run computed from
        /// its own item count. There is no parameter on `assess` through which a run can supply *B*
        /// — it comes from `SpikeCorpusManifest`, which is constructible only by decoding the
        /// committed file — so this test drives the closest thing available: a run that
        /// materialized 50 blobs and spent 50 × 200 units against a manifest of 10,000.
        func testARunThatSpentFiftyBlobsWorthOfUnitsAgainstATenThousandBlobManifestIsInvalid() throws
        {
            let manifest = try ManifestFixture.clearingFloors()
            var quota = SpikeQuotaTally()
            quota.callsByOperation = ["download": 50]

            let assessment = SpikeRunValidity.assess(
                SpikeRunObservations(
                    plan: SpikeRunPlan(arm: .imperative, runIndex: 1, manifestDigest: ""),
                    manifest: manifest,
                    startState: startState(
                        folders: manifest.folderCount,
                        blobs: 0,
                        expectedFolders: manifest.folderCount
                    ),
                    armStartedAt: Date(timeIntervalSince1970: 1_000),
                    // The witness says the tree is full even though the spend says it cannot be —
                    // the exact shape of a short-circuited run reporting fast.
                    completion: .complete(
                        endedAt: Date(timeIntervalSince1970: 1_060),
                        observedBlobs: manifest.blobCount
                    ),
                    quota: quota,
                    footprint: denseFootprint(),
                    duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: [])
                )
            )

            guard case .invalid(let reasons) = assessment.verdict else {
                return XCTFail("expected invalid, got \(assessment.verdict)")
            }
            XCTAssertEqual(
                reasons,
                [
                    .quotaFloorNotMet(
                        observedUnits: 10_000,
                        requiredUnits: 2_000_000,
                        blobCount: 10_000
                    )
                ]
            )
            XCTAssertEqual(assessment.criterion("AC6")?.passed, false)
        }

        /// The positive control for the one above: the same run, with the spend the floor requires,
        /// is complete. Without this, the floor could be an assertion that fails on everything.
        func testAFullSpendOverAFullTreeIsComplete() throws {
            let manifest = try ManifestFixture.clearingFloors()
            var quota = SpikeQuotaTally()
            quota.callsByOperation = ["download": manifest.blobCount, "filesList": 40]

            let assessment = SpikeRunValidity.assess(
                SpikeRunObservations(
                    plan: SpikeRunPlan(arm: .imperative, runIndex: 1, manifestDigest: ""),
                    manifest: manifest,
                    startState: startState(
                        folders: manifest.folderCount,
                        blobs: 0,
                        expectedFolders: manifest.folderCount
                    ),
                    armStartedAt: Date(timeIntervalSince1970: 1_000),
                    completion: .complete(
                        endedAt: Date(timeIntervalSince1970: 1_600),
                        observedBlobs: manifest.blobCount
                    ),
                    quota: quota,
                    footprint: denseFootprint(),
                    duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: []),
                    pinSetByteTotal: manifest.totalBlobBytes
                )
            )

            XCTAssertEqual(assessment.verdict, .complete(wallClock: 600))
            XCTAssertEqual(assessment.criterion("AC6")?.passed, true)
            XCTAssertEqual(assessment.criterion("AC5")?.passed, true)
        }

        /// A manifest cannot be minted from a run's own tally, so the closest a run can get to
        /// forging *B* is citing a different manifest. That is caught by the digest.
        func testARunCitingADifferentManifestIsInvalid() throws {
            let manifest = try ManifestFixture.clearingFloors()
            var quota = SpikeQuotaTally()
            quota.callsByOperation = ["download": manifest.blobCount]

            let assessment = SpikeRunValidity.assess(
                SpikeRunObservations(
                    plan: SpikeRunPlan(
                        arm: .imperative,
                        runIndex: 1,
                        manifestDigest: "a-different-corpus"
                    ),
                    manifest: manifest,
                    startState: startState(
                        folders: manifest.folderCount,
                        blobs: 0,
                        expectedFolders: manifest.folderCount
                    ),
                    armStartedAt: Date(timeIntervalSince1970: 1_000),
                    completion: .complete(
                        endedAt: Date(timeIntervalSince1970: 1_600),
                        observedBlobs: manifest.blobCount
                    ),
                    quota: quota,
                    footprint: denseFootprint(),
                    duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: [])
                )
            )

            guard case .invalid(let reasons) = assessment.verdict else {
                return XCTFail("expected invalid, got \(assessment.verdict)")
            }
            XCTAssertEqual(
                reasons.first,
                .manifestDigestMismatch(
                    planned: "a-different-corpus",
                    loaded: manifest.sourceDigest
                )
            )
        }

        // MARK: - A forgotten subtree read as a null gate zero (AC2)

        /// The experiment's worst failure: `evictItem` on the root makes every directory dataless,
        /// the system "may drop items whose parent isn't materialized", and Arm A then reports the
        /// null result Q1 predicts because there was nothing to fill. A run that starts from a
        /// zero-folder witness must refuse to start rather than proceed to a 30-minute null.
        func testAWitnessReportingNoMaterializedFoldersRefusesToStart() throws {
            let manifest = try ManifestFixture.clearingFloors()
            let state = startState(
                folders: 0,
                blobs: 0,
                expectedFolders: manifest.folderCount
            )

            XCTAssertFalse(SpikeReset.mayStart(state, manifest: manifest))

            let assessment = SpikeRunValidity.assess(
                SpikeRunObservations(
                    plan: SpikeRunPlan(arm: .declarative, runIndex: 1, manifestDigest: ""),
                    manifest: manifest,
                    startState: state,
                    armStartedAt: Date(timeIntervalSince1970: 1_000),
                    completion: .incomplete(
                        stalledAt: Date(timeIntervalSince1970: 2_800),
                        observedBlobs: 0
                    ),
                    quota: SpikeQuotaTally(),
                    footprint: denseFootprint(),
                    duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: [])
                )
            )

            guard case .invalid(let reasons) = assessment.verdict else {
                return XCTFail("expected invalid, got \(assessment.verdict)")
            }
            XCTAssertTrue(
                reasons.contains(
                    .skeletonIncomplete(observedFolders: 0, expectedFolders: manifest.folderCount)
                )
            )
            XCTAssertEqual(assessment.criterion("AC2")?.passed, false)
        }

        /// A short skeleton — not zero, just short — is the same defect wearing a plausible number,
        /// and is refused the same way.
        func testAShortSkeletonRefusesToStart() throws {
            let manifest = try ManifestFixture.clearingFloors()
            let state = startState(
                folders: manifest.folderCount - 1,
                blobs: 0,
                expectedFolders: manifest.folderCount
            )
            XCTAssertFalse(SpikeReset.mayStart(state, manifest: manifest))
        }

        /// The positive control: a full skeleton with no materialized blobs *does* start.
        func testAFullSkeletonWithNoMaterializedBlobsStarts() throws {
            let manifest = try ManifestFixture.clearingFloors()
            let state = startState(
                folders: manifest.folderCount,
                blobs: 0,
                expectedFolders: manifest.folderCount
            )
            XCTAssertTrue(SpikeReset.mayStart(state, manifest: manifest))
        }

        /// AC2's other half — blobs already on disk when the clock starts.
        func testAStartStateWithMaterializedBlobsIsInvalid() throws {
            let manifest = try ManifestFixture.clearingFloors()
            let assessment = SpikeRunValidity.assess(
                SpikeRunObservations(
                    plan: SpikeRunPlan(arm: .imperative, runIndex: 1, manifestDigest: ""),
                    manifest: manifest,
                    startState: startState(
                        folders: manifest.folderCount,
                        blobs: 3_000,
                        expectedFolders: manifest.folderCount
                    ),
                    armStartedAt: Date(timeIntervalSince1970: 1_000),
                    completion: .complete(
                        endedAt: Date(timeIntervalSince1970: 1_100),
                        observedBlobs: manifest.blobCount
                    ),
                    quota: SpikeQuotaTally(callsByOperation: ["download": manifest.blobCount]),
                    footprint: denseFootprint(),
                    duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: [])
                )
            )
            guard case .invalid(let reasons) = assessment.verdict else {
                return XCTFail("expected invalid, got \(assessment.verdict)")
            }
            XCTAssertTrue(reasons.contains(.startedWithMaterializedBlobs(3_000)))
        }

        // MARK: - A store-witnessed reset

        /// The review's AC2 defect, written as a test. The verdict never reads `SpikeStore` for
        /// materialization: a run whose **store** claims everything materialized and whose
        /// **system witness** claims nothing is incomplete, at the witness's number.
        func testTheVerdictFollowsTheSystemWitnessRatherThanTheStore() throws {
            let manifest = try ManifestFixture.clearingFloors()
            let store = try SpikeStore(
                url: TempDirectory.make(self).appendingPathComponent("spike.sqlite")
            )
            // The store says the whole tree is done.
            for blob in manifest.blobIdentifiers {
                try store.upsert(
                    SpikeItemRecord(
                        identifier: blob,
                        isFolder: false,
                        byteSize: 4_096,
                        state: .materialized
                    )
                )
            }
            XCTAssertEqual(try store.count(state: .materialized), manifest.blobCount)

            // The system says nothing is.
            let assessment = SpikeRunValidity.assess(
                SpikeRunObservations(
                    plan: SpikeRunPlan(arm: .declarative, runIndex: 1, manifestDigest: ""),
                    manifest: manifest,
                    startState: startState(
                        folders: manifest.folderCount,
                        blobs: 0,
                        expectedFolders: manifest.folderCount
                    ),
                    armStartedAt: Date(timeIntervalSince1970: 1_000),
                    completion: .incomplete(
                        stalledAt: Date(timeIntervalSince1970: 2_800),
                        observedBlobs: 0
                    ),
                    quota: SpikeQuotaTally(),
                    footprint: denseFootprint(),
                    duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: [])
                )
            )
            XCTAssertEqual(
                assessment.verdict,
                .incomplete(observedBlobs: 0, expectedBlobs: manifest.blobCount)
            )
            // And the spend is reported but not scored (A8) — scoring it would report a stall as a
            // fabricated result.
            XCTAssertNil(assessment.criterion("AC6")?.passed)
        }

        // MARK: - A partially-evicted reset passing as clean (R5)

        func testAnyEvictErrorAbortsTheRun() throws {
            let manifest = try ManifestFixture.clearingFloors()
            let assessment = SpikeRunValidity.assess(
                SpikeRunObservations(
                    plan: SpikeRunPlan(arm: .imperative, runIndex: 1, manifestDigest: ""),
                    manifest: manifest,
                    startState: startState(
                        folders: manifest.folderCount,
                        blobs: 0,
                        evictSucceeded: false,
                        failure: "NSFileProviderErrorDomain -2006: nonEvictableChildren",
                        expectedFolders: manifest.folderCount
                    ),
                    armStartedAt: Date(timeIntervalSince1970: 1_000),
                    completion: .complete(
                        endedAt: Date(timeIntervalSince1970: 1_600),
                        observedBlobs: manifest.blobCount
                    ),
                    quota: SpikeQuotaTally(callsByOperation: ["download": manifest.blobCount]),
                    footprint: denseFootprint(),
                    duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: [])
                )
            )
            guard case .invalid(let reasons) = assessment.verdict else {
                return XCTFail("expected invalid, got \(assessment.verdict)")
            }
            XCTAssertTrue(
                reasons.contains(
                    .evictFailed("NSFileProviderErrorDomain -2006: nonEvictableChildren")
                )
            )
        }

        /// Driven through the reset itself rather than through a hand-built start state: a failing
        /// `evictItem` produces a state that cannot start, and the blockers survive into the record.
        func testTheResetCarriesNonEvictableChildrenIntoTheStartState() async throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            let evicter = StubEvicter(
                error: SpikeEvictionFailure(
                    code: -2006,
                    domain: "NSFileProviderErrorDomain",
                    message: "non-evictable children",
                    nonEvictableChildren: ["blob-3", "blob-7"]
                )
            )
            let requester = RecordingDownloadRequester()
            let witness = StubMaterializedSet(identifiers: [])
            let reset = SpikeReset(
                manifest: manifest,
                evicter: evicter,
                downloadRequester: requester,
                witness: witness,
                ledger: SpikeQuotaLedger()
            )

            let state = await reset.perform(policyCleared: true)
            XCTAssertFalse(state.evictSucceeded)
            XCTAssertTrue(state.evictFailureDescription?.contains("blob-3, blob-7") == true)
            XCTAssertFalse(SpikeReset.mayStart(state, manifest: manifest))
            // The skeleton phase must not run after a failed evict: requesting downloads over a
            // half-evicted tree would materialize folders and make the start state *look* right.
            XCTAssertTrue(requester.requested.isEmpty)
        }

        /// The positive control: a clean evict proceeds, the skeleton is requested once per folder,
        /// and the run may start.
        func testACleanEvictProducesAStartableState() async throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            let requester = RecordingDownloadRequester()
            let witness = StubMaterializedSet(identifiers: manifest.folderIdentifiers)
            let ledger = SpikeQuotaLedger()
            let reset = SpikeReset(
                manifest: manifest,
                evicter: StubEvicter(),
                downloadRequester: requester,
                witness: witness,
                ledger: ledger
            )

            let state = await reset.perform(policyCleared: true)
            XCTAssertTrue(state.evictSucceeded)
            XCTAssertEqual(Set(requester.requested), manifest.folderIdentifiers)
            XCTAssertEqual(state.sample.folders, manifest.folderCount)
            XCTAssertEqual(state.sample.blobs, 0)
            XCTAssertTrue(SpikeReset.mayStart(state, manifest: manifest))
            // The skeleton prices as an enumeration, not a download — folding it into the download
            // tally would let a run clear AC6's floor by listing.
            XCTAssertEqual(ledger.tally().calls(.filesList), manifest.folderCount)
            XCTAssertEqual(ledger.tally().downloadUnits, 0)
        }

        /// Ordering, as a property rather than as a comment: evicting an eagerly-pinned root fails
        /// `nonEvictableChildren`, so a reset that was not told the policy was cleared refuses
        /// before touching anything.
        func testAResetRefusesWhenThePolicyWasNotClearedFirst() async throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            let evicter = StubEvicter()
            let reset = SpikeReset(
                manifest: manifest,
                evicter: evicter,
                downloadRequester: RecordingDownloadRequester(),
                witness: StubMaterializedSet(identifiers: manifest.folderIdentifiers),
                ledger: SpikeQuotaLedger()
            )
            let state = await reset.perform(policyCleared: false)
            XCTAssertFalse(state.evictSucceeded)
            XCTAssertTrue(evicter.evicted.isEmpty)
        }

        /// A witness that cannot be read is not a clean tree. Without this, an unreachable
        /// materialized set reads as "zero materialized blobs", which is half of a valid start.
        func testAFailingWitnessIsNotACleanStartState() async throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            let witness = StubMaterializedSet(identifiers: manifest.folderIdentifiers)
            witness.error = SpikeDownloadRequestError.rejected("no manager")
            let reset = SpikeReset(
                manifest: manifest,
                evicter: StubEvicter(),
                downloadRequester: RecordingDownloadRequester(),
                witness: witness,
                ledger: SpikeQuotaLedger()
            )
            let state = await reset.perform(policyCleared: true)
            XCTAssertFalse(SpikeReset.mayStart(state, manifest: manifest))
        }

        // MARK: - Corpus floors (AC1)

        func testAManifestBelowTheBlobFloorIsInvalid() throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 40, depth: 8)
            XCTAssertEqual(
                manifest.floorFailures(),
                [.blobCountBelowFloor(observed: 40, floor: 10_000)]
            )
        }

        func testAManifestBelowTheDepthFloorIsInvalid() throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 10_000, depth: 3)
            XCTAssertEqual(
                manifest.floorFailures(),
                [.depthBelowFloor(observed: 4, floor: 8)]
            )
        }

        /// A manifest whose recorded depth disagrees with its own parent map does not decode at
        /// all. A hand-edited `maximumDepth` is the cheapest way to fake AC1.
        func testAManifestWithAFakedDepthDoesNotDecode() {
            var spec = ManifestFixture.Spec()
            spec.folders = ["a", "b"]
            spec.blobs = ["x"]
            spec.byteSizes = ["x": 10]
            spec.parents = ["a": "root", "b": "a", "x": "b"]
            spec.maximumDepth = 99  // the parent map yields 3
            XCTAssertThrowsError(try ManifestFixture.make(spec)) { error in
                XCTAssertEqual(
                    error as? SpikeCorpusManifest.ManifestError,
                    .depthDisagreesWithParents(recorded: 99, derived: 3)
                )
            }
        }

        /// R10 — a Workspace-native row counted in *B* would put an unmaterializable file behind
        /// AC6's floor, and every completed run would then read as invalid.
        func testAWorkspaceNativeRowCountedInBDoesNotDecode() {
            var spec = ManifestFixture.Spec()
            spec.folders = ["a"]
            spec.blobs = ["doc-1"]
            spec.workspaceNative = ["doc-1"]
            spec.byteSizes = ["doc-1": 0]
            spec.parents = ["a": "root", "doc-1": "a"]
            spec.maximumDepth = 2
            XCTAssertThrowsError(try ManifestFixture.make(spec)) { error in
                XCTAssertEqual(
                    error as? SpikeCorpusManifest.ManifestError,
                    .workspaceNativeCountedAsBlob(["doc-1"])
                )
            }
        }

        // MARK: - AC13's sampling floor

        /// A back-filled series. Coverage is reported as segments and never interpolated, so a
        /// sampler that smoothed the `SIGKILL` gap into one series would report a peak that was
        /// never measured.
        func testAKillRunReportsTwoSegmentsRatherThanOneInterpolatedSeries() {
            let start = Date(timeIntervalSince1970: 1_000)
            var samples = (0..<20).map {
                SpikeFootprintSample(
                    at: start.addingTimeInterval(Double($0)),
                    physFootprintBytes: 5_000_000,
                    sequence: $0,
                    sessionID: "before-kill"
                )
            }
            // The relaunched process: a new session id and a sequence that restarts at zero.
            samples += (0..<20).map {
                SpikeFootprintSample(
                    at: start.addingTimeInterval(Double(60 + $0)),
                    physFootprintBytes: 9_000_000,
                    sequence: $0,
                    sessionID: "after-kill"
                )
            }
            let coverage = SpikeFootprintCoverage.from(samples: samples)

            XCTAssertEqual(coverage.segments.count, 2)
            XCTAssertTrue(coverage.hasDiscontinuity)
            XCTAssertEqual(coverage.peakBytes, 9_000_000)
            // 38 s of measured coverage over a 79 s span — the gap stays a gap.
            XCTAssertEqual(coverage.coveredDuration, 38, accuracy: 0.001)
            XCTAssertLessThan(
                coverage.coveredDuration,
                samples.last!.at.timeIntervalSince(samples.first!.at)
            )
            // Each segment clears 1 Hz on its own, so the discontinuity does not read as thin
            // sampling.
            XCTAssertTrue(
                SpikeRunValidity.footprintInvalidities(coverage, samplingInterval: 1.0).isEmpty
            )
        }

        func testASegmentSampledBelowOneHertzIsInvalid() {
            let start = Date(timeIntervalSince1970: 1_000)
            let samples = (0..<10).map {
                SpikeFootprintSample(
                    at: start.addingTimeInterval(Double($0) * 5),
                    physFootprintBytes: 1_000,
                    sequence: $0,
                    sessionID: "thin"
                )
            }
            let failures = SpikeRunValidity.footprintInvalidities(
                SpikeFootprintCoverage.from(samples: samples),
                samplingInterval: 1.0
            )
            XCTAssertEqual(failures.count, 1)
            guard case .footprintSamplingBelowRate(_, let observed, let required) = failures[0]
            else { return XCTFail("expected a rate failure") }
            XCTAssertEqual(observed, 0.2, accuracy: 0.001)
            XCTAssertEqual(required, 1.0, accuracy: 0.001)
        }

        func testNoFootprintSamplesIsInvalid() {
            XCTAssertEqual(
                SpikeRunValidity.footprintInvalidities(
                    SpikeFootprintCoverage(segments: []),
                    samplingInterval: 1.0
                ),
                [.noFootprintSamples]
            )
        }

        // MARK: - 403/429 never decides anything (Q3)

        /// Rate limiting is normal operation. A run drowning in throttles, with everything else
        /// clean, is still complete — and the counts are reported.
        func testThrottlingIsRecordedAndNeverFailsARun() throws {
            let manifest = try ManifestFixture.clearingFloors()
            let ledger = SpikeQuotaLedger()
            ledger.record(.download, count: manifest.blobCount)
            for _ in 0..<250 {
                ledger.recordThrottle(
                    status: 429,
                    reason: "userRateLimitExceeded",
                    operation: .download
                )
            }
            for _ in 0..<40 {
                ledger.recordThrottle(
                    status: 403,
                    reason: "rateLimitExceeded",
                    operation: .filesList
                )
            }

            let assessment = SpikeRunValidity.assess(
                SpikeRunObservations(
                    plan: SpikeRunPlan(arm: .imperative, runIndex: 1, manifestDigest: ""),
                    manifest: manifest,
                    startState: startState(
                        folders: manifest.folderCount,
                        blobs: 0,
                        expectedFolders: manifest.folderCount
                    ),
                    armStartedAt: Date(timeIntervalSince1970: 1_000),
                    completion: .complete(
                        endedAt: Date(timeIntervalSince1970: 4_000),
                        observedBlobs: manifest.blobCount
                    ),
                    quota: ledger.tally(),
                    footprint: denseFootprint(),
                    duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: []),
                    pinSetByteTotal: 1
                )
            )

            XCTAssertEqual(assessment.verdict, .complete(wallClock: 3_000))
            let throttle = assessment.criterion("R11-throttle")
            XCTAssertNil(throttle?.passed, "a throttle count must never be scored")
            XCTAssertTrue(throttle?.detail.contains("429=250") == true)
            XCTAssertTrue(throttle?.detail.contains("403=40") == true)
            XCTAssertTrue(throttle?.detail.contains("userRateLimitExceeded") == true)
        }

        // MARK: - AC4/R13's recorded outcome

        /// An arm that failed gate zero produces no completion runs, and that reads as a recorded
        /// outcome rather than as a shortfall.
        func testAGateZeroFailureSummarisesAsARecordedOutcome() throws {
            let manifest = try ManifestFixture.clearingFloors()
            let plan = SpikeRunPlan(arm: .declarative, runIndex: 1, manifestDigest: "")
            let observations = SpikeRunObservations(
                plan: plan,
                manifest: manifest,
                startState: startState(
                    folders: manifest.folderCount,
                    blobs: 0,
                    expectedFolders: manifest.folderCount
                ),
                armStartedAt: Date(timeIntervalSince1970: 1_000),
                completion: .incomplete(
                    stalledAt: Date(timeIntervalSince1970: 1_000),
                    observedBlobs: 0
                ),
                quota: SpikeQuotaTally(),
                footprint: denseFootprint(),
                duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: [])
            )
            let record = SpikeRunRecord(
                runIdentifier: plan.runIdentifier,
                plan: plan,
                manifest: manifest,
                startState: observations.startState,
                armStartedAt: observations.armStartedAt,
                completion: observations.completion,
                gateZero: SpikeGateZeroOutcome(
                    filled: false,
                    observationWindow: 1_800,
                    startingBlobCount: 0,
                    finalBlobCount: 0,
                    series: []
                ),
                quota: observations.quota,
                footprint: observations.footprint,
                duplicates: observations.duplicates,
                progressSignals: SpikeProgressSignals(
                    arm: .declarative,
                    globalProgressAdvances: .deviceMeasured,
                    perRootCompletionFraction: .no("domain-wide"),
                    preflightByteTotal: .yes("SUM"),
                    perItemDownloadTransitions: .notRecorded("ignored on a replicated extension")
                ),
                workspaceNativeSkipped: 0,
                errored: 0,
                pinSetByteTotal: 0,
                pinSetFilesystemProbes: 0,
                assessment: SpikeRunValidity.assess(observations)
            )

            let summary = SpikeArmSummary.summarize([record], arm: .declarative)
            XCTAssertEqual(summary.completionRuns, 0)
            XCTAssertNil(summary.wallClockMedian)
            XCTAssertNotNil(summary.gateZeroFailure)
            XCTAssertTrue(summary.gateZeroFailure?.contains("1800s") == true)
        }

        /// R13 — median and range, never a single figure, and never a mean that no run produced.
        func testSummariesReportMedianAndRange() {
            XCTAssertEqual(SpikeArmSummary.median([1.0, 2.0, 3.0]), 2.0)
            XCTAssertEqual(SpikeArmSummary.median([1.0, 2.0, 3.0, 4.0]), 2.0)
            XCTAssertNil(SpikeArmSummary.median([Double]()))
        }

        /// Every caveat travels on every record. A number without them is a number that will be
        /// read as generalisable, which none of these are.
        func testEveryRecordCarriesTheStandingCaveats() throws {
            let manifest = try ManifestFixture.clearingFloors(blobs: 12, depth: 8)
            let plan = SpikeRunPlan(arm: .imperative, runIndex: 1, manifestDigest: "")
            let observations = SpikeRunObservations(
                plan: plan,
                manifest: manifest,
                startState: startState(
                    folders: manifest.folderCount,
                    blobs: 0,
                    expectedFolders: manifest.folderCount
                ),
                armStartedAt: Date(),
                completion: .running(observedBlobs: 3),
                quota: SpikeQuotaTally(),
                footprint: denseFootprint(),
                duplicates: SpikeDuplicateReport(duplicates: [], regressedItems: [])
            )
            let record = SpikeRunRecord(
                runIdentifier: plan.runIdentifier,
                plan: plan,
                manifest: manifest,
                startState: observations.startState,
                armStartedAt: observations.armStartedAt,
                completion: observations.completion,
                quota: observations.quota,
                footprint: observations.footprint,
                duplicates: observations.duplicates,
                progressSignals: SpikeProgressSignals(
                    arm: .imperative,
                    globalProgressAdvances: .deviceMeasured,
                    perRootCompletionFraction: .yes("store counters"),
                    preflightByteTotal: .yes("SUM"),
                    perItemDownloadTransitions: .notRecorded("ignored on a replicated extension")
                ),
                workspaceNativeSkipped: 0,
                errored: 0,
                pinSetByteTotal: 0,
                pinSetFilesystemProbes: 0,
                assessment: SpikeRunValidity.assess(observations)
            )
            XCTAssertTrue(record.caveats.contains { $0.contains("Drive reports no quota spend") })
            XCTAssertTrue(record.caveats.contains { $0.contains("wall clock includes discovery") })
            XCTAssertTrue(
                record.caveats.contains { $0.contains("isDownloading/isDownloaded") }
            )
            // Round-trips, so a committed record is re-readable on a later macOS (R18).
            let decoded = try SpikeRunRecord.decode(try record.encoded())
            XCTAssertEqual(decoded.runIdentifier, record.runIdentifier)
            XCTAssertEqual(decoded.plan, record.plan)
        }
    }

#endif
