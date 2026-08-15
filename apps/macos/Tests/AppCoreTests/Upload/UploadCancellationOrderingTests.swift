import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// The upload-cancel race, made deterministic.
///
/// `UploadResumeTests.testCancellingCallsTheHandlerExactlyOnceWithTheCancellationTuple` cancels and
/// then sleeps 50 ms, which means it exercises whichever interleaving the machine happened to
/// produce. It reproduced about 1 run in 6 under the full suite and could not be reproduced at all
/// with `--filter`, so the thing it was failing on was never captured — a hunt, not a test.
///
/// These place the cancel *inside* the upload instead, using the hook `RowObservingWriter` already
/// provides at the first content request. The ordering is then fixed rather than sampled:
/// `work()` is provably mid-flight when the cancellation handler runs, and provably terminalises
/// afterwards. That is the exact interleaving the absorbing `cancelled` state exists for, and it is
/// the one a timing-based test can only hope to hit.
final class UploadCancellationOrderingTests: XCTestCase {
    private final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Progress?
        var value: Progress? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// Cancel lands while the bytes are moving; `work()` then returns and writes its own terminal
    /// state. The row must still read `cancelled` — a person cancelled, and the failure that
    /// cancelling caused must not be what the row remembers.
    func testWorkTerminalisingAfterTheCancelDoesNotOverwriteIt() async throws {
        let made = try UploadFixtures.makeStore()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
        }

        let inner = RecordingDriveWriter()
        inner.idsToGenerate = ["id-cancel"]
        inner.fileToReturn = UploadFixtures.file(id: "id-cancel")

        let box = ProgressBox()
        let armed = DispatchSemaphore(value: 0)
        let cancelled = DispatchSemaphore(value: 0)
        let observing = RowObservingWriter(inner: inner) {
            // Wait until the test is holding the Progress, so this cannot fire before there is
            // anything to cancel. Then cancel, from inside the upload.
            armed.wait()
            box.value?.cancel()
            // Block until the cancellation has been *recorded*, not merely requested. `Progress`
            // invokes its cancellation handler asynchronously, so returning here immediately lets
            // `work()` finish and win the `OnceCompletion` race — which is the actual mechanism
            // behind the original 1-in-8 failure, and it would make this test sample the very
            // thing it exists to pin.
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                let rows =
                    (try? made.store.transferPage(
                        domainId: UploadFixtures.domainId,
                        states: [.cancelled],
                        after: nil,
                        limit: 5
                    )) ?? []
                if !rows.isEmpty { break }
                usleep(500)
            }
            cancelled.signal()
        }

        let coordinator = LocalChangeCoordinator(
            services: LocalChangeServices(
                domainId: UploadFixtures.domainId,
                domainIdentifier: UploadFixtures.domainIdentifier,
                store: made.store,
                drive: observing,
                clones: DirectoryCloneStore(
                    directory: made.directory.appendingPathComponent("clones")
                ),
                clock: FixedClock(),
                sleeper: RecordingSleeper(),
                jitter: RecordingJitter(),
                owner: "test-owner"
            )
        )

        let payload = try UploadFixtures.makeFile(bytes: 4_096, in: made.directory)
        let template = TestItem(itemIdentifier: UploadFixtures.identifier("template-cancel"))

        let finished = expectation(description: "the create returned")
        let progress = coordinator.createItem(
            basedOn: template,
            fields: [.contents, .filename],
            contents: payload,
            options: []
        ) { _, _, _, _ in
            finished.fulfill()
        }
        box.value = progress
        armed.signal()
        await fulfillment(of: [finished], timeout: 10)
        cancelled.wait()

        let rows = try made.store.transferPage(
            domainId: UploadFixtures.domainId,
            states: TransferState.allCases,
            after: nil,
            limit: 20
        )
        XCTAssertEqual(
            rows.filter { $0.state == .cancelled }.count, 1,
            """
            the row does not record the cancellation. Two writers race for every cancel: the \
            handler, and the cancelled task's own work() returning an error indistinguishable from \
            a real failure. Whichever wrote last used to win.
            """
        )
        XCTAssertTrue(
            rows.allSatisfy { $0.state != .failed },
            "a user's cancellation was recorded as a failure"
        )
    }

    /// The other ordering, stated on purpose because it is the one the old timing-based test was
    /// silently asserting against and sometimes getting.
    ///
    /// If the upload finishes before the cancel arrives, there is no live row to cancel and no
    /// cancellation to record. That is correct, not a gap: the bytes reached Drive, and a row
    /// saying a person stopped it would be a claim about the world that is false. The completion
    /// has already fired with the work's own outcome, and `OnceCompletion` means the late cancel
    /// produces no second call.
    ///
    /// Worth a test of its own because the honest behaviour here and the bug look identical from a
    /// distance — both end with no `cancelled` row.
    func testCancellingAfterTheWorkFinishedRecordsNothingAndIsNotAFailure() async throws {
        let made = try UploadFixtures.makeStore()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
        }

        let inner = RecordingDriveWriter()
        inner.idsToGenerate = ["id-late"]
        inner.fileToReturn = UploadFixtures.file(id: "id-late")

        let coordinator = LocalChangeCoordinator(
            services: LocalChangeServices(
                domainId: UploadFixtures.domainId,
                domainIdentifier: UploadFixtures.domainIdentifier,
                store: made.store,
                drive: inner,
                clones: DirectoryCloneStore(
                    directory: made.directory.appendingPathComponent("clones")
                ),
                clock: FixedClock(),
                sleeper: RecordingSleeper(),
                jitter: RecordingJitter(),
                owner: "test-owner"
            )
        )

        let payload = try UploadFixtures.makeFile(bytes: 1_024, in: made.directory)
        let template = TestItem(itemIdentifier: UploadFixtures.identifier("template-late"))

        var calls = 0
        let finished = expectation(description: "the create returned")
        let progress = coordinator.createItem(
            basedOn: template,
            fields: [.contents, .filename],
            contents: payload,
            options: []
        ) { _, _, _, _ in
            calls += 1
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 10)

        // The work is done. Now cancel, far too late for it to mean anything.
        progress.cancel()
        try await Task.sleep(nanoseconds: 50_000_000)

        let rows = try made.store.transferPage(
            domainId: UploadFixtures.domainId,
            states: TransferState.allCases,
            after: nil,
            limit: 20
        )
        XCTAssertTrue(
            rows.allSatisfy { $0.state != .cancelled },
            "an upload that had already reached Drive was recorded as cancelled"
        )
        XCTAssertEqual(calls, 1, "the late cancel produced a second completion")
    }
}
