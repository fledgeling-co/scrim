import Foundation
import XCTest

@testable import AppCore

/// AC10 — the eviction report, asserted over the report generator rather than over the OS.
///
/// Forcing genuine system-initiated eviction is not automatable, so what is tested here is the
/// attribution: given two snapshots and the local operations recorded between them, does the
/// residual name exactly what macOS took, and does a shrink we caused ourselves produce nothing.
final class EvictionReporterTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_770_000_000)
    private var end: Date { start.addingTimeInterval(300) }

    private func snapshot(_ at: Date, _ items: [MaterializedItem]) -> MaterializedSnapshot {
        MaterializedSnapshot(takenAt: at, items: items)
    }

    private let cached = [
        MaterializedItem(fileID: "a", bytes: 400_000_000),
        MaterializedItem(fileID: "b", bytes: 1_000_000_000),
        MaterializedItem(fileID: "c", bytes: 200_000_000),
    ]
    private let pinned = [
        MaterializedItem(fileID: "pin-1", bytes: 5_000_000_000, isPinned: true)
    ]

    // MARK: - The unattributed residual

    func testAnUnattributedShrinkReportsExactlyTheBytesThoseItemsHeld() throws {
        let before = snapshot(start, cached + pinned)
        let after = snapshot(end, [cached[2]] + pinned)

        let report = try XCTUnwrap(
            EvictionReporter.report(before: before, after: after, localOperations: [])
        )
        XCTAssertEqual(report.bytesReclaimed, 1_400_000_000, "the summed recorded sizes of exactly those items")
        XCTAssertEqual(report.itemCount, 2)
        XCTAssertEqual(report.observedFrom, start)
        XCTAssertEqual(report.observedTo, end)
        XCTAssertEqual(report.cause, .localDiskPressure(.automaticEviction))
        XCTAssertFalse(report.cause.isFault, "macOS reclaiming space it needs is not a fault")
    }

    /// The second pair: the same shrink, fully attributable to recorded local runs, produces no
    /// report at all.
    func testAFullyAttributedShrinkProducesNoReport() {
        let before = snapshot(start, cached + pinned)
        let after = snapshot(end, [cached[2]] + pinned)
        let operations = [
            RecordedLocalOperation(kind: .evictItem, fileID: "a", at: start.addingTimeInterval(10)),
            RecordedLocalOperation(kind: .unpin, fileID: "b", at: start.addingTimeInterval(20)),
        ]

        XCTAssertNil(
            EvictionReporter.report(before: before, after: after, localOperations: operations)
        )
        XCTAssertEqual(
            EvictionReporter.observation(
                before: before,
                after: after,
                localOperations: operations
            ),
            EvictionObservation(unattributedItemCount: 0, unattributedBytes: 0)
        )
        // And the classifier agrees: this is not a failure at all.
        XCTAssertEqual(
            FailureClassifier.classify(
                .eviction(
                    EvictionReporter.observation(
                        before: before,
                        after: after,
                        localOperations: operations
                    )
                )
            ),
            .none(.attributedLocalOperation)
        )
    }

    /// Every kind of recorded local operation subtracts, not just `evictItem` — an unpin and a
    /// local delete shrink the same set and are equally ours.
    func testEveryRecordedLocalOperationKindSubtracts() {
        for kind in RecordedLocalOperation.Kind.allCases {
            let before = snapshot(start, [cached[0]])
            let after = snapshot(end, [])
            XCTAssertNil(
                EvictionReporter.report(
                    before: before,
                    after: after,
                    localOperations: [
                        RecordedLocalOperation(kind: kind, fileID: "a", at: start.addingTimeInterval(5))
                    ]
                ),
                "\(kind.rawValue) did not subtract"
            )
        }
    }

    /// A partial attribution leaves only the residual, so a user who freed space themselves is not
    /// told macOS did it.
    func testOnlyTheResidualIsReported() throws {
        let before = snapshot(start, cached)
        let after = snapshot(end, [])
        let report = try XCTUnwrap(
            EvictionReporter.report(
                before: before,
                after: after,
                localOperations: [
                    RecordedLocalOperation(
                        kind: .evictItem,
                        fileID: "b",
                        at: start.addingTimeInterval(30)
                    )
                ]
            )
        )
        XCTAssertEqual(report.itemCount, 2)
        XCTAssertEqual(report.bytesReclaimed, 600_000_000)
    }

    /// An operation recorded outside the snapshot window cannot explain this shrink. Without the
    /// window, an eviction run from last week would silently suppress today's report.
    func testAnOperationOutsideTheWindowDoesNotAttribute() throws {
        let before = snapshot(start, [cached[0]])
        let after = snapshot(end, [])
        let report = try XCTUnwrap(
            EvictionReporter.report(
                before: before,
                after: after,
                localOperations: [
                    RecordedLocalOperation(
                        kind: .evictItem,
                        fileID: "a",
                        at: start.addingTimeInterval(-86_400)
                    )
                ]
            )
        )
        XCTAssertEqual(report.itemCount, 1)
    }

    /// Clause 13 / AC10 — the report lists no pinned item. Whether the pin set actually survives a
    /// real eviction is macOS policy and not this feature's (Q4); claiming we let a kept-offline
    /// file go would be the most damaging thing to get wrong.
    func testAPinnedItemIsNeverInTheReport() {
        let before = snapshot(start, pinned)
        let after = snapshot(end, [])
        XCTAssertNil(EvictionReporter.report(before: before, after: after, localOperations: []))
        XCTAssertTrue(
            EvictionReporter.unattributed(before: before, after: after, localOperations: []).isEmpty
        )
    }

    /// No shrink, no report — and specifically not a zero-byte one, which would read as macOS
    /// having taken something.
    func testNoShrinkProducesNoReport() {
        let unchanged = snapshot(start, cached)
        XCTAssertNil(
            EvictionReporter.report(
                before: unchanged,
                after: snapshot(end, cached),
                localOperations: []
            )
        )
    }

    /// The behaviour of a real, system-initiated eviction.
    func testRealSystemInitiatedEvictionBehaviour() throws {
        throw XCTSkip(
            "Spec Q4 / AC10: macOS gives no eviction callback and system-initiated eviction cannot "
                + "be forced on demand, so real-eviction behaviour — including whether the pin set "
                + "survives it, which is macOS policy and not this feature's — is observed once "
                + "during live testing and recorded against Q4. It does not gate."
        )
    }
}
