import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC9, AC9b, AC10, AC11 and AC11b — R18 to R22, the per-batch contract.
final class ThumbnailProtocolMechanicsTests: XCTestCase {

    private func rows(_ count: Int, versionOffset: Int = 0) -> [Item] {
        (1...count).map {
            ThumbnailFixtures.row(
                fileId: "f\($0)",
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "\($0 + versionOffset)",
                hasThumbnail: true
            )
        }
    }

    /// AC9 — for a 10-item batch that completes normally, exactly 10 per-item callbacks fire, one
    /// per identifier, **all before a single `completionHandler` call**.
    func testTenItemsProduceTenCallbacksThenOneCompletion() throws {
        let items = rows(10)
        let h = try ThumbnailHarness.make(rows: items)
        defer { h.tearDown() }

        let (progress, result) = runBatch(
            h.service,
            identifiers: items.map { ThumbnailFixtures.identifier($0.fileId) },
            timeout: 30
        )

        XCTAssertEqual(result.perItem.count, 10)
        XCTAssertEqual(Set(result.perItem.map(\.identifier)).count, 10, "an identifier repeated")
        XCTAssertEqual(result.completionCalls, 1)
        XCTAssertNil(result.completionError)
        XCTAssertEqual(progress.totalUnitCount, 10)
        XCTAssertEqual(progress.completedUnitCount, 10)
    }

    /// AC11b — R20 counts **per per-item handler call**: a `(nil, nil)` and a failure each count as
    /// one. 4 succeed, 3 report nothing, 3 fail transiently → `completedUnitCount == 10`.
    func testMixedOutcomesAllCountTowardTheProgress() throws {
        let good = ThumbnailFixtures.allowedLink
        let failing = "https://lh3.googleusercontent.com/d/fail=s220"
        var items: [Item] = []
        for index in 1...4 {
            items.append(
                ThumbnailFixtures.row(
                    fileId: "ok\(index)",
                    thumbnailLink: good,
                    thumbnailVersion: "\(index)",
                    hasThumbnail: true
                )
            )
        }
        for index in 1...3 {
            items.append(ThumbnailFixtures.row(fileId: "none\(index)", hasThumbnail: false))
        }
        for index in 1...3 {
            items.append(
                ThumbnailFixtures.row(
                    fileId: "bad\(index)",
                    thumbnailLink: failing,
                    thumbnailVersion: "\(index)",
                    hasThumbnail: true
                )
            )
        }
        let transport = ScriptedThumbnailTransport()
        transport.responses = [good: [.image()], failing: [.status(500)]]
        let h = try ThumbnailHarness.make(rows: items, transport: transport)
        defer { h.tearDown() }

        let (progress, result) = runBatch(
            h.service,
            identifiers: items.map { ThumbnailFixtures.identifier($0.fileId) },
            timeout: 30
        )

        XCTAssertEqual(result.itemsWithImages.count, 4)
        XCTAssertEqual(result.itemsWithNothing.count, 3)
        XCTAssertEqual(result.itemsWithErrors.count, 3)
        XCTAssertEqual(progress.completedUnitCount, 10)
    }

    /// AC9b — on a global transport failure after some items have landed, **the skipped identifiers
    /// receive no callback**, the completion carries the error, and no identifier is both handled
    /// and skipped.
    func testAGlobalFailureSkipsTheRemainingIdentifiers() throws {
        let items = rows(10)
        let transport = ScriptedThumbnailTransport()
        transport.delay = 0.005
        transport.globalFailureAfter = 3
        let h = try ThumbnailHarness.make(
            rows: items,
            configuration: ThumbnailConfiguration(
                maxInFlightThumbnails: 1,
                admissionPollInterval: 0.001
            ),
            transport: transport
        )
        defer { h.tearDown() }

        let (progress, result) = runBatch(
            h.service,
            identifiers: items.map { ThumbnailFixtures.identifier($0.fileId) },
            timeout: 30
        )

        XCTAssertEqual(result.completionCalls, 1)
        XCTAssertNotNil(result.completionError, "the completion handler carried no global error")
        XCTAssertLessThan(
            result.perItem.count,
            10,
            "every identifier was handled, so nothing was skipped"
        )
        XCTAssertEqual(
            Set(result.perItem.map(\.identifier)).count,
            result.perItem.count,
            "an identifier was handled twice"
        )
        XCTAssertEqual(progress.completedUnitCount, Int64(result.perItem.count))
        XCTAssertLessThan(progress.completedUnitCount, progress.totalUnitCount)
    }

    /// AC10 — cancelling mid-batch starts no further per-item callbacks and produces exactly one
    /// `completionHandler` call carrying `NSUserCancelledError`.
    ///
    /// **The counter is asserted too**: `completedUnitCount` equals the handlers that ran and stays
    /// short of the total. Leaving it unasserted lets an implementation complete the progress to
    /// full on cancel, which reports a finished batch that never finished.
    func testCancellationStopsCallbacksAndLeavesTheCounterShort() throws {
        let items = rows(40)
        let transport = ScriptedThumbnailTransport()
        transport.delay = 0.02
        let h = try ThumbnailHarness.make(
            rows: items,
            configuration: ThumbnailConfiguration(
                maxInFlightThumbnails: 1,
                admissionPollInterval: 0.001
            ),
            transport: transport
        )
        defer { h.tearDown() }

        let result = BatchResult()
        let progress = h.service.fetchThumbnails(
            for: items.map { ThumbnailFixtures.identifier($0.fileId) },
            perThumbnail: { id, data, error in result.record(id, data, error) },
            completion: { error in result.complete(error) }
        )

        // Let a few land, then cancel.
        let landed = expectation(description: "some results landed")
        DispatchQueue.global().async {
            while result.handlerCount < 3 { usleep(2_000) }
            landed.fulfill()
        }
        wait(for: [landed], timeout: 20)
        progress.cancel()
        wait(for: [result.finished], timeout: 20)

        XCTAssertEqual(result.completionCalls, 1)
        let error = result.completionError as NSError?
        XCTAssertEqual(error?.domain, NSCocoaErrorDomain)
        XCTAssertEqual(error?.code, NSUserCancelledError)

        let atCancel = result.handlerCount
        XCTAssertEqual(
            progress.completedUnitCount,
            Int64(atCancel),
            "the counter does not match the handlers that ran"
        )
        XCTAssertLessThan(
            progress.completedUnitCount,
            progress.totalUnitCount,
            "the progress was completed to full on cancel"
        )

        // Nothing new starts afterwards.
        let settled = expectation(description: "no further callbacks")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { settled.fulfill() }
        wait(for: [settled], timeout: 5)
        XCTAssertEqual(result.handlerCount, atCancel, "a per-item handler started after cancel")
    }

    /// AC11 — a 200-item batch driven from 8 threads with a transport that completes out of order
    /// produces 200 distinct per-item callbacks, a consistent cache, and `completedUnitCount == 200`.
    ///
    /// The `--sanitize=thread` half is run separately by `scripts/run-thumbnail-tsan.sh`; the
    /// counters here are exact on every run either way.
    func testTwoHundredItemsFromEightThreadsCompleteExactlyOnce() throws {
        let items = rows(200)
        let transport = ScriptedThumbnailTransport()
        // Out-of-order completion: the delay varies per call because the double sleeps and the
        // scheduler admits 4 at a time.
        transport.delay = 0.001
        let h = try ThumbnailHarness.make(
            rows: items,
            configuration: ThumbnailConfiguration(
                maxInFlightThumbnails: 4,
                admissionPollInterval: 0.001
            ),
            transport: transport
        )
        defer { h.tearDown() }

        let identifiers = items.map { ThumbnailFixtures.identifier($0.fileId) }
        let result = BatchResult()
        // The per-item handler is invoked from the service's own tasks; the batch is *started* from
        // one thread and the callbacks land on many, which is the concurrency the header warns about
        // ("may be called from multiple threads concurrently").
        let progress = h.service.fetchThumbnails(
            for: identifiers,
            perThumbnail: { id, data, error in result.record(id, data, error) },
            completion: { error in result.complete(error) }
        )
        // Eight readers hammering the progress and the result while it runs.
        let readers = expectation(description: "readers")
        readers.expectedFulfillmentCount = 8
        for _ in 0..<8 {
            DispatchQueue.global().async {
                for _ in 0..<200 {
                    _ = progress.completedUnitCount
                    _ = result.handlerCount
                }
                readers.fulfill()
            }
        }
        wait(for: [readers, result.finished], timeout: 120)

        XCTAssertEqual(result.perItem.count, 200)
        XCTAssertEqual(Set(result.perItem.map(\.identifier)).count, 200)
        XCTAssertEqual(progress.completedUnitCount, 200)
        XCTAssertEqual(result.completionCalls, 1)
        XCTAssertEqual(
            try h.cache.entryCount(domainId: ThumbnailFixtures.domainId),
            200,
            "the cache is inconsistent with the results"
        )
    }

    /// R18's "exactly once" is enforced, not merely intended: a second terminal outcome for the same
    /// identifier is dropped, and the counter does not move for it.
    func testASecondTerminalOutcomeForOneIdentifierIsDropped() {
        let result = BatchResult()
        let batch = ThumbnailBatch(
            identifiers: ["a", "b"],
            perThumbnail: { id, data, error in result.record(id, data, error) },
            completion: { error in result.complete(error) }
        )
        batch.complete("a", data: Data([1]), error: nil)
        batch.complete("a", data: Data([2]), error: nil)
        XCTAssertEqual(result.perItem.count, 1)
        XCTAssertEqual(batch.progress.completedUnitCount, 1)
        batch.finish(error: nil)
        batch.finish(error: nil)
        XCTAssertEqual(result.completionCalls, 1)
    }

    /// An empty batch is a completion with no error and nothing else — not a hang.
    func testAnEmptyBatchCompletesImmediately() throws {
        let h = try ThumbnailHarness.make()
        defer { h.tearDown() }
        let (progress, result) = runBatch(h.service, identifiers: [])
        XCTAssertEqual(result.completionCalls, 1)
        XCTAssertNil(result.completionError)
        XCTAssertEqual(progress.totalUnitCount, 0)
    }
}
