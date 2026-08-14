import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC6, AC6b, AC16 and AC17 — concurrency, separation, the size cap and the streaming footprint.
final class ThumbnailSchedulerTests: XCTestCase {

    /// AC6 — with `maxInFlightThumbnails = 2` and a 50-item batch against a blocking transport, the
    /// transport observes at most 2 concurrent requests. Asserted against the **injected** value, so
    /// a retune does not falsify it.
    func testConcurrencyNeverExceedsTheConfiguredCap() throws {
        let configuration = ThumbnailConfiguration(
            maxInFlightThumbnails: 2,
            admissionPollInterval: 0.001
        )
        let transport = ScriptedThumbnailTransport()
        transport.delay = 0.01
        let rows = (1...50).map {
            ThumbnailFixtures.row(
                fileId: "f\($0)",
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "\($0)",
                hasThumbnail: true
            )
        }
        let h = try ThumbnailHarness.make(
            rows: rows,
            configuration: configuration,
            transport: transport
        )
        defer { h.tearDown() }

        let (_, result) = runBatch(
            h.service,
            identifiers: rows.map { ThumbnailFixtures.identifier($0.fileId) },
            timeout: 60
        )

        XCTAssertEqual(result.itemsWithImages.count, 50)
        XCTAssertLessThanOrEqual(
            transport.maximumObservedConcurrency,
            configuration.maxInFlightThumbnails,
            "the transport saw more concurrent requests than the cap allows"
        )
        XCTAssertGreaterThan(
            transport.maximumObservedConcurrency,
            1,
            "nothing ever overlapped, so the cap was never the binding constraint"
        )
    }

    /// AC6b — the two schedulers are distinct injected instances holding **distinct transport and
    /// token-bucket objects**, and saturating one leaves the other's admitted count unchanged.
    ///
    /// *Would pass while broken:* asserting that two scheduler objects exist — a design sharing one
    /// `URLSession` also satisfies that, and a shared connection pool is exactly what R13 forbids.
    func testTheTwoSchedulersShareNoObjectAndSaturateIndependently() async throws {
        let configuration = ThumbnailConfiguration(
            maxInFlightThumbnails: 1,
            admissionPollInterval: 0.001
        )
        let thumbnailTransport = ScriptedThumbnailTransport()
        let contentTransport = ScriptedThumbnailTransport()
        let thumbnails = ThumbnailScheduler(
            label: "thumbnails",
            configuration: configuration,
            transport: thumbnailTransport,
            sleeper: ThumbnailSleeper()
        )
        let content = ThumbnailScheduler(
            label: "content",
            configuration: configuration,
            transport: contentTransport,
            sleeper: ThumbnailSleeper()
        )

        XCTAssertNotEqual(thumbnails.transportIdentity, content.transportIdentity)
        XCTAssertNotEqual(thumbnails.bucketIdentity, content.bucketIdentity)

        // Saturate the thumbnail scheduler: hold its only slot open.
        let held = expectation(description: "slot held")
        let release = expectation(description: "release")
        let task = Task {
            await thumbnails.withAdmission {
                held.fulfill()
                await fulfillment(of: [release], timeout: 10)
            }
        }
        await fulfillment(of: [held], timeout: 10)
        let contentBefore = content.snapshot.admitted

        // The content scheduler admits regardless.
        await content.withAdmission {}
        XCTAssertEqual(content.snapshot.admitted, contentBefore + 1)

        release.fulfill()
        await task.value

        // And the reverse: saturating content leaves thumbnails' admitted count alone.
        let thumbnailsBefore = thumbnails.snapshot.admitted
        let held2 = expectation(description: "content slot held")
        let release2 = expectation(description: "release 2")
        let task2 = Task {
            await content.withAdmission {
                held2.fulfill()
                await fulfillment(of: [release2], timeout: 10)
            }
        }
        await fulfillment(of: [held2], timeout: 10)
        await thumbnails.withAdmission {}
        XCTAssertEqual(thumbnails.snapshot.admitted, thumbnailsBefore + 1)
        release2.fulfill()
        await task2.value
    }

    /// AC16 — a 4 MB response with a 2 MB cap: **the transport is cancelled before the body is
    /// fully read**, no cache file survives, and the item completes as *no thumbnail* rather than an
    /// error.
    ///
    /// *Would pass while broken:* an outcome-only assertion is satisfied by an implementation that
    /// reads all 4 MB and then discards it — the exact failure R10 exists to stop. So the bytes read
    /// are asserted too.
    func testAnOversizeResponseIsAbandonedMidStreamAndReportsNoThumbnail() throws {
        let configuration = ThumbnailConfiguration(
            maxThumbnailBytes: 2 * 1024 * 1024,
            streamChunkBytes: 64 * 1024,
            admissionPollInterval: 0.001
        )
        let body = ThumbnailFixtures.pngBytes + Data(repeating: 0x41, count: 4 * 1024 * 1024)
        let transport = ScriptedThumbnailTransport()
        transport.responses = [
            ThumbnailFixtures.allowedLink: [
                ScriptedThumbnailResponse(status: 200, body: body)
            ]
        ]
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "huge",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ],
            configuration: configuration,
            transport: transport
        )
        defer { h.tearDown() }

        let (_, result) = runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("huge")])

        XCTAssertEqual(result.itemsWithNothing.count, 1, "oversize is (nil, nil), never an error")
        let read = transport.observations.first?.bytesRead ?? 0
        XCTAssertLessThanOrEqual(
            read,
            configuration.maxThumbnailBytes + Int64(configuration.streamChunkBytes),
            "the whole 4 MB body was read before being discarded"
        )
        XCTAssertGreaterThan(read, 0)
        XCTAssertEqual(
            try h.cache.entryCount(domainId: ThumbnailFixtures.domainId),
            0,
            "a partial cache file survived"
        )
        // No `.partial` scratch left behind either.
        let directory = try h.cache.directory(for: ThumbnailFixtures.domainId)
        let leftovers = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        XCTAssertTrue(leftovers.isEmpty, "left \(leftovers.map(\.lastPathComponent))")
    }

    /// AC16's other half — a declared `Content-Length` over the cap produces the same outcome with
    /// **zero body bytes read**.
    func testADeclaredContentLengthOverTheCapOpensNoBody() throws {
        let configuration = ThumbnailConfiguration(
            maxThumbnailBytes: 2 * 1024 * 1024,
            admissionPollInterval: 0.001
        )
        let transport = ScriptedThumbnailTransport()
        transport.responses = [
            ThumbnailFixtures.allowedLink: [
                ScriptedThumbnailResponse(
                    status: 200,
                    body: Data(repeating: 0x41, count: 4 * 1024 * 1024),
                    declaredContentLength: 4 * 1024 * 1024
                )
            ]
        ]
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "declared",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ],
            configuration: configuration,
            transport: transport
        )
        defer { h.tearDown() }

        let (_, result) = runBatch(
            h.service,
            identifiers: [ThumbnailFixtures.identifier("declared")]
        )

        XCTAssertEqual(result.itemsWithNothing.count, 1)
        XCTAssertEqual(transport.observations.first?.bytesRead, 0, "the body was opened")
    }

    /// AC17 — across a 20-item batch, the recording sink reports peak resident bytes per fetch no
    /// greater than the configured chunk size, and at most `maxInFlightThumbnails` streaming at
    /// once. Measured per fetch, never against process RSS.
    func testPeakResidentBytesPerFetchStayWithinTheChunkSize() throws {
        let configuration = ThumbnailConfiguration(
            maxInFlightThumbnails: 2,
            streamChunkBytes: 8 * 1024,
            admissionPollInterval: 0.001
        )
        let body = ThumbnailFixtures.pngBytes + Data(repeating: 0x42, count: 300 * 1024)
        let transport = ScriptedThumbnailTransport()
        transport.fallback = ScriptedThumbnailResponse(status: 200, body: body)
        let rows = (1...20).map {
            ThumbnailFixtures.row(
                fileId: "f\($0)",
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "\($0)",
                hasThumbnail: true
            )
        }
        let h = try ThumbnailHarness.make(
            rows: rows,
            configuration: configuration,
            transport: transport
        )
        defer { h.tearDown() }

        let (_, result) = runBatch(
            h.service,
            identifiers: rows.map { ThumbnailFixtures.identifier($0.fileId) },
            timeout: 60
        )

        XCTAssertEqual(result.itemsWithImages.count, 20)
        for observation in transport.observations {
            XCTAssertLessThanOrEqual(
                observation.peakResidentBytes,
                configuration.streamChunkBytes,
                "one fetch held \(observation.peakResidentBytes) bytes at once"
            )
            XCTAssertGreaterThan(observation.bytesRead, Int64(configuration.streamChunkBytes))
        }
        XCTAssertLessThanOrEqual(
            transport.maximumObservedConcurrency,
            configuration.maxInFlightThumbnails
        )
    }

    /// The token bucket refills over time and is not shared. Its own arithmetic, asserted directly,
    /// because a bucket that never refills would present as a scheduler that stops after N requests.
    func testTheTokenBucketRefillsAndIsPerInstance() {
        let start = Date(timeIntervalSince1970: 1_770_000_000)
        let bucket = TokenBucket(capacity: 2, refillPerSecond: 1, now: start)
        XCTAssertTrue(bucket.take(now: start))
        XCTAssertTrue(bucket.take(now: start))
        XCTAssertFalse(bucket.take(now: start))
        XCTAssertTrue(bucket.take(now: start.addingTimeInterval(1)))
    }
}
