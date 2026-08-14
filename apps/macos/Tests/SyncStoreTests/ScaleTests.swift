import Foundation
import XCTest

@testable import SyncStore

/// AC8 — a 100,000-item domain reads in bounded pages, quickly, without the store's own footprint
/// growing without bound (R19).
///
/// Both numbers are **product-set targets on the reference machine named in the R1 spike verdict**,
/// not platform guarantees: `openai-gpt56.md` §1.13 returns INSUFFICIENT_EVIDENCE for any published
/// File Provider memory limit or callback deadline. Measurements are printed so a regression reads
/// as a number.
final class ScaleTests: StoreTestCase {
    private let itemCount = 100_000
    private let pageSize = 1_000
    private let pageDeadlineSeconds = 0.050
    private let residentCeilingBytes: Int64 = 100 * 1024 * 1024

    func testEnumerationPageAndFootprintAtOneHundredThousandItems() throws {
        // Seeding runs in the fixture process so the memory measurement below is not polluted by
        // the allocations that built the store.
        let seed = try StoreTestSupport.runHelper(
            ["seed-items", directory.path, TestData.domain, String(itemCount)],
            timeout: 600
        )
        XCTAssertEqual(seed.status, 0, "seeding failed: \(seed.output)")
        XCTAssertTrue(seed.output.contains("seeded=\(itemCount)"), seed.output)

        let fixture = try makeFixture()
        defer { fixture.close() }
        XCTAssertEqual(try fixture.hostStore.itemCount(domainId: TestData.domain), itemCount)

        // Median of 5 runs after one discarded warm-up, on a store built by the test.
        _ = try fixture.hostStore.itemPage(
            domainId: TestData.domain,
            parentId: nil,
            after: nil,
            limit: pageSize
        )

        var durations: [TimeInterval] = []
        var cursor: String?
        for _ in 0..<5 {
            let started = Date()
            let page = try fixture.hostStore.itemPage(
                domainId: TestData.domain,
                parentId: nil,
                after: cursor,
                limit: pageSize
            )
            durations.append(Date().timeIntervalSince(started))
            XCTAssertEqual(page.count, pageSize, "a page must be full at this row count")
            cursor = page.last?.fileId
        }

        let median = durations.sorted()[durations.count / 2]
        print(
            "AC8 page timings (s): \(durations.map { String(format: "%.4f", $0) }) median \(String(format: "%.4f", median))"
        )
        XCTAssertLessThan(
            median,
            pageDeadlineSeconds,
            "a 1,000-row page must return in under 50 ms (AC8); median was \(median) s"
        )

        // Resident memory attributable to the store: the delta between a helper run that loads it
        // and one that does not, so the harness's own footprint is excluded.
        let baseline = try StoreTestSupport.runHelper(["rss-baseline", directory.path])
        XCTAssertEqual(baseline.status, 0, baseline.output)
        let loaded = try StoreTestSupport.runHelper(["rss-read", directory.path, TestData.domain])
        XCTAssertEqual(loaded.status, 0, loaded.output)

        let baselineBytes = try XCTUnwrap(Self.peakResidentBytes(in: baseline.output))
        let loadedBytes = try XCTUnwrap(Self.peakResidentBytes(in: loaded.output))
        let delta = loadedBytes - baselineBytes

        print(
            "AC8 peak RSS: baseline \(baselineBytes) B, with store \(loadedBytes) B, delta \(delta) B"
        )
        XCTAssertTrue(
            loaded.output.contains("rows=10000"),
            "the loaded run must actually have paged through rows: \(loaded.output)"
        )
        XCTAssertLessThan(
            delta,
            residentCeilingBytes,
            "resident memory attributable to the store must stay under 100 MB (AC8)"
        )
    }

    /// R19 in the small: paging covers the whole set exactly once, with no unbounded API to reach
    /// for instead.
    func testPagingCoversEveryRowExactlyOnce() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let rows = 2_500
        try fixture.extensionStore.upsertItems(
            (0..<rows).map { TestData.item(fileId: String(format: "file-%05d", $0)) }
        )

        var seen: [String] = []
        var cursor: String?
        while true {
            let page = try fixture.hostStore.itemPage(
                domainId: TestData.domain,
                parentId: nil,
                after: cursor,
                limit: 500
            )
            if page.isEmpty { break }
            seen.append(contentsOf: page.map(\.fileId))
            cursor = page.last?.fileId
        }

        XCTAssertEqual(seen.count, rows)
        XCTAssertEqual(Set(seen).count, rows, "no row may be returned twice across pages")
        XCTAssertEqual(seen, seen.sorted(), "pages must come back in the ordering key's order")
    }

    private static func peakResidentBytes(in output: String) -> Int64? {
        guard let range = output.range(of: "peakResidentBytes=") else { return nil }
        let digits = output[range.upperBound...].prefix { $0.isNumber }
        return Int64(digits)
    }
}
