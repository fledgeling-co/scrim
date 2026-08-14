import Foundation
import XCTest

@testable import AppCore

/// AC16 — the observer registers only after the first `getDomains` completes.
///
/// This is the one criterion whose failure is completely silent. `NSFileProviderDomain.h`: "this
/// notification starts to be posted only after `+[NSFileProviderManager
/// getDomainsWithCompletionHandler:]` is called." An observer registered first receives nothing,
/// forever, with no error — and no other criterion catches it, because every other assertion in
/// this feature is about a call we made rather than one we never got.
final class DomainObserverTests: XCTestCase {
    func testTheObserverRegistersOnlyAfterTheFirstGetDomains() async throws {
        let log = DomainCallLog()
        let manager = RecordingDomainManager(
            domains: [DomainSnapshot(identifier: .mint(), displayName: "luke@rhodes.gg")],
            log: log
        )
        let centre = RecordingDomainChangeCentre(log: log)
        let observer = DomainObserver(
            manager: manager,
            notifications: centre,
            log: AuthLog(sink: CapturingLogSink())
        ) { _ in }

        try await observer.start()

        XCTAssertEqual(
            log.calls,
            [.getDomains, .registerDomainChangeObserver],
            "registering first would receive nothing and fail silently"
        )
        await observer.stop()
    }

    /// R11 — a change means "re-read", never "apply a delta": neither process's in-memory list is
    /// authoritative.
    func testAChangeNotificationCausesAFreshRead() async throws {
        let log = DomainCallLog()
        let first = DomainIdentifier.mint()
        let manager = RecordingDomainManager(
            domains: [DomainSnapshot(identifier: first, displayName: "luke@rhodes.gg")],
            log: log
        )
        let centre = RecordingDomainChangeCentre(log: log)

        let seen = SeenDomains()
        let observer = DomainObserver(
            manager: manager,
            notifications: centre,
            log: AuthLog(sink: CapturingLogSink())
        ) { domains in
            await seen.record(domains)
        }
        try await observer.start()

        let second = DomainIdentifier.mint()
        manager.seed(DomainSnapshot(identifier: second, displayName: "luke@work.com"))
        centre.emit()

        let deadline = Date().addingTimeInterval(5)
        while await seen.snapshots.count < 2, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let snapshots = await seen.snapshots
        XCTAssertEqual(snapshots.count, 2, "the notification must trigger a re-read")
        XCTAssertEqual(snapshots.last?.count, 2)
        XCTAssertEqual(log.calls.filter { $0 == .getDomains }.count, 2)
        await observer.stop()
    }

    /// A failed read on the *first* fetch propagates rather than leaving an observer registered
    /// against a state we never established.
    func testAFailedFirstFetchDoesNotRegisterAnObserver() async {
        let log = DomainCallLog()
        let manager = RecordingDomainManager(log: log)
        manager.fail(.getDomains, with: NSError(domain: "test", code: 1))
        let centre = RecordingDomainChangeCentre(log: log)
        let observer = DomainObserver(
            manager: manager,
            notifications: centre,
            log: AuthLog(sink: CapturingLogSink())
        ) { _ in }

        do {
            try await observer.start()
            XCTFail("the first fetch failed; start must propagate it")
        } catch {
            XCTAssertEqual(log.calls, [.getDomains])
        }
    }
}

private actor SeenDomains {
    private(set) var snapshots: [[DomainSnapshot]] = []
    func record(_ domains: [DomainSnapshot]) { snapshots.append(domains) }
}
