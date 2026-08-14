import Foundation
import XCTest

@testable import SyncStore

/// AC10 — error rows carry a machine-readable class that distinguishes a genuine fault from
/// normal operation, and a repeating condition is one row (R12).
///
/// Three of the four failure classes — rate limiting, automatic eviction, offline — are normal
/// operation, and presenting them as errors generates support load for a system working correctly
/// (`DESIGN.md`, Writing).
final class ErrorClassTests: StoreTestCase {
    func testNonFaultAndFaultClassesRoundTrip() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let nonFaults: [ErrorClass] = [.rateLimited, .automaticallyEvicted, .offline]
        for errorClass in nonFaults {
            let record = try fixture.extensionStore.recordError(
                domainId: TestData.domain,
                errorClass: errorClass,
                fileId: nil,
                message: "normal operation"
            )
            XCTAssertFalse(record.isFault, "\(errorClass) is normal operation, not a fault (R12)")
        }

        let fault = try fixture.extensionStore.recordError(
            domainId: TestData.domain,
            errorClass: .transferFailed,
            fileId: "file-1",
            message: "upload rejected"
        )
        XCTAssertTrue(fault.isFault)

        // Read back through the store's own API, not the objects it returned.
        let all = try fixture.hostStore.errorPage(
            domainId: TestData.domain,
            faultsOnly: false,
            after: nil,
            limit: 100
        )
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(Set(all.filter { !$0.isFault }.map(\.errorClass)), Set(nonFaults))

        let faultsOnly = try fixture.hostStore.errorPage(
            domainId: TestData.domain,
            faultsOnly: true,
            after: nil,
            limit: 100
        )
        XCTAssertEqual(faultsOnly.map(\.errorClass), [.transferFailed])
        XCTAssertEqual(faultsOnly.first?.fileId, "file-1")
    }

    /// Repeated occurrences of one condition produce a single row with an incremented count and a
    /// moved last-seen time — a UI that lists errors must not show one row per retry.
    func testRepeatedOccurrencesCoalesceIntoOneRow() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = MutableClock(start)
        let fixture = try makeFixture(clock: clock)
        defer { fixture.close() }

        let first = try fixture.extensionStore.recordError(
            domainId: TestData.domain,
            errorClass: .rateLimited,
            fileId: nil,
            message: "429, backing off"
        )
        XCTAssertEqual(first.occurrenceCount, 1)

        for step in 1...4 {
            clock.set(start.addingTimeInterval(Double(step) * 60))
            _ = try fixture.extensionStore.recordError(
                domainId: TestData.domain,
                errorClass: .rateLimited,
                fileId: nil,
                message: "429, backing off (attempt \(step))"
            )
        }

        let rows = try fixture.hostStore.errorPage(
            domainId: TestData.domain,
            faultsOnly: false,
            after: nil,
            limit: 100
        )
        XCTAssertEqual(rows.count, 1, "one condition is one row (R12)")
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.occurrenceCount, 5)
        XCTAssertEqual(row.firstSeenAt.timeIntervalSince1970, start.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertEqual(
            row.lastSeenAt.timeIntervalSince1970,
            start.addingTimeInterval(240).timeIntervalSince1970,
            accuracy: 0.01,
            "last-seen must move with the newest occurrence"
        )
        XCTAssertEqual(row.message, "429, backing off (attempt 4)")
    }

    /// The same class against different files is different conditions, and a file-less row does
    /// not collide with a file-scoped one.
    func testConditionsAreScopedByFileAndDomain() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        for fileId in ["file-1", "file-2", nil] {
            _ = try fixture.extensionStore.recordError(
                domainId: TestData.domain,
                errorClass: .transferFailed,
                fileId: fileId,
                message: "failed"
            )
        }
        _ = try fixture.extensionStore.recordError(
            domainId: TestData.otherDomain,
            errorClass: .transferFailed,
            fileId: "file-1",
            message: "failed"
        )

        XCTAssertEqual(
            try fixture.hostStore.errorPage(
                domainId: TestData.domain,
                faultsOnly: false,
                after: nil,
                limit: 100
            ).count,
            3
        )
        XCTAssertEqual(
            try fixture.hostStore.errorPage(
                domainId: TestData.otherDomain,
                faultsOnly: false,
                after: nil,
                limit: 100
            ).count,
            1
        )
    }

    func testClearingAConditionRemovesItsRow() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        _ = try fixture.extensionStore.recordError(
            domainId: TestData.domain,
            errorClass: .offline,
            fileId: nil,
            message: "no network"
        )
        try fixture.extensionStore.clearError(
            domainId: TestData.domain,
            errorClass: .offline,
            fileId: nil
        )
        XCTAssertEqual(
            try fixture.hostStore.errorPage(
                domainId: TestData.domain,
                faultsOnly: false,
                after: nil,
                limit: 100
            ),
            []
        )
    }

    /// Every class declares which side of the fault line it is on, so a UI can branch on one flag.
    func testEveryErrorClassDeclaresItsFaultStatus() {
        let nonFaults: Set<ErrorClass> = [.rateLimited, .automaticallyEvicted, .offline, .quotaPaused]
        for errorClass in ErrorClass.allCases {
            XCTAssertEqual(errorClass.isFault, !nonFaults.contains(errorClass), "\(errorClass)")
        }
    }
}
