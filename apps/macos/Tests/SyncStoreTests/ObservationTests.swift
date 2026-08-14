import Foundation
import XCTest

@testable import SyncStore

/// R18 — the change-observation API and the coalesced notification, plus the statement that
/// neither is trustworthy on its own.
///
/// A Darwin notification carries no payload and is lossy by design: the kernel coalesces repeats
/// and a process that is not running when one is posted never sees it. Consumers must be correct
/// under a polling fallback, and no correctness decision may be made on a notification alone
/// (`openai-gpt56.md` §1.2 IPC table). Which consumer polls and how often belongs to SCR-0008 and
/// is out of scope here.
final class ObservationTests: StoreTestCase {
    /// Runs the main runloop for an interval instead of blocking it. Delivery depends on it.
    static func pumpMainRunLoop(for interval: TimeInterval) {
        let deadline = Date().addingTimeInterval(interval)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: deadline)
        }
    }

    func testACommittedWriteWakesAnObserver() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let woken = expectation(description: "observer woken after a committed write")
        woken.assertForOverFulfill = false
        let observation = fixture.extensionStore.store.observeChanges { woken.fulfill() }
        defer { observation.cancel() }

        try fixture.extensionStore.upsertItems([TestData.item(fileId: "file-1")])

        wait(for: [woken], timeout: 5)
    }

    /// A burst of writes produces one wake rather than one per row — that is the coalescing R18
    /// asks for, and it is why a consumer must re-read rather than count notifications.
    func testABurstOfWritesCoalescesIntoFewerWakes() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let counter = WakeCounter()
        let observation = fixture.extensionStore.store.observeChanges { counter.increment() }
        defer { observation.cancel() }

        let writes = 200
        for index in 0..<writes {
            try fixture.extensionStore.upsertItems([TestData.item(fileId: "file-\(index)")])
        }
        // The coalescing window has to drain, and the main runloop has to be running while it
        // does: Darwin notification callbacks are delivered on the main runloop, so blocking it
        // with `Thread.sleep` suppresses every wake.
        Self.pumpMainRunLoop(for: StoreTuning.notificationCoalescingInterval * 4)

        let wakes = counter.value
        print("R18: \(writes) writes produced \(wakes) wakes")
        XCTAssertGreaterThan(wakes, 0, "a committed write must produce at least one wake")
        XCTAssertLessThan(
            wakes,
            writes,
            "a burst of \(writes) writes must not produce \(writes) wakes (R18 coalescing)"
        )
    }

    /// A cancelled observation stops receiving.
    func testCancellingAnObservationStopsWakes() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let counter = WakeCounter()
        let observation = fixture.extensionStore.store.observeChanges { counter.increment() }
        try fixture.extensionStore.upsertItems([TestData.item(fileId: "before")])
        Self.pumpMainRunLoop(for: StoreTuning.notificationCoalescingInterval * 4)
        let afterFirst = counter.value
        XCTAssertGreaterThan(afterFirst, 0)

        observation.cancel()
        for index in 0..<20 {
            try fixture.extensionStore.upsertItems([TestData.item(fileId: "after-\(index)")])
        }
        Self.pumpMainRunLoop(for: StoreTuning.notificationCoalescingInterval * 4)
        XCTAssertEqual(counter.value, afterFirst, "a cancelled observation must stop waking")
    }

    /// The polling fallback is what makes a missed notification survivable — the data is in the
    /// store whether or not any wake arrived, which is the property R18 actually depends on. A
    /// second store handle that registered no observer at all still reads every committed row.
    func testAConsumerThatNeverObservesStillSeesEveryCommittedWrite() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        for index in 0..<50 {
            try fixture.extensionStore.upsertItems([TestData.item(fileId: "file-\(index)")])
        }

        XCTAssertEqual(
            try fixture.hostStore.itemCount(domainId: TestData.domain),
            50,
            "correctness must not depend on a notification arriving (R18)"
        )
    }
}

private final class WakeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
