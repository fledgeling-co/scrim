import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC1 — **the thumbnail path never triggers materialization**, and the positive control that makes
/// the zero mean something.
///
/// *Would pass while broken:* a module that never references the collaborator and a recorder that
/// silently records nothing are indistinguishable from a passing feature. The control drives the
/// same recorder through SCR-0006's `ContentFetcher` and asserts it goes non-zero.
final class NoRouteToContentTests: XCTestCase {

    func testABatchOverDatalessItemsYieldsImagesAndCallsTheContentCollaboratorZeroTimes() throws {
        let collaborator = RecordingContentCollaborator()
        let rows = (1...6).map {
            ThumbnailFixtures.row(
                fileId: "f\($0)",
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "\($0)",
                hasThumbnail: true
            )
        }
        let h = try ThumbnailHarness.make(rows: rows)
        defer { h.tearDown() }

        let (_, result) = runBatch(
            h.service,
            identifiers: rows.map { ThumbnailFixtures.identifier($0.fileId) }
        )

        XCTAssertEqual(result.itemsWithImages.count, 6, "the batch produced no previews")
        XCTAssertEqual(
            collaborator.callCount,
            0,
            "the thumbnail path reached the content collaborator"
        )

        // Positive control, same recorder, same process: SCR-0006's fetcher does reach it.
        let staging = h.storeDirectory.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let fetcher = ContentFetcher(
            domainId: ThumbnailFixtures.domainId,
            domainIdentifier: ThumbnailFixtures.domainIdentifier,
            store: h.store,
            transport: collaborator,
            accessToken: { _ in "token" },
            stagingDirectory: { staging },
            log: FetchLog(sink: CapturingLogSink())
        )
        let fetched = expectation(description: "content fetch")
        _ = fetcher.fetch(
            itemIdentifier: NSFileProviderItemIdentifier(ThumbnailFixtures.identifier("f1")),
            requestedVersion: nil,
            isSystemRequest: true,
            completionHandler: { _, _, _ in fetched.fulfill() }
        )
        wait(for: [fetched], timeout: 10)
        XCTAssertGreaterThan(
            collaborator.callCount,
            0,
            "positive control failed: the recorder records nothing at all"
        )
    }

    /// R24 — the channel to the content path carries a scalar. `ThumbnailService`'s dependency list
    /// holds no type that can start, resume or read a content fetch, which is what makes AC1 a
    /// structural property rather than a discipline.
    func testTheInteractiveFetchChannelVendsOnlyACount() {
        let count = MutableInteractiveFetchCount(3)
        let read: InteractiveFetchCounting = count
        XCTAssertEqual(read.interactiveFetchesInFlight, 3)
        count.set(0)
        XCTAssertEqual(read.interactiveFetchesInFlight, 0)
    }
}

/// AC7, AC7b and AC8 — R14's admission control, and the distinction without which it stalls
/// previews through every background fill.
final class ThumbnailAdmissionTests: XCTestCase {

    private func makeHarness(cachedFileId: String? = nil) throws -> ThumbnailHarness {
        let rows = [
            ThumbnailFixtures.row(
                fileId: "cached",
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "1",
                hasThumbnail: true
            ),
            ThumbnailFixtures.row(
                fileId: "fresh",
                thumbnailLink: ThumbnailFixtures.allowedLink,
                thumbnailVersion: "2",
                hasThumbnail: true
            ),
        ]
        return try ThumbnailHarness.make(rows: rows)
    }

    /// AC7 — one **non-system** `fetchContents` in flight blocks new thumbnail requests, while a
    /// cached item in the same batch is still served from disk.
    func testAUserDownloadFreezesNewRequestsButNotCacheHits() throws {
        let h = try makeHarness()
        defer { h.tearDown() }

        // Warm the cache for "cached" with no download in flight.
        runBatch(h.service, identifiers: [ThumbnailFixtures.identifier("cached")])
        XCTAssertEqual(h.transport.requestCount, 1)

        h.interactiveFetches.set(1)
        let result = BatchResult()
        let progress = h.service.fetchThumbnails(
            for: [
                ThumbnailFixtures.identifier("cached"), ThumbnailFixtures.identifier("fresh"),
            ],
            perThumbnail: { id, data, error in result.record(id, data, error) },
            completion: { error in result.complete(error) }
        )

        // The cache hit lands while the download is in flight; the uncached item does not.
        let served = expectation(description: "cache hit served during a download")
        DispatchQueue.global().async {
            while result.handlerCount < 1 { usleep(2_000) }
            served.fulfill()
        }
        wait(for: [served], timeout: 10)
        XCTAssertEqual(
            h.transport.requestCount,
            1,
            "a new thumbnail request was issued while a user download was in flight"
        )
        XCTAssertEqual(result.perItem.first?.data, ThumbnailFixtures.pngBytes)

        // Wait for the deferral to actually happen before lifting the freeze. This used to be an
        // assertion at the very end, and that is what made this test flaky — reproduced once in the
        // first of ten full-suite runs, with the message "nothing was ever deferred, so the freeze
        // was never exercised".
        //
        // The counter only moves when the scheduler *attempts* an admission, and nothing forces an
        // attempt while the freeze is up. So on a slow enough machine the sequence became: serve the
        // cache hit, lift the freeze, and only then evaluate "fresh" — which is admitted at once,
        // never deferred, and the end-of-test assertion reads 0. Both earlier assertions still
        // passed, because the item genuinely was not requested during the freeze; it simply was not
        // *counted*, since no attempt was made to count.
        //
        // Waiting here is not the same move as polling until an assertion passes. What is being
        // waited on is this test's own precondition — the freeze has to be exercised before it can
        // be lifted — and if the deferral never happens the wait times out and the test still fails,
        // now saying so at the point where the fact becomes knowable rather than ten lines later.
        let deferred = expectation(description: "an admission was deferred while the download ran")
        DispatchQueue.global().async {
            while h.scheduler.snapshot.admissionsDeferredForDownloads < 1 { usleep(2_000) }
            deferred.fulfill()
        }
        wait(for: [deferred], timeout: 10)

        // The download finishes; the frozen item resumes.
        h.interactiveFetches.set(0)
        wait(for: [result.finished], timeout: 10)
        XCTAssertEqual(h.transport.requestCount, 2, "the scheduler never resumed")
        XCTAssertEqual(result.itemsWithImages.count, 2)
        XCTAssertEqual(progress.completedUnitCount, 2)
    }

    /// **AC7b — a *system*-initiated `fetchContents` does not freeze the scheduler.**
    ///
    /// Without this, R14's freeze is satisfiable by an implementation that halts on any fetch at
    /// all, which would stall previews for the whole of a background fill: the system fetches
    /// constantly, and a scheduler that yields to all of them never runs. `isSystemRequest` is valid
    /// on `fetchContents` only, which is why the distinction is available here and nowhere else —
    /// `ContentFetcher` counts non-system fetches only, so a system fetch leaves this count at zero.
    func testASystemInitiatedFetchDoesNotFreezeTheScheduler() throws {
        let h = try makeHarness()
        defer { h.tearDown() }

        // A live system fetch, through the real counter SCR-0006 vends.
        let collaborator = RecordingContentCollaborator()
        let staging = h.storeDirectory.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let fetcher = ContentFetcher(
            domainId: ThumbnailFixtures.domainId,
            domainIdentifier: ThumbnailFixtures.domainIdentifier,
            store: h.store,
            transport: collaborator,
            accessToken: { _ in "token" },
            stagingDirectory: { staging },
            log: FetchLog(sink: CapturingLogSink())
        )
        let fetched = expectation(description: "system fetch")
        _ = fetcher.fetch(
            itemIdentifier: NSFileProviderItemIdentifier(ThumbnailFixtures.identifier("fresh")),
            requestedVersion: nil,
            isSystemRequest: true,
            completionHandler: { _, _, _ in fetched.fulfill() }
        )
        wait(for: [fetched], timeout: 10)
        XCTAssertEqual(
            fetcher.interactiveFetchesInFlight,
            0,
            "a system request was counted as interactive — previews would stall on every fill"
        )

        // A scheduler reading that counter admits normally.
        let systemAware = ThumbnailScheduler(
            label: "thumbnails",
            configuration: h.configuration,
            transport: h.transport,
            interactiveFetches: fetcher,
            sleeper: h.sleeper
        )
        let service = ThumbnailService(
            domainId: ThumbnailFixtures.domainId,
            domainIdentifier: ThumbnailFixtures.domainIdentifier,
            store: h.store,
            drive: h.drive,
            cache: h.cache,
            scheduler: systemAware,
            tokens: h.tokens,
            metadataRecorder: h.recorder,
            configuration: h.configuration
        )
        let (_, result) = runBatch(
            service,
            identifiers: [ThumbnailFixtures.identifier("fresh")]
        )

        XCTAssertEqual(result.itemsWithImages.count, 1, "a system fetch froze the scheduler")
        XCTAssertEqual(systemAware.snapshot.admissionsDeferredForDownloads, 0)
    }

    /// AC8 — a 429 with `Retry-After` delays the next thumbnail request by at least that interval,
    /// and raises no user-visible error state. There is **no error-state collaborator in this
    /// module at all**, which is the structural form of "emits no event on it": nothing here could.
    func testARateLimitDelaysTheNextRequestByAtLeastRetryAfter() throws {
        let transport = ScriptedThumbnailTransport()
        transport.responses = [
            ThumbnailFixtures.allowedLink: [.status(429, retryAfter: 12), .image()]
        ]
        // A clock the sleeper advances, so a 12-second backoff is asserted rather than waited for.
        let clock = ThumbnailClock()
        let sleeper = ThumbnailSleeper(clock: clock)
        let h = try ThumbnailHarness.make(
            rows: [
                ThumbnailFixtures.row(
                    fileId: "limited",
                    thumbnailLink: ThumbnailFixtures.allowedLink,
                    thumbnailVersion: "1",
                    hasThumbnail: true
                )
            ],
            transport: transport,
            clock: clock,
            sleeper: sleeper
        )
        defer { h.tearDown() }

        let (_, result) = runBatch(
            h.service,
            identifiers: [ThumbnailFixtures.identifier("limited")]
        )

        XCTAssertEqual(result.itemsWithImages.count, 1, "the retry after backoff never happened")
        XCTAssertEqual(h.scheduler.snapshot.rateLimitBackoffs, 1)
        // The sleeper recorded a wait of at least the Retry-After. Asserted against the header
        // value rather than a literal ladder, because the ladder is configuration (A4).
        XCTAssertTrue(
            h.sleeper.intervals.contains { $0 >= 12 },
            "the next request was not delayed by at least Retry-After; slept \(h.sleeper.intervals)"
        )
    }

    /// R17 — the backoff is the thumbnail scheduler's alone. A second scheduler standing in for the
    /// content path admits immediately while the first is held off.
    func testARateLimitDoesNotTouchAnotherScheduler() throws {
        let thumbnails = ThumbnailScheduler(
            label: "thumbnails",
            transport: ScriptedThumbnailTransport(),
            sleeper: ThumbnailSleeper()
        )
        let content = ThumbnailScheduler(
            label: "content",
            transport: ScriptedThumbnailTransport(),
            sleeper: ThumbnailSleeper()
        )
        thumbnails.noteRateLimited(retryAfter: 30)

        XCTAssertNotNil(thumbnails.admittingNoEarlierThan)
        XCTAssertNil(content.admittingNoEarlierThan, "a 429 paused the content scheduler")
    }
}
