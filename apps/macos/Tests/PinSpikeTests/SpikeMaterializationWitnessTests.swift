import Foundation
import XCTest

@testable import PinSpike

#if SCRIM_PIN_SPIKE

    /// A8's definitions, and R6's gate zero.
    ///
    /// These are the two places the spike decides what it saw, so they are driven as pure state
    /// machines over samples: the device part is only where the identifier set comes from.
    final class SpikeMaterializationWitnessTests: XCTestCase {
        private let epoch = Date(timeIntervalSince1970: 1_000)

        private func witness(
            blobs: Int,
            stability: TimeInterval = 600
        ) throws -> (SpikeMaterializationWitness, SpikeCorpusManifest) {
            let manifest = try ManifestFixture.clearingFloors(blobs: blobs, depth: 8)
            return (
                SpikeMaterializationWitness(manifest: manifest, stabilityWindow: stability),
                manifest
            )
        }

        /// The witness counts only what the **manifest** names. Identifiers the extension invented
        /// cannot move the number, which is what stops the code under test writing its own witness.
        func testIdentifiersOutsideTheManifestDoNotCount() throws {
            let (witness, manifest) = try witness(blobs: 20)
            let outcome = witness.ingest(
                SpikeMaterializedObservation(
                    identifiers: Set(manifest.blobIdentifiers.prefix(5))
                        .union(["not-in-corpus-1", "not-in-corpus-2"]),
                    observedAt: epoch
                )
            )
            guard case .running(let blobs) = outcome else {
                return XCTFail("expected running, got \(outcome)")
            }
            XCTAssertEqual(blobs, 5)
        }

        /// `t_end` is the timestamp of the **last observed increment**, not the end of the
        /// stability window. Getting this wrong adds the whole window to every wall-clock figure
        /// and makes both arms look 10 minutes slower than they were.
        func testWallClockEndsAtTheLastIncrementNotTheEndOfTheStabilityWindow() throws {
            let (witness, manifest) = try witness(blobs: 4, stability: 60)
            let blobs = manifest.blobIdentifiers.sorted()

            witness.ingest(sample(at: 0, blobs: 1))
            witness.ingest(sample(at: 10, blobs: 2))
            let lastIncrement = epoch.addingTimeInterval(30)
            witness.ingest(
                SpikeMaterializedObservation(identifiers: Set(blobs), observedAt: lastIncrement)
            )
            // Plateau at B for the whole window.
            witness.ingest(
                SpikeMaterializedObservation(
                    identifiers: Set(blobs),
                    observedAt: epoch.addingTimeInterval(95)
                )
            )
            let outcome = witness.ingest(
                SpikeMaterializedObservation(
                    identifiers: Set(blobs),
                    observedAt: epoch.addingTimeInterval(120)
                )
            )

            guard case .complete(let endedAt, let observed) = outcome else {
                return XCTFail("expected complete, got \(outcome)")
            }
            XCTAssertEqual(observed, 4)
            XCTAssertEqual(endedAt, lastIncrement)
            XCTAssertEqual(endedAt.timeIntervalSince(epoch), 30)
        }

        /// A run that stalls below *B* for a full window is **incomplete**, not complete and not
        /// failed. A8 is explicit that this is a recorded outcome.
        func testAStallBelowBIsIncomplete() throws {
            let (witness, _) = try witness(blobs: 10, stability: 60)
            witness.ingest(sample(at: 0, blobs: 3))
            witness.ingest(sample(at: 30, blobs: 3))
            let outcome = witness.ingest(sample(at: 70, blobs: 3))
            guard case .incomplete(_, let observed) = outcome else {
                return XCTFail("expected incomplete, got \(outcome)")
            }
            XCTAssertEqual(observed, 3)
        }

        /// A plateau shorter than the window is still running — otherwise a slow arm that paused
        /// for a minute would be recorded as having stalled.
        func testAShortPlateauIsStillRunning() throws {
            let (witness, _) = try witness(blobs: 10, stability: 600)
            witness.ingest(sample(at: 0, blobs: 3))
            let outcome = witness.ingest(sample(at: 120, blobs: 3))
            guard case .running(let observed) = outcome else {
                return XCTFail("expected running, got \(outcome)")
            }
            XCTAssertEqual(observed, 3)
        }

        /// The count never goes down. A materialized set that momentarily reports fewer items —
        /// which an enumeration racing an eviction can — must not reset the plateau and turn a
        /// finished run into a running one forever.
        func testTheCountIsAHighWaterMark() throws {
            let (witness, _) = try witness(blobs: 10, stability: 60)
            witness.ingest(sample(at: 0, blobs: 8))
            witness.ingest(sample(at: 10, blobs: 2))
            witness.ingest(sample(at: 30, blobs: 8))
            let outcome = witness.ingest(sample(at: 90, blobs: 8))
            guard case .incomplete(_, let observed) = outcome else {
                return XCTFail("expected incomplete, got \(outcome)")
            }
            XCTAssertEqual(observed, 8)
        }

        // MARK: - Gate zero (R6, AC3, R20)

        /// The finding this spike most likely produces, and the one it must not smooth over:
        /// nothing materialized in the whole observation window.
        func testGateZeroRecordsANullResultWithItsSeries() throws {
            let (witness, _) = try witness(blobs: 500, stability: 600)
            for minute in 0..<30 {
                witness.ingest(sample(at: Double(minute) * 60, blobs: 0))
            }
            let outcome = witness.gateZeroOutcome(observationWindow: 1_800)
            XCTAssertFalse(outcome.filled)
            XCTAssertEqual(outcome.startingBlobCount, 0)
            XCTAssertEqual(outcome.finalBlobCount, 0)
            XCTAssertEqual(outcome.series.count, 30, "the series is the finding, not just the flag")
        }

        /// The positive control, and the bar is deliberately **one blob**: the question is whether
        /// the system does this at all, not whether it does it quickly. A threshold above one would
        /// turn a slow yes into a recorded no — which is the same wrong answer this spike exists to
        /// avoid, in the opposite direction.
        func testGateZeroRecordsASingleMaterializedDescendantAsAFill() throws {
            let (witness, _) = try witness(blobs: 500, stability: 600)
            witness.ingest(sample(at: 0, blobs: 0))
            witness.ingest(sample(at: 1_500, blobs: 1))
            let outcome = witness.gateZeroOutcome(observationWindow: 1_800)
            XCTAssertTrue(outcome.filled)
            XCTAssertEqual(outcome.finalBlobCount, 1)
        }

        /// Gate zero and the AC2 start state are different questions. A witness that begins from a
        /// non-zero blob count would report `filled` only on a further increment — but a run that
        /// started that way is invalid anyway, and the two guards must not paper over each other.
        func testGateZeroComparesAgainstItsOwnStartingCount() throws {
            let (witness, _) = try witness(blobs: 500, stability: 600)
            witness.ingest(sample(at: 0, blobs: 40))
            witness.ingest(sample(at: 1_500, blobs: 40))
            XCTAssertFalse(witness.gateZeroOutcome(observationWindow: 1_800).filled)
        }

        private func sample(at offset: TimeInterval, blobs: Int) -> SpikeMaterializationSample {
            SpikeMaterializationSample(
                at: epoch.addingTimeInterval(offset),
                folders: 9,
                blobs: blobs
            )
        }
    }

#endif
