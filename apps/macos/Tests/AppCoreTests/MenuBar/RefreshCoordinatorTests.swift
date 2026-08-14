import XCTest

@testable import AppCore

/// Clause 12 / A6 — the poll is the correctness path, armed unconditionally.
///
/// This is the test that would have caught the earlier draft's "there is no polling timer". The
/// store's change observation and the Darwin notification are **the same mechanism**:
/// `SyncStore.observeChanges` calls `notifier.observe`, which is
/// `CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), …)`. Delivery is on
/// the main runloop, and a blocked main thread misses wakes entirely — measured at 200 writes, zero
/// wakes. So "observer plus Darwin hint" is one lossy channel counted twice.
final class RefreshCoordinatorTests: XCTestCase {
    func testTheClockAloneCausesARereadWithTheObserverSilent() {
        let ticker = ManualTicker()
        let observer = SilentStoreObserver()
        let triggers = Recorder<RefreshTrigger>()

        let coordinator = RefreshCoordinator(
            ticker: ticker,
            observer: observer,
            interval: 30
        ) { triggers.append($0) }
        coordinator.start()

        XCTAssertEqual(ticker.scheduledInterval, 30)
        XCTAssertTrue(observer.isObserving)
        XCTAssertEqual(triggers.values, [], "arming does not itself reread")

        ticker.fire()
        XCTAssertEqual(triggers.values, [.poll], "a missed notification must not leave the status stale")
    }

    /// The poll is not a fallback for an unavailable observer — it is armed even when one exists,
    /// and armed when one does not.
    func testThePollIsArmedWithNoObserverAtAll() {
        let ticker = ManualTicker()
        let triggers = Recorder<RefreshTrigger>()
        let coordinator = RefreshCoordinator(ticker: ticker, observer: nil) { triggers.append($0) }
        coordinator.start()
        ticker.fire()
        XCTAssertEqual(triggers.values, [.poll])
    }

    func testANotificationIsAHintToRereadEarly() {
        let ticker = ManualTicker()
        let observer = SilentStoreObserver()
        let triggers = Recorder<RefreshTrigger>()
        let coordinator = RefreshCoordinator(ticker: ticker, observer: observer) {
            triggers.append($0)
        }
        coordinator.start()

        observer.deliver()
        XCTAssertEqual(triggers.values, [.storeChange])
    }

    func testPopoverPresentationForcesAReread() {
        let ticker = ManualTicker()
        let triggers = Recorder<RefreshTrigger>()
        let coordinator = RefreshCoordinator(ticker: ticker, observer: nil) { triggers.append($0) }
        coordinator.start()
        coordinator.refreshNow()
        XCTAssertEqual(triggers.values, [.presentation])
    }

    func testStartIsIdempotentAndStopCancelsBoth() {
        let ticker = ManualTicker()
        let observer = SilentStoreObserver()
        let count = Recorder<Int>()
        let coordinator = RefreshCoordinator(ticker: ticker, observer: observer) { _ in count.append(0) }
        coordinator.start()
        coordinator.start()
        ticker.fire()
        XCTAssertEqual(count.values.count, 1, "arming twice must not double every reread")

        coordinator.stop()
        XCTAssertTrue(ticker.isCancelled)
        XCTAssertFalse(observer.isObserving)
    }

    func testTheDefaultPollIntervalIsThirtySeconds() {
        XCTAssertEqual(RefreshCoordinator.defaultPollInterval, 30)
    }
}
