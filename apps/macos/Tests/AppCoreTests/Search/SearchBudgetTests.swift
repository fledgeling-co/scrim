import Foundation
import XCTest

@testable import AppCore

/// R17 and A4 — the per-domain budget.
final class SearchBudgetTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testTheDefaultBudgetIsThirtyFilesListCallsAMinute() {
        XCTAssertEqual(SearchBudget.defaultCapacityUnits / SearchBudget.filesListUnits, 30)
        XCTAssertEqual(
            SearchBudget.filesListUnits,
            100,
            "a files.list is 100 quota units; the whole budget is denominated in them"
        )
    }

    func testAFullBudgetFundsExactlyItsCapacityAndThenRefusesRatherThanGoingNegative() {
        var budget = SearchBudget(now: start)
        for call in 1...30 {
            XCTAssertTrue(budget.consume(at: start), "call \(call) is inside the budget")
        }
        XCTAssertFalse(budget.consume(at: start), "the thirty-first call must be refused")
        XCTAssertEqual(
            budget.availableUnits(at: start),
            0,
            "a refused call must take nothing — a partial deduction lets a bucket that cannot fund a call still be drained by trying"
        )
    }

    func testTheBucketRefillsContinuouslyRatherThanResettingOnAMinuteBoundary() {
        var budget = SearchBudget(now: start)
        for _ in 1...30 { _ = budget.consume(at: start) }
        XCTAssertFalse(budget.consume(at: start))

        // Two seconds is 100 units at 3,000/minute — exactly one call.
        let twoSecondsLater = start.addingTimeInterval(2)
        XCTAssertTrue(budget.consume(at: twoSecondsLater))
        XCTAssertFalse(
            budget.consume(at: twoSecondsLater),
            "the refill funds one call, not a fresh full budget"
        )

        let aMinuteLater = start.addingTimeInterval(120)
        XCTAssertEqual(
            budget.availableUnits(at: aMinuteLater),
            SearchBudget.defaultCapacityUnits,
            "the refill is capped at capacity, so an idle hour is not an hour's worth of credit"
        )
    }

    func testTheKeeperSharesOneBucketAcrossEnumerators() {
        var now = start
        let keeper = SearchBudgetKeeper(
            budget: SearchBudget(capacityUnits: 200, now: start),
            clock: { now }
        )
        XCTAssertTrue(keeper.consume())
        XCTAssertTrue(keeper.consume())
        XCTAssertFalse(
            keeper.consume(),
            """
            The system hands out a fresh enumerator per query string, so a budget owned by one \
            would be a full budget again on every keystroke — which is the state it exists to \
            prevent.
            """
        )
        now = start.addingTimeInterval(60)
        XCTAssertTrue(keeper.consume(), "and it refills on the clock it was given")
    }
}
