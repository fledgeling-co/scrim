import SyncStore
import XCTest

@testable import AppCore

/// AC5a and AC12 — the host-legal write path and the bounded wake.
///
/// Pin, unpin, cancel and retry are **durable intent**, written to SCR-0001's `commands` table and
/// executed when the extension next runs. The not-running path is "the row is queued, the UI shows
/// accepted intent", never "timed out, please retry" — which would silently drop the intent and take
/// SCR-0016's Free Up Space down with it.
final class CommandDispatcherTests: XCTestCase {
    private var store: HostStore!
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try MenuBarFixtures.makeHostStore()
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

    private func pendingCommands() throws -> [Command] {
        try store.commandPage(domainId: "d", states: [.pending], after: nil, limit: 100)
    }

    func testEachIntentWritesExactlyOneRow() throws {
        let dispatcher = CommandDispatcher(store: store)
        let intents: [HostIntent] = [
            .pinRoot(fileID: "root-1"),
            .unpinRoot(fileID: "root-1"),
            .cancelTransfer(transferID: 7),
            .retryTransfer(transferID: 7),
        ]
        for intent in intents {
            let acceptance = try dispatcher.dispatch(intent, domainID: "d")
            XCTAssertTrue(acceptance.isAccepted)
        }

        let rows = try pendingCommands()
        XCTAssertEqual(rows.count, 4, "exactly one row per intent")
        XCTAssertEqual(
            rows.map(\.name),
            [.pinRoot, .unpinRoot, .cancelTransfer, .retryTransfer]
        )
        XCTAssertEqual(rows.map(\.state), Array(repeating: CommandState.pending, count: 4))
    }

    func testPayloadCarriesTheIdentifierAndNoCredentialMaterial() throws {
        let dispatcher = CommandDispatcher(store: store)
        try dispatcher.dispatch(.pinRoot(fileID: "a/b\"c"), domainID: "d")
        let row = try XCTUnwrap(try pendingCommands().first)
        XCTAssertEqual(row.payload, "{\"fileId\":\"a\\/b\\\"c\"}")
        let payload = try XCTUnwrap(row.payload.data(using: .utf8))
        let decoded = try JSONSerialization.jsonObject(with: payload) as? [String: Any]
        XCTAssertEqual(decoded?["fileId"] as? String, "a/b\"c")
    }

    /// Clause 11 — with the extension not running the row is still written and the model reports
    /// accepted intent.
    func testAFailingWakeStillWritesTheRowAndReportsAcceptedIntent() async throws {
        let dispatcher = CommandDispatcher(store: store, waker: FailingWaker())
        let acceptance = try await dispatcher.dispatchAndWake(
            .pinRoot(fileID: "root-1"),
            domainID: "d"
        )

        XCTAssertTrue(acceptance.isAccepted, "a wake that failed is not a dropped intent")
        guard case .unreachable = acceptance.wake else {
            return XCTFail("the wake outcome must be recorded, not swallowed")
        }
        XCTAssertEqual(try pendingCommands().count, 1)
    }

    /// AC12 — a never-replying peer resolves as a timeout inside the configured interval, the call
    /// site completes, and no error escapes unhandled.
    func testANeverReplyingWakeTimesOutWithinTheConfiguredInterval() async throws {
        let timeout: TimeInterval = 0.3
        let dispatcher = CommandDispatcher(
            store: store,
            waker: TimeoutBoundedWaker(wrapping: NeverReplyingWaker(), timeout: timeout)
        )

        let started = Date()
        let acceptance = try await dispatcher.dispatchAndWake(
            .retryTransfer(transferID: 1),
            domainID: "d"
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertLessThan(elapsed, timeout * 4, "the call site must complete, bounded by the timeout")
        XCTAssertGreaterThanOrEqual(elapsed, timeout * 0.5)
        XCTAssertTrue(acceptance.isAccepted)
        guard case let .unreachable(description) = acceptance.wake else {
            return XCTFail("a timeout is a retryable UI state, not a silent success")
        }
        XCTAssertTrue(description.contains("did not answer"), description)
        XCTAssertEqual(try pendingCommands().count, 1)
    }

    func testTheDefaultWakeTimeoutIsFiveSeconds() {
        // Decided by the out-of-family review: 2s false-positives "not running" after a reboot,
        // when the first call has to launch the extension, open the App Group container and open
        // the WAL.
        XCTAssertEqual(TimeoutBoundedWaker.defaultTimeout, 5)
    }

    // `testTheDispatcherNeverEnqueuesTheStalePauseCommands` was deleted with the names it guarded.
    // It asserted that no `HostIntent` maps to `pauseDomain` or `resumeDomain` (SCR-0008 review,
    // Finding 1 — pause and resume are `disconnect`/`reconnect`, host to system, and need no
    // running extension). Both cases are now gone from `CommandName`, so the property it checked is
    // enforced by the compiler instead: there is no longer a name to map an intent onto, and code
    // that tried would not build. That is a stronger guarantee than the test, which is why the test
    // went rather than being rewritten around the removal.
}
