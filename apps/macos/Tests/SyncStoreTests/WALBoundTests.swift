import Foundation
import XCTest

@testable import SyncStore

/// AC5 — the `-wal` file stays bounded under sustained writes, and the quiescence checkpoint
/// returns it to near zero once writing stops (R15).
///
/// Both bounds are **product-set targets measured on the reference machine**, not platform
/// guarantees: `openai-gpt56.md` §1.13 returns INSUFFICIENT_EVIDENCE for any published File
/// Provider limit. The peak is printed so a regression shows up as a number rather than only as a
/// pass or fail.
final class WALBoundTests: StoreTestCase {
    private let transactionCount = 10_000
    private let sampleEvery = 100
    private let ceilingBytes: Int64 = 16 * 1024 * 1024
    private let quiescedCeilingBytes: Int64 = 4 * 1024 * 1024
    private let quiescenceDeadline: TimeInterval = 5.0

    func testWALStaysBoundedAndCollapsesOnQuiescence() throws {
        let quiescence: TimeInterval = 0.5
        let fixture = try StoreFixture(
            directory: directory,
            quiescenceInterval: quiescence,
            openHost: false
        )
        defer { fixture.close() }

        var peak: Int64 = 0
        var worstSample: Int64 = 0

        for index in 0..<transactionCount {
            // One row, one transaction — the shape R15 requires: short writes, committed, never
            // held open across a callback.
            try fixture.extensionStore.upsertItems([
                TestData.item(fileId: String(format: "file-%06d", index))
            ])
            if index % sampleEvery == 0 {
                let size = fixture.extensionStore.store.walSizeBytes
                worstSample = max(worstSample, size)
            }
        }
        peak = max(worstSample, fixture.extensionStore.store.peakWALSizeBytes)

        print("AC5 peak sampled -wal size: \(worstSample) bytes (observed peak \(peak) bytes)")

        XCTAssertGreaterThan(
            peak,
            0,
            """
            the -wal file never registered a non-zero size. That is a broken measurement, not a \
            passing bound — the assertions below would be vacuous.
            """
        )
        XCTAssertLessThanOrEqual(
            worstSample,
            ceilingBytes,
            "no -wal sample may exceed 16 MB (AC5); worst sample was \(worstSample) bytes"
        )

        // The quiescence checkpoint (R15) fires once no write has been committed through the
        // access layer for the configured interval. `wal_autocheckpoint` alone already keeps the
        // file under the 4 MB bound, so waiting for the file to reach *zero* is what actually
        // distinguishes "the quiescence trigger fired" from "the routine bound held" — a poll that
        // stops at 4 MB would pass without the trigger existing at all.
        let deadline = Date().addingTimeInterval(quiescenceDeadline)
        var finalSize = fixture.extensionStore.store.walSizeBytes
        while Date() < deadline, finalSize > 0 {
            Thread.sleep(forTimeInterval: 0.1)
            finalSize = fixture.extensionStore.store.walSizeBytes
        }

        print("AC5 -wal size after quiescence: \(finalSize) bytes")
        XCTAssertLessThanOrEqual(
            finalSize,
            quiescedCeilingBytes,
            "the quiescence checkpoint must bring -wal to 4 MB or less within 5 s (AC5)"
        )
        XCTAssertEqual(
            finalSize,
            0,
            """
            the quiescence TRUNCATE checkpoint did not fire within \(quiescenceDeadline) s. The \
            4 MB bound above can hold on wal_autocheckpoint alone, so this is the assertion that \
            proves R15's named trigger exists.
            """
        )
    }

    /// The WAL size reading itself has to be real, or every bound above is a green tick over a
    /// constant zero.
    func testWALSizeReadingTracksTheFileOnDisk() throws {
        let fixture = try StoreFixture(
            directory: directory,
            // Long enough that the quiescence checkpoint cannot fire mid-assertion.
            quiescenceInterval: 60,
            openHost: false
        )
        defer { fixture.close() }

        for index in 0..<200 {
            try fixture.extensionStore.upsertItems([
                TestData.item(fileId: "wal-\(index)", name: String(repeating: "n", count: 512))
            ])
        }

        let reported = fixture.extensionStore.store.walSizeBytes
        let onDisk = try FileManager.default
            .attributesOfItem(atPath: StoreLayout.walURL(in: directory).path)[.size] as? NSNumber
        XCTAssertEqual(reported, onDisk?.int64Value, "walSizeBytes must read the actual file")
        XCTAssertGreaterThan(reported, 0)
        XCTAssertGreaterThanOrEqual(fixture.extensionStore.store.peakWALSizeBytes, reported)
    }

    /// An explicit checkpoint truncates without waiting for quiescence.
    func testExplicitCheckpointTruncatesTheWAL() throws {
        let fixture = try StoreFixture(
            directory: directory,
            quiescenceInterval: 60,
            openHost: false
        )
        defer { fixture.close() }

        for index in 0..<500 {
            try fixture.extensionStore.upsertItems([TestData.item(fileId: "cp-\(index)")])
        }
        XCTAssertGreaterThan(fixture.extensionStore.store.walSizeBytes, 0)

        try fixture.extensionStore.store.checkpointNow()
        XCTAssertEqual(
            fixture.extensionStore.store.walSizeBytes,
            0,
            "a TRUNCATE checkpoint leaves the -wal at zero bytes"
        )
    }
}
