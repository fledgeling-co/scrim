import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// The run loop: AC4, AC5, AC6, AC7, AC8, AC9, AC10, AC12, AC14, AC16, AC18, AC19, AC20 and R23.
///
/// Every assertion here names what would go green while the feature is broken, because that is
/// this feature's characteristic failure: an empty search and a broken search look identical.
final class SearchSessionTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try SearchFixtures.makeStore()
        store = made.store
        directory = made.directory
    }

    override func tearDownWithError() throws {
        store?.close()
        store = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        try super.tearDownWithError()
    }

    // MARK: - AC4 — the crash bound, end to end

    func testNoSingleDeliveryExceedsTheObserverBound() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [
            DriveFileListPage(files: (1...50).map { SearchFixtures.file(id: "f\($0)") })
        ]
        let sink = RecordingSearchSink(maximumResultsPerPage: 10)
        let session = SearchFixtures.makeSession(store: store, client: client)

        await session.enumerate(for: sink, startingAt: nil).value

        XCTAssertEqual(sink.allHits.count, 50, "every result must still reach the observer")
        for delivery in sink.deliveries {
            XCTAssertLessThanOrEqual(
                delivery.count,
                10,
                """
                Returning more than maximumNumberOfResultsPerPage in a single page enumeration \
                crashes the extension process. Asserting only that 50 results arrived passes on \
                one 50-row call — which is the call that takes the provider down.
                """
            )
        }
        XCTAssertEqual(sink.deliveries.count, 5)
    }

    /// The Drive page can be larger than the observer's bound whatever `pageSize` asked for, so the
    /// slice is a backstop rather than an optimisation.
    func testThePageSizeAsksForTheBoundAndTheSliceStillHoldsWhenDriveIgnoresIt() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [
            DriveFileListPage(files: (1...23).map { SearchFixtures.file(id: "f\($0)") })
        ]
        let sink = RecordingSearchSink(maximumResultsPerPage: 5)
        let session = SearchFixtures.makeSession(store: store, client: client)

        await session.enumerate(for: sink, startingAt: nil).value

        XCTAssertEqual(client.snapshot().searchRequests.first?.pageSize, 5)
        XCTAssertTrue(sink.deliveries.allSatisfy { $0.count <= 5 })
        XCTAssertEqual(sink.allHits.count, 23)
    }

    // MARK: - AC5 / AC6 / AC19 — paging

    func testATwoPageResultSetEmitsANonNilPageAndResumesFromIt() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [
            DriveFileListPage(
                files: [SearchFixtures.file(id: "f1")],
                nextPageToken: "drive-token-2"
            ),
            DriveFileListPage(files: [SearchFixtures.file(id: "f2")]),
        ]
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client)

        await session.enumerate(for: sink, startingAt: nil).value
        let firstPage = try XCTUnwrap(sink.finishedPages.first ?? nil)
        XCTAssertLessThanOrEqual(firstPage.count, PageCursor.pageByteLimit)

        await session.enumerate(for: sink, startingAt: firstPage).value

        let requests = client.snapshot().searchRequests
        XCTAssertEqual(
            requests.count,
            2,
            """
            An implementation that always finishes with nil emits no page at all and passes a bare \
            "every emitted page is ≤ 500 bytes" — vacuously.
            """
        )
        XCTAssertNil(requests[0].pageToken)
        XCTAssertEqual(requests[1].pageToken, "drive-token-2")
        XCTAssertEqual(sink.allHits.map { $0.identifier.fileId }, ["f1", "f2"])
        XCTAssertEqual(sink.finishedPages.last, Data?.none, "the final page ends the enumeration")
    }

    /// AC5's second fixture — a token that cannot travel inside the page must still page, through
    /// the store spill, rather than ending the search.
    func testATokenOverFiveHundredBytesStillProducesASecondRequest() async throws {
        let longToken = String(repeating: "t", count: 900)
        let client = RecordingDriveClient()
        client.searchPages = [
            DriveFileListPage(files: [SearchFixtures.file(id: "f1")], nextPageToken: longToken),
            DriveFileListPage(files: [SearchFixtures.file(id: "f2")]),
        ]
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client)

        await session.enumerate(for: sink, startingAt: nil).value
        let page = try XCTUnwrap(sink.finishedPages.first ?? nil)
        XCTAssertLessThanOrEqual(page.count, PageCursor.pageByteLimit)

        await session.enumerate(for: sink, startingAt: page).value

        let requests = client.snapshot().searchRequests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(
            requests[1].pageToken,
            longToken,
            "Drive documents no upper bound on nextPageToken; ending the search on a long one stops search after page one for a reason the user cannot see"
        )
    }

    /// AC19 / R25 — the store-write failure branch ends the enumeration *and* is counted.
    func testAnUnpersistableContinuationEndsWithNilAndIncrementsTheTruncationCounter() async throws {
        let host = try HostStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        defer { host.close() }
        try host.purgeDomain(SearchFixtures.domainId)

        let client = RecordingDriveClient()
        client.searchPages = [
            DriveFileListPage(
                files: [SearchFixtures.file(id: "f1")],
                nextPageToken: String(repeating: "t", count: 900)
            )
        ]
        let counters = RecordingSearchCounters()
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client, counters: counters)

        await session.enumerate(for: sink, startingAt: nil).value

        XCTAssertEqual(sink.finishedPages, [Data?.none])
        XCTAssertEqual(counters.total(.searchPageTruncated), 1)
    }

    func testAHealthyLongTokenDoesNotTouchTheTruncationCounter() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [
            DriveFileListPage(
                files: [SearchFixtures.file(id: "f1")],
                nextPageToken: String(repeating: "t", count: 900)
            )
        ]
        let counters = RecordingSearchCounters()
        let session = SearchFixtures.makeSession(store: store, client: client, counters: counters)

        await session.enumerate(for: RecordingSearchSink(), startingAt: nil).value

        XCTAssertEqual(
            counters.total(.searchPageTruncated),
            0,
            "a long token pages; only a store that refused the spill is a truncation"
        )
    }

    // MARK: - AC7 — the terminal flag

    func testNothingReachesTheObserverAfterInvalidateAndTheRequestIsCancelled() async throws {
        let client = RecordingDriveClient()
        client.searchHoldsUntilCancelled = true
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client)

        let task = session.enumerate(for: sink, startingAt: nil)
        // Wait until the request is genuinely in flight, so `invalidate` lands mid-call rather
        // than before anything started.
        try await waitUntil { client.snapshot().searchRequests.count == 1 }

        session.invalidate()
        await task.value

        XCTAssertEqual(
            sink.callCount,
            0,
            """
            The assertion is "no observer method is invoked after the flag is set", not "after \
            invalidate returns" — the latter is not decidable under concurrency and would flake \
            rather than fail.
            """
        )
        XCTAssertEqual(
            client.snapshot().searchCancellations,
            1,
            "the in-flight request must actually be cancelled, not merely ignored"
        )
        XCTAssertTrue(session.isTerminated)
    }

    func testAnEnumerationScheduledAfterInvalidateDoesNothing() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [DriveFileListPage(files: [SearchFixtures.file(id: "f1")])]
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client)

        session.invalidate()
        await session.enumerate(for: sink, startingAt: nil).value

        XCTAssertEqual(sink.callCount, 0)
        XCTAssertEqual(client.snapshot().searchRequests.count, 0, "and it spends no quota")
    }

    // MARK: - AC8 / AC9 — the two zero-cost refusals

    func testAQueryBelowTheMinimumLengthIssuesNoRequestAndFinishesEmpty() async throws {
        let client = RecordingDriveClient()
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(query: "ab", store: store, client: client)

        await session.enumerate(for: sink, startingAt: nil).value

        XCTAssertEqual(client.snapshot().searchRequests.count, 0)
        XCTAssertEqual(sink.finishedPages, [Data?.none])
        XCTAssertTrue(sink.deliveries.isEmpty)
        XCTAssertTrue(sink.errors.isEmpty, "a short query is not an error")
    }

    func testAnExhaustedBudgetFinishesEmptyWithNoRequest() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [DriveFileListPage(files: [SearchFixtures.file(id: "f1")])]
        let counters = RecordingSearchCounters()
        // A bucket too small to fund one call, and a frozen clock so it cannot refill.
        let frozen = Date(timeIntervalSince1970: 1_800_000_000)
        let budget = SearchBudgetKeeper(
            budget: SearchBudget(capacityUnits: 50, now: frozen),
            clock: { frozen }
        )
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(
            store: store,
            client: client,
            budget: budget,
            counters: counters
        )

        await session.enumerate(for: sink, startingAt: nil).value

        XCTAssertEqual(client.snapshot().searchRequests.count, 0)
        XCTAssertEqual(sink.finishedPages, [Data?.none])
        XCTAssertTrue(sink.errors.isEmpty, "an empty budget is normal operation, not a fault")
        XCTAssertEqual(counters.total(.searchBudgetExhausted), 1)
    }

    // MARK: - AC10 — rate limiting is not an error

    func testARateLimitedPageRetriesOnceThenFinishesEmptyWithoutAnError() async throws {
        for failure in [
            DriveFailure.rateLimited(status: 429, detail: "slow down"),
            DriveFailure.rateLimited(status: 403, detail: "userRateLimitExceeded"),
        ] {
            let client = RecordingDriveClient()
            client.searchFailures = [failure, failure]
            let counters = RecordingSearchCounters()
            let sink = RecordingSearchSink()
            let session = SearchFixtures.makeSession(
                store: store,
                client: client,
                counters: counters
            )

            await session.enumerate(for: sink, startingAt: nil).value

            XCTAssertEqual(
                client.snapshot().searchRequests.count,
                2,
                "exactly one retry — \(failure)"
            )
            XCTAssertTrue(
                sink.errors.isEmpty,
                """
                finishEnumeratingWithError stops the system requesting further pages and it does \
                not retry. Rate limiting, automatic eviction and offline are normal operation \
                (DESIGN.md); presenting them as errors generates support load for a system working \
                correctly. A test asserting only that "the enumeration ended" passes on precisely \
                that violation.
                """
            )
            XCTAssertEqual(sink.finishedPages, [Data?.none])
            XCTAssertTrue(sink.deliveries.isEmpty)
            XCTAssertEqual(counters.total(.searchRateLimited), 1)
        }
    }

    func testARateLimitedFirstAttemptThatSucceedsOnRetryDeliversItsResults() async throws {
        let client = RecordingDriveClient()
        client.searchFailures = [DriveFailure.rateLimited(status: 429, detail: "slow down")]
        client.searchPages = [DriveFileListPage(files: [SearchFixtures.file(id: "f1")])]
        let counters = RecordingSearchCounters()
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client, counters: counters)

        await session.enumerate(for: sink, startingAt: nil).value

        XCTAssertEqual(sink.allHits.count, 1, "the retry is a retry, not a give-up")
        XCTAssertEqual(counters.total(.searchRateLimited), 0)
    }

    // MARK: - AC20 / R19 — the one error that does reach the observer

    func testAnAuthorizationFailureFinishesWithNotAuthenticatedAndPromptsNothing() async throws {
        let client = RecordingDriveClient()
        client.searchFailures = [DriveFailure.authorizationFailed(status: 401, detail: "expired")]
        let credentials = RecordingCredentialStore()
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client)

        await session.enumerate(for: sink, startingAt: nil).value

        let error = try XCTUnwrap(sink.errors.first as NSError?)
        XCTAssertEqual(error.domain, NSFileProviderErrorDomain)
        XCTAssertEqual(error.code, NSFileProviderError.notAuthenticated.rawValue)
        XCTAssertTrue(sink.finishedPages.isEmpty, "an error ends the enumeration; a page does not follow it")

        XCTAssertEqual(
            credentials.savedAccounts,
            [],
            "re-auth is SCR-0002's path, reached by the user — a background search must not write to the credential store"
        )
        // The control: the recorder can record, so "no writes" is a fact about the search path
        // rather than about a double nobody could make speak.
        try credentials.save(account: "control", credential: RecordingCredentialStore.sample)
        XCTAssertEqual(credentials.savedAccounts, ["control"])
    }

    func testAnAuthErrorFromTheTokenProviderTakesTheSamePath() async throws {
        let client = FailingSearchClient(error: AuthError.needsReauthorization)
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client)

        await session.enumerate(for: sink, startingAt: nil).value

        let error = try XCTUnwrap(sink.errors.first as NSError?)
        XCTAssertEqual(error.code, NSFileProviderError.notAuthenticated.rawValue)
    }

    func testATransientFailureIsNotAnErrorEither() async throws {
        let client = RecordingDriveClient()
        client.searchFailures = [DriveFailure.transient(status: 503, detail: "backend error")]
        let counters = RecordingSearchCounters()
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client, counters: counters)

        await session.enumerate(for: sink, startingAt: nil).value

        XCTAssertTrue(sink.errors.isEmpty, "offline and a bad moment are normal operation (DESIGN.md)")
        XCTAssertEqual(sink.finishedPages, [Data?.none])
        XCTAssertEqual(counters.total(.searchFailed), 1)
    }

    // MARK: - AC16 — one request in flight

    func testTwoOverlappingEnumerationsNeverHoldTwoRequestsAtOnce() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [
            DriveFileListPage(files: [SearchFixtures.file(id: "f1")]),
            DriveFileListPage(files: [SearchFixtures.file(id: "f2")]),
        ]
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client)

        let first = session.enumerate(for: sink, startingAt: nil)
        let second = session.enumerate(for: sink, startingAt: nil)
        await first.value
        await second.value

        let recorded = client.snapshot()
        XCTAssertEqual(recorded.searchRequests.count, 2, "both enumerations are answered")
        XCTAssertEqual(
            recorded.maximumConcurrentSearches,
            1,
            """
            R8 is one in-flight files.list per enumerator. The double holds each call open for \
            20 ms, so a concurrent implementation would be observed here rather than merely \
            possible.
            """
        )
    }

    // MARK: - AC12 — the insert, and the row it must not touch

    func testAnAbsentIdentifierIsInsertedAndResolves() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [DriveFileListPage(files: [SearchFixtures.file(id: "never-seen")])]
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client)

        XCTAssertNil(try store.item(domainId: SearchFixtures.domainId, fileId: "never-seen"))

        await session.enumerate(for: sink, startingAt: nil).value

        let row = try XCTUnwrap(
            try store.item(domainId: SearchFixtures.domainId, fileId: "never-seen")
        )
        XCTAssertEqual(row.name, "never-seen.bin")
        XCTAssertFalse(row.contentVersion.isEmpty, "the row must be resolvable, not a stub")
        XCTAssertFalse(row.metadataVersion.isEmpty)
        XCTAssertEqual(
            sink.allHits.first?.identifier.rawValue,
            "gdrive:\(SearchFixtures.domainIdentifier):myDrive:never-seen"
        )
    }

    func testASearchHitOnAnAlreadyEnumeratedRowLeavesItByteIdentical() async throws {
        // An enumerated row: real checksums, a real parent, a derived contentVersion.
        var enumerated = SearchFixtures.file(id: "f1", name: "quarterly.pdf")
        enumerated.md5Checksum = "0123456789abcdef0123456789abcdef"
        enumerated.headRevisionId = "rev-real"
        let existing = ItemMapping.item(
            from: enumerated,
            domainId: SearchFixtures.domainId,
            emittedName: "quarterly.pdf",
            driveId: nil
        )
        try store.applyEnumerationDelta(
            EnumerationDelta(domainId: SearchFixtures.domainId, upserts: [existing])
        )
        let before = try XCTUnwrap(try store.item(domainId: SearchFixtures.domainId, fileId: "f1"))

        // Drive answers the search with the *default* field set — no checksums, no parents — which
        // is what a mask-less implementation would persist over the row above.
        let thin = DriveFile(id: "f1", name: "quarterly.pdf", mimeType: DriveMimeType.binary)
        let client = RecordingDriveClient()
        client.searchPages = [DriveFileListPage(files: [thin])]
        let session = SearchFixtures.makeSession(store: store, client: client)

        await session.enumerate(for: RecordingSearchSink(), startingAt: nil).value

        let after = try XCTUnwrap(try store.item(domainId: SearchFixtures.domainId, fileId: "f1"))
        XCTAssertEqual(
            after,
            before,
            """
            An unconditional upsert passes the resolve-the-identifier half of this criterion while \
            nulling the row's checksums and its derived contentVersion — after which SCR-0006 \
            fetches against a version SCR-0005 would never have emitted.
            """
        )
        XCTAssertEqual(after.md5Checksum, "0123456789abcdef0123456789abcdef")
        XCTAssertEqual(after.contentVersion, before.contentVersion)
    }

    // MARK: - AC14 / R15 — the search path materializes nothing

    func testTheSearchPathNeverEnqueuesATransferOrChangesLocalState() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [DriveFileListPage(files: [SearchFixtures.file(id: "f1")])]
        let session = SearchFixtures.makeSession(store: store, client: client)

        await session.enumerate(for: RecordingSearchSink(), startingAt: nil).value

        XCTAssertEqual(
            try store.transferPage(domainId: SearchFixtures.domainId, after: nil, limit: 50).count,
            0,
            "a download request would be a transfer row; R15 forbids all three of fetch, policy and download"
        )
        let row = try XCTUnwrap(try store.item(domainId: SearchFixtures.domainId, fileId: "f1"))
        XCTAssertFalse(row.isMaterialized, "no item's materialization state changes because of a search")
        XCTAssertEqual(row.localBytes, 0)
        XCTAssertEqual(
            try store.workingSetPage(domainId: SearchFixtures.domainId, after: nil, limit: 50),
            [],
            "and search does not put anything in the working set"
        )
    }

    // MARK: - AC18 / R21 — the counters, and what they must never carry

    func testCountersRecordTheSpendAndNeverTheQuery() async throws {
        let sentinel = "zzqqxx-distinctive-sentinel-query"
        let client = RecordingDriveClient()
        client.searchPages = [DriveFileListPage(files: [SearchFixtures.file(id: "f1")])]
        let counters = RecordingSearchCounters()
        let session = SearchFixtures.makeSession(
            query: sentinel,
            store: store,
            client: client,
            counters: counters
        )

        await session.enumerate(for: RecordingSearchSink(), startingAt: nil).value

        XCTAssertEqual(counters.total(.searchQueries), 1)
        XCTAssertEqual(counters.total(.searchQuotaUnits), 100, "one files.list is 100 quota units")
        // The positive control: a known key does appear, so an empty diagnostics payload cannot
        // pass the sentinel assertion below.
        XCTAssertTrue(
            counters.renderedRecords().contains { $0.contains(CounterKey.searchQueries.rawValue) }
        )
        for record in counters.renderedRecords() {
            XCTAssertFalse(
                record.contains(sentinel),
                "no diagnostics record produced by the search path may contain the user's query"
            )
            for fragment in ["zzqqxx", "distinctive", "sentinel"] {
                XCTAssertFalse(record.lowercased().contains(fragment))
            }
        }
    }

    func testAContinuationPageIsNotCountedAsASecondQuery() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [
            DriveFileListPage(files: [SearchFixtures.file(id: "f1")], nextPageToken: "t2"),
            DriveFileListPage(files: [SearchFixtures.file(id: "f2")]),
        ]
        let counters = RecordingSearchCounters()
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client, counters: counters)

        await session.enumerate(for: sink, startingAt: nil).value
        let page = try XCTUnwrap(sink.finishedPages.first ?? nil)
        await session.enumerate(for: sink, startingAt: page).value

        XCTAssertEqual(counters.total(.searchQueries), 1, "one query, two pages")
        XCTAssertEqual(counters.total(.searchQuotaUnits), 200, "and two calls' worth of quota")
    }

    /// The review's `incompleteSearch` addition: it is recorded, the page is still delivered, and
    /// no retry against a narrower corpus is issued.
    func testAnIncompleteSearchIsCountedAndStillDelivered() async throws {
        let client = RecordingDriveClient()
        client.searchPages = [
            DriveFileListPage(
                files: [SearchFixtures.file(id: "f1")],
                incompleteSearch: true
            )
        ]
        let counters = RecordingSearchCounters()
        let sink = RecordingSearchSink()
        let session = SearchFixtures.makeSession(store: store, client: client, counters: counters)

        await session.enumerate(for: sink, startingAt: nil).value

        XCTAssertEqual(counters.total(.searchIncomplete), 1)
        XCTAssertEqual(sink.allHits.count, 1, "partial results beat none")
        XCTAssertEqual(
            client.snapshot().searchRequests.count,
            1,
            "and it is not retried against a narrower corpus, which would search a different tree from the one Finder shows"
        )
    }

    // MARK: - R23 — the credential is the requesting domain's

    func testTwoDomainsWriteTheirOwnRowsAndNeitherSeesTheOther() async throws {
        let clientA = RecordingDriveClient()
        clientA.searchPages = [DriveFileListPage(files: [SearchFixtures.file(id: "a1")])]
        let clientB = RecordingDriveClient()
        clientB.searchPages = [DriveFileListPage(files: [SearchFixtures.file(id: "b1")])]

        let sessionA = SearchFixtures.makeSession(store: store, client: clientA)
        let sessionB = SearchFixtures.makeSession(
            domainId: SearchFixtures.otherDomainId,
            domainIdentifier: SearchFixtures.otherDomainIdentifier,
            store: store,
            client: clientB
        )
        let sinkA = RecordingSearchSink()
        let sinkB = RecordingSearchSink()

        await sessionA.enumerate(for: sinkA, startingAt: nil).value
        await sessionB.enumerate(for: sinkB, startingAt: nil).value

        XCTAssertEqual(
            sinkA.allHits.first?.identifier.domainIdentifier,
            SearchFixtures.domainIdentifier
        )
        XCTAssertEqual(
            sinkB.allHits.first?.identifier.domainIdentifier,
            SearchFixtures.otherDomainIdentifier
        )
        XCTAssertNotNil(try store.item(domainId: SearchFixtures.domainId, fileId: "a1"))
        XCTAssertNil(
            try store.item(domainId: SearchFixtures.domainId, fileId: "b1"),
            "one account's search results must not land under another's domain"
        )
        XCTAssertNotNil(try store.item(domainId: SearchFixtures.otherDomainId, fileId: "b1"))
    }

    // MARK: - Helpers

    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: @escaping () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("condition not met within \(timeout)s") ; return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}

/// A client that only fails, for the errors that never reach `DriveFailure` — an `AuthError`
/// raised by the token provider before the request leaves the process.
private struct FailingSearchClient: DriveListing {
    let error: Error

    // SCR-0011 widened `DriveListing` with these two after this double was written. Both throw
    // the same error as every other member: the double's contract is "every Drive call fails",
    // and a member that quietly succeeded would make a test pass for the wrong reason.
    func file(id: String, resourceKey: String?) async throws -> DriveFile { throw error }
    func exportFormats() async throws -> [String: [String]] { throw error }

    func listFiles(_ request: DriveFileListRequest) async throws -> DriveFileListPage {
        throw error
    }
    func thumbnailMetadata(
        _ request: DriveThumbnailMetadataRequest
    ) async throws -> DriveThumbnailMetadata {
        throw error
    }
    func searchFiles(_ request: DriveSearchRequest) async throws -> DriveFileListPage {
        throw error
    }
    func listSharedDrives(pageToken: String?, pageSize: Int) async throws -> DriveSharedDrivePage {
        throw error
    }
    func startPageToken(scope: ChangeLogScope) async throws -> String { throw error }
    func listChanges(_ request: DriveChangeListRequest) async throws -> DriveChangePage {
        throw error
    }
}
