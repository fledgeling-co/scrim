import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC4, AC5, AC17 and AC19 at the value level — the bounds that keep the extension process alive
/// and the enumeration going.
final class SearchPageTests: XCTestCase {
    // MARK: - AC17 — the pageSize table

    func testThePageSizeIsTheMinimumOfTheThreeBoundsWithANonPositiveHintDropped() {
        let cases: [(maximum: Int, desired: Int, expected: Int, why: String)] = [
            (50, 20, 20, "the hint is the smallest bound"),
            (10, 200, 10, "the observer's bound is the smallest"),
            (5_000, 4_000, 1_000, "Drive's own maximum caps both"),
            (
                50, 0,
                50,
                """
                a desiredNumberOfResults of 0 means *no hint*, so it is dropped from the min \
                entirely. Flooring it to 1 makes every search a one-row page at 100 quota units a \
                row — the reading this criterion supersedes
                """
            ),
            (50, -1, 50, "a negative hint is no hint, for the same reason"),
            (200, 0, 200, "no hint again, with a larger observer bound"),
            (0, 0, 1, "the result is floored at 1 because Drive rejects a non-positive pageSize"),
            (-5, -5, 1, "same floor, from the other direction"),
        ]
        for entry in cases {
            XCTAssertEqual(
                SearchPage.drivePageSize(
                    maximumResultsPerPage: entry.maximum,
                    desiredNumberOfResults: entry.desired
                ),
                entry.expected,
                "max=\(entry.maximum) desired=\(entry.desired): \(entry.why)"
            )
        }
    }

    func testDriveMaximumPageSizeIsOneThousand() {
        XCTAssertEqual(SearchPage.driveMaxPageSize, 1_000)
    }

    // MARK: - AC4 — the crash bound, as slicing

    func testNoDeliveryBatchExceedsTheObserverBound() {
        let results = Array(1...50)
        let batches = SearchPage.deliveryBatches(results, maximumResultsPerPage: 10)

        XCTAssertEqual(batches.count, 5)
        for batch in batches {
            XCTAssertLessThanOrEqual(
                batch.count,
                10,
                """
                exceeding maximumNumberOfResultsPerPage in a single page enumeration crashes the \
                extension process (NSFileProviderSearch.h). A test asserting only that 50 results \
                arrived passes on one 50-row call — the call that takes the provider down.
                """
            )
        }
        XCTAssertEqual(batches.flatMap { $0 }, results, "slicing must not lose or reorder a result")
    }

    func testAnObserverBoundOfZeroYieldsNoDeliveryAtAll() {
        XCTAssertEqual(
            SearchPage.deliveryBatches(Array(1...5), maximumResultsPerPage: 0),
            [],
            "any non-empty delivery to an observer advertising a bound of zero is the documented crash"
        )
        XCTAssertEqual(SearchPage.deliveryBatches(Array(1...5), maximumResultsPerPage: -3), [])
        XCTAssertEqual(SearchPage.deliveryBatches([Int](), maximumResultsPerPage: 10), [])
    }

    func testAPageSmallerThanTheBoundIsOneBatch() {
        XCTAssertEqual(
            SearchPage.deliveryBatches([1, 2, 3], maximumResultsPerPage: 10),
            [[1, 2, 3]]
        )
    }

    // MARK: - AC5 / AC19 — the 500-byte page, and the one path that ends a search

    func testAShortTokenTravelsInsideThePageAndALongOneSpillsToTheStore() throws {
        let made = try SearchFixtures.makeStore()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
        }

        let short = String(repeating: "a", count: 400)
        guard
            case let .page(shortPage) = SearchPageCursor.encode(
                driveToken: short,
                domainId: SearchFixtures.domainId,
                store: made.store
            )
        else { return XCTFail("a 400-byte token must encode") }
        XCTAssertLessThanOrEqual(shortPage.count, PageCursor.pageByteLimit)
        XCTAssertEqual(
            SearchPageCursor.driveToken(
                from: shortPage,
                domainId: SearchFixtures.domainId,
                store: made.store
            ),
            short,
            "a token that fits travels inside the page unchanged"
        )

        let long = String(repeating: "b", count: 900)
        guard
            case let .page(longPage) = SearchPageCursor.encode(
                driveToken: long,
                domainId: SearchFixtures.domainId,
                store: made.store
            )
        else { return XCTFail("a 900-byte token must still produce a page") }
        XCTAssertLessThanOrEqual(
            longPage.count,
            PageCursor.pageByteLimit,
            "an oversized page does not error — it silently interrupts the enumeration"
        )
        XCTAssertEqual(
            SearchPageCursor.driveToken(
                from: longPage,
                domainId: SearchFixtures.domainId,
                store: made.store
            ),
            long,
            """
            a long token must still resume the search through the store spill. Ending the \
            enumeration because a token happens to be long stops search after page one for a \
            reason the user cannot see or influence.
            """
        )
    }

    func testTheSystemsOwnInitialPageMeansStartFromTheBeginning() throws {
        let made = try SearchFixtures.makeStore()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
        }
        XCTAssertNil(
            SearchPageCursor.driveToken(
                from: nil,
                domainId: SearchFixtures.domainId,
                store: made.store
            )
        )
        XCTAssertNil(
            SearchPageCursor.driveToken(
                from: Data("NSFileProviderInitialPageSortedByName".utf8),
                domainId: SearchFixtures.domainId,
                store: made.store
            ),
            "the system's own first page carries its sort constants, not our encoding"
        )
    }

    /// R25 — a spill that cannot be persisted is the only path that ends a healthy search, and it
    /// must be distinguishable from a search that simply finished.
    func testAStoreThatRefusesTheSpillReportsItRatherThanReturningAPage() throws {
        let made = try SearchFixtures.makeStore()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
        }
        let host = try HostStore.open(
            locator: DirectoryAppGroupLocator(directory: made.directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        defer { host.close() }
        // A tombstoned domain is the reachable way to make a sync-state write fail.
        try host.purgeDomain(SearchFixtures.domainId)

        XCTAssertEqual(
            SearchPageCursor.encode(
                driveToken: String(repeating: "c", count: 900),
                domainId: SearchFixtures.domainId,
                store: made.store
            ),
            .couldNotPersist
        )
        // The control: a token short enough to travel inside the page never touches the store, so
        // it still produces a page even here. Without this the assertion above would also pass on
        // an implementation that gave up on every token.
        guard
            case .page = SearchPageCursor.encode(
                driveToken: "short",
                domainId: SearchFixtures.domainId,
                store: made.store
            )
        else { return XCTFail("a short token needs no store write and must still page") }
    }
}
