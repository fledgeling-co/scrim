import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// The v2 counters surface (SCR-0013 R21/R25), at the store level.
///
/// Counters are the one place a diagnostics number can be recorded without an error row, so the
/// things worth asserting are: the increment composes rather than overwrites, an absent row reads
/// as zero, the key vocabulary is closed, the rows are domain-scoped, and a counter written after
/// a purge is rejected like every other sync-state write.
final class CounterTests: StoreTestCase {
    func testAnAbsentCounterReadsAsZeroAndIncrementsCompose() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let store = try XCTUnwrap(fixture.extensionStore)

        XCTAssertEqual(
            try store.counter(domainId: TestData.domain, key: .searchQueries),
            0,
            "a counter that has never been incremented is zero, not an absent value the caller has to handle"
        )

        try store.incrementCounter(domainId: TestData.domain, key: .searchQueries, by: 1)
        try store.incrementCounter(domainId: TestData.domain, key: .searchQueries, by: 1)
        try store.incrementCounter(domainId: TestData.domain, key: .searchQuotaUnits, by: 100)

        XCTAssertEqual(
            try store.counter(domainId: TestData.domain, key: .searchQueries),
            2,
            "the second increment must add to the first, not replace it — a read-modify-write here loses one process's count"
        )
        XCTAssertEqual(try store.counter(domainId: TestData.domain, key: .searchQuotaUnits), 100)
    }

    func testCountersAreScopedToOneDomain() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let store = try XCTUnwrap(fixture.extensionStore)

        try store.incrementCounter(domainId: TestData.domain, key: .searchQueries, by: 5)

        XCTAssertEqual(try store.counter(domainId: TestData.domain, key: .searchQueries), 5)
        XCTAssertEqual(
            try store.counter(domainId: TestData.otherDomain, key: .searchQueries),
            0,
            "one account's search activity must not appear under another's"
        )
    }

    func testTheCounterPageReadsBackEveryKeyThatWasWritten() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let store = try XCTUnwrap(fixture.extensionStore)

        try store.incrementCounter(domainId: TestData.domain, key: .searchQueries, by: 1)
        try store.incrementCounter(domainId: TestData.domain, key: .searchPageTruncated, by: 3)

        let page = try store.counterPage(domainId: TestData.domain, after: nil, limit: 50)
        XCTAssertEqual(
            Set(page.map { $0.key }),
            [CounterKey.searchQueries.rawValue, CounterKey.searchPageTruncated.rawValue]
        )
        XCTAssertEqual(
            page.first(where: { $0.key == CounterKey.searchPageTruncated.rawValue })?.value,
            3
        )
    }

    /// A counter row that survived `purgeDomain` would report activity for an account the user
    /// removed, and a counter *written* after the purge would recreate the row the purge deleted.
    func testACounterWrittenAfterAPurgeIsRejected() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let store = try XCTUnwrap(fixture.extensionStore)
        try store.incrementCounter(domainId: TestData.domain, key: .searchQueries, by: 1)
        try XCTUnwrap(fixture.hostStore).purgeDomain(TestData.domain)

        XCTAssertEqual(
            try store.counter(domainId: TestData.domain, key: .searchQueries),
            0,
            "the purge must have taken the counter row with it"
        )
        XCTAssertThrowsError(
            try store.incrementCounter(
                domainId: TestData.domain,
                key: .searchQueries,
                by: 1
            ),
            "a counter increment for a tombstoned domain must be rejected like every other sync-state write"
        )
        // The control: the same call for a live domain succeeds, so the rejection above is the
        // tombstone trigger rather than a broken statement.
        XCTAssertNoThrow(
            try store.incrementCounter(
                domainId: TestData.otherDomain,
                key: .searchQueries,
                by: 1
            )
        )
    }

    /// The vocabulary is closed in code. This is what makes "the user's query string never reaches
    /// diagnostics" structural: there is no write member that takes a caller-supplied string.
    func testEveryCounterKeyIsDeclaredInTheEnum() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        for key in CounterKey.allCases {
            try XCTUnwrap(fixture.extensionStore).incrementCounter(
                domainId: TestData.domain,
                key: key,
                by: 1
            )
        }
        let stored = try XCTUnwrap(fixture.extensionStore).counterPage(
            domainId: TestData.domain,
            after: nil,
            limit: 100
        )
        XCTAssertEqual(
            Set(stored.map { $0.key }),
            Set(CounterKey.allCases.map(\.rawValue)),
            "every declared key must round-trip through the column"
        )
    }
}
