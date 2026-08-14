import XCTest

@testable import AppCore

/// AC2 — the rate, the ETA, and the idle readout the framework actually produces.
///
/// The earlier form of this criterion asserted `totalUnitCount == 0` for idle. Verbatim from
/// `NSFileProviderManager.h`: *"`totalUnitCount` will only be reset when there are no operations
/// left"* and *"when no matching kind operations are active, the progress has its values set to
/// **1** and its state set to **finished**"*. A zero test never fires on a real manager, so that
/// fixture was green against a state the framework does not produce — and the failure would have
/// surfaced only at AC14, on a device, late.
final class ThroughputSamplerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_760_000_000)

    func testRateIsADeltaOverTwoTimestampedSamples() {
        var sampler = ThroughputSampler()
        let first = MenuBarFixtures.readout(
            isFinished: false,
            total: 10_000_000,
            completed: 1_000_000,
            at: t0
        )
        _ = sampler.ingest([first], at: t0)

        let t1 = t0.addingTimeInterval(2)
        let second = MenuBarFixtures.readout(
            isFinished: false,
            total: 10_000_000,
            completed: 3_000_000,
            at: t1
        )
        let readout = sampler.ingest([second], at: t1)

        let rate = try? XCTUnwrap(readout.bytesPerSecond)
        XCTAssertEqual(rate ?? 0, 1_000_000, accuracy: 1, "(Δbytes / Δt), within one byte/sec")
        XCTAssertEqual(readout.bytesRemaining, 7_000_000)
        // ETA is the remainder over the rate.
        XCTAssertEqual(try XCTUnwrap(readout.eta), 7, accuracy: 0.001)
    }

    func testASnapshotAloneProducesNoRate() {
        var sampler = ThroughputSampler()
        let readout = sampler.ingest(
            [MenuBarFixtures.readout(isFinished: false, total: 100, completed: 10, at: t0)],
            at: t0
        )
        XCTAssertNil(readout.bytesPerSecond, "bytes/sec is a rate, not a snapshot value")
        XCTAssertFalse(readout.isIdle)
    }

    func testAChangedCompletedCountProducesAChangedReadoutOnTheNextSample() {
        var sampler = ThroughputSampler()
        _ = sampler.ingest(
            [MenuBarFixtures.readout(isFinished: false, total: 100, completed: 10, at: t0)],
            at: t0
        )
        let first = sampler.ingest(
            [
                MenuBarFixtures.readout(
                    isFinished: false,
                    total: 100,
                    completed: 20,
                    at: t0.addingTimeInterval(1)
                )
            ],
            at: t0.addingTimeInterval(1)
        )
        let second = sampler.ingest(
            [
                MenuBarFixtures.readout(
                    isFinished: false,
                    total: 100,
                    completed: 60,
                    at: t0.addingTimeInterval(2)
                )
            ],
            at: t0.addingTimeInterval(2)
        )
        XCTAssertNotEqual(first.bytesPerSecond, second.bytesPerSecond)
        XCTAssertEqual(second.bytesPerSecond ?? 0, 40, accuracy: 1)
    }

    /// The corrected idle fixture: a **finished** progress sitting at 1/1.
    func testIdleIsIsFinishedAndCarriesNoRate() {
        var sampler = ThroughputSampler()
        let finished = MenuBarFixtures.readout(
            isFinished: true,
            total: 1,
            completed: 1,
            at: t0
        )
        _ = sampler.ingest([finished], at: t0)
        let readout = sampler.ingest([finished], at: t0.addingTimeInterval(1))

        XCTAssertTrue(readout.isIdle)
        XCTAssertNil(readout.bytesPerSecond, "idle shows no rate at all — never 0 B/s")
        XCTAssertNil(readout.eta)
        XCTAssertEqual(readout.bytesRemaining, 0)
        XCTAssertEqual(readout.itemsRemaining, 0)
    }

    /// The other half of the pair: not finished, non-zero delta, so a rate is still produced even
    /// though nothing ever reports a zero total.
    func testAnUnfinishedProgressStillProducesARate() {
        var sampler = ThroughputSampler()
        _ = sampler.ingest(
            [MenuBarFixtures.readout(isFinished: false, total: 1_000, completed: 100, at: t0)],
            at: t0
        )
        let readout = sampler.ingest(
            [
                MenuBarFixtures.readout(
                    isFinished: false,
                    total: 1_000,
                    completed: 200,
                    at: t0.addingTimeInterval(1)
                )
            ],
            at: t0.addingTimeInterval(1)
        )
        XCTAssertEqual(readout.bytesPerSecond ?? 0, 100, accuracy: 1)
    }

    func testItemsRemainingComesFromTheFileCountsNotTheByteCounts() {
        var sampler = ThroughputSampler()
        let readout = sampler.ingest(
            [
                MenuBarFixtures.readout(
                    isFinished: false,
                    total: 5_000,
                    completed: 1_000,
                    fileTotal: 9,
                    fileCompleted: 4,
                    at: t0
                )
            ],
            at: t0
        )
        XCTAssertEqual(readout.itemsRemaining, 5)
        XCTAssertEqual(readout.bytesRemaining, 4_000)
    }

    /// A progress that finishes between samples resets to 1, which as a delta reads as the transfer
    /// running backwards. It is dropped from the rate rather than counted.
    func testAProgressThatFinishesBetweenSamplesDoesNotProduceANegativeRate() {
        var sampler = ThroughputSampler()
        _ = sampler.ingest(
            [
                MenuBarFixtures.readout(
                    id: "a#downloading",
                    isFinished: false,
                    total: 1_000,
                    completed: 900,
                    at: t0
                ),
                MenuBarFixtures.readout(
                    id: "b#uploading",
                    kind: .uploading,
                    isFinished: false,
                    total: 1_000,
                    completed: 100,
                    at: t0
                ),
            ],
            at: t0
        )
        let readout = sampler.ingest(
            [
                MenuBarFixtures.readout(
                    id: "a#downloading",
                    isFinished: true,
                    total: 1,
                    completed: 1,
                    at: t0.addingTimeInterval(1)
                ),
                MenuBarFixtures.readout(
                    id: "b#uploading",
                    kind: .uploading,
                    isFinished: false,
                    total: 1_000,
                    completed: 300,
                    at: t0.addingTimeInterval(1)
                ),
            ],
            at: t0.addingTimeInterval(1)
        )
        XCTAssertEqual(readout.bytesPerSecond ?? -1, 200, accuracy: 1)
    }

    func testNoFixtureInThisFileAssertsAZeroGrandTotal() throws {
        // The regression guard for Finding 3, asserted over this file's own source: an idle test
        // written as a zero grand total is green against a state the framework never produces.
        // The needle is assembled rather than written, so this assertion is not its own counterexample.
        let needle = "tot" + "al: 0"
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath), encoding: .utf8)
        XCTAssertFalse(source.contains(needle), "idle is isFinished, never a zero grand total")
    }
}

/// Byte and ETA formatting (clause 26 — formatting lives in `AppCore`).
final class ByteFormattingTests: XCTestCase {
    func testDecimalUnitsWithADecimalOnlyWhereItCarriesInformation() {
        XCTAssertEqual(ByteFormatting.string(412), "412 B")
        XCTAssertEqual(ByteFormatting.string(88_000_000), "88 MB")
        XCTAssertEqual(ByteFormatting.string(8_600_000), "8.6 MB")
        XCTAssertEqual(ByteFormatting.string(41_200_000_000), "41.2 GB")
        XCTAssertEqual(ByteFormatting.string(200_000_000_000), "200 GB")
    }

    func testAPairSharesOneUnit() {
        XCTAssertEqual(ByteFormatting.pair(4_100_000, of: 8_600_000), "4.1 / 8.6 MB")
        XCTAssertEqual(ByteFormatting.pair(264_000_000, of: 1_200_000_000), "0.3 / 1.2 GB")
    }

    func testRateCarriesTheUnitSymbol() {
        XCTAssertEqual(ByteFormatting.rate(12_400_000), "12.4 MB/s")
    }

    func testETAIsDescribedRatherThanWritten() {
        XCTAssertEqual(ETADescription(seconds: 30), .lessThanAMinute)
        XCTAssertEqual(ETADescription(seconds: 120), .minutes(2))
        XCTAssertEqual(ETADescription(seconds: 3 * 3600), .hours(3))
    }
}
