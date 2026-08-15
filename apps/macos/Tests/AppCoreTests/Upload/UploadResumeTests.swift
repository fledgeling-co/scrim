import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// The resumable path, cancellation, replay-attach and retention.
/// Holds the `Progress` so a driver double can reach it from inside the work.
final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Progress?
    var value: Progress? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

final class UploadResumeTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private var writer: RecordingDriveWriter!
    private var clock: FixedClock!
    private var sleeper: RecordingSleeper!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try UploadFixtures.makeStore()
        store = made.store
        directory = made.directory
        writer = RecordingDriveWriter()
        clock = FixedClock()
        sleeper = RecordingSleeper()
    }

    override func tearDownWithError() throws {
        store?.close()
        store = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        try super.tearDownWithError()
    }

    private func makeCoordinator() -> LocalChangeCoordinator {
        LocalChangeCoordinator(
            services: LocalChangeServices(
                domainId: UploadFixtures.domainId,
                domainIdentifier: UploadFixtures.domainIdentifier,
                store: store,
                drive: writer,
                clones: DirectoryCloneStore(
                    directory: directory.appendingPathComponent("clones", isDirectory: true)
                ),
                clock: clock,
                sleeper: sleeper,
                jitter: RecordingJitter(),
                owner: "test-owner",
                maximumAttempts: 4
            )
        )
    }

    private func seedItem(fileId: String, size: Int64) throws {
        try store.upsertItems([
            Item(
                fileId: fileId,
                domainId: UploadFixtures.domainId,
                parentId: EnumerationContainer.myDriveFileId,
                name: "big.bin",
                mimeType: DriveMimeType.binary,
                remoteSize: size,
                contentVersion: "cv-\(fileId)",
                metadataVersion: "mv-\(fileId)"
            )
        ])
    }

    private func rows(_ states: [TransferState] = TransferState.allCases) throws -> [Transfer] {
        try store.transferPage(
            domainId: UploadFixtures.domainId,
            states: states,
            after: nil,
            limit: 200
        )
    }

    // MARK: - AC2(a) — offset provenance

    /// The offset advances **only** from a server-reported `Range`. This is the whole of Risk 1: a
    /// confirmed-offset bug uploads corrupt bytes with a `200` and no local signal, and no byte
    /// total can distinguish resume from restart — a full restart after a 40% drop totals 1.4× the
    /// file, which the pre-review 1.5× threshold admitted as a pass.
    func testTheConfirmedOffsetMovesOnlyOnAServerRange() async throws {
        let total = DriveUploadLimits.chunkBytes * 3
        try seedItem(fileId: "resume-1", size: total)
        let payload = try UploadFixtures.makeFile(bytes: total, in: directory)
        writer.fileToReturn = UploadFixtures.file(id: "resume-1")
        writer.chunkAnswers = [
            // A `308` carrying the server's own figure: 8 MiB received.
            ResumableAnswer(status: 308, rangeHeader: "bytes=0-\(DriveUploadLimits.chunkBytes - 1)"),
            // A second `308` with **no** `Range` at all. Nothing may be inferred from it.
            ResumableAnswer(status: 308, rangeHeader: nil),
            ResumableAnswer(status: 200, file: UploadFixtures.file(id: "resume-1")),
        ]

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performModify(
            item: TestItem(itemIdentifier: UploadFixtures.identifier("resume-1")),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.contents],
            contents: payload,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertEqual(writer.sessionStarts.count, 1, "one session, not one per chunk")
        XCTAssertEqual(
            writer.chunkRanges.first?.lowerBound,
            0,
            "the first chunk starts at byte 0"
        )
        XCTAssertEqual(
            writer.chunkRanges.dropFirst().first?.lowerBound,
            DriveUploadLimits.chunkBytes,
            "the second starts at the byte after the Range the server confirmed"
        )
        XCTAssertEqual(
            writer.chunkRanges.dropFirst(2).first?.lowerBound,
            0,
            "a 308 with no Range means zero bytes received, so the next chunk starts at 0"
        )
    }

    /// A `404` on a chunk discards the session and opens a fresh one at byte 0 — and the row's
    /// confirmed offset goes with it, because nothing the dead session confirmed is addressable.
    func testAFourOhFourDiscardsTheSessionAndRestartsFromZero() async throws {
        let total = DriveUploadLimits.chunkBytes * 2
        try seedItem(fileId: "resume-2", size: total)
        let payload = try UploadFixtures.makeFile(bytes: total, in: directory)
        writer.chunkAnswers = [
            ResumableAnswer(status: 308, rangeHeader: "bytes=0-\(DriveUploadLimits.chunkBytes - 1)"),
            ResumableAnswer(
                status: 404,
                failure: DriveWriteFailure(status: 404, reason: "notfound", message: "gone")
            ),
            ResumableAnswer(status: 200, file: UploadFixtures.file(id: "resume-2")),
        ]

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performModify(
            item: TestItem(itemIdentifier: UploadFixtures.identifier("resume-2")),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.contents],
            contents: payload,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertEqual(writer.sessionStarts.count, 2, "a fresh session, because the old one is gone")
        XCTAssertEqual(
            writer.chunkRanges.last?.lowerBound,
            0,
            "and the restart begins at byte 0"
        )
    }

    /// A `503` resumes from the confirmed offset after a backoff rather than restarting. The
    /// recording sleeper makes the backoff assertable without waiting for it.
    func testAServerErrorResumesAfterABackoffRatherThanRestarting() async throws {
        let total = DriveUploadLimits.chunkBytes * 2
        try seedItem(fileId: "resume-3", size: total)
        let payload = try UploadFixtures.makeFile(bytes: total, in: directory)
        writer.chunkAnswers = [
            ResumableAnswer(status: 308, rangeHeader: "bytes=0-\(DriveUploadLimits.chunkBytes - 1)"),
            ResumableAnswer(
                status: 503,
                failure: DriveWriteFailure(status: 503, message: "Backend error")
            ),
            ResumableAnswer(status: 200, file: UploadFixtures.file(id: "resume-3")),
        ]

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performModify(
            item: TestItem(itemIdentifier: UploadFixtures.identifier("resume-3")),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.contents],
            contents: payload,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertEqual(writer.sessionStarts.count, 1, "the session survives a 5xx")
        XCTAssertFalse(sleeper.recorded.isEmpty, "and the retry backs off first")
        XCTAssertEqual(
            writer.chunkRanges.last?.lowerBound,
            DriveUploadLimits.chunkBytes,
            "resuming from the confirmed offset, not from zero"
        )
    }

    // MARK: - AC15 / R10 — the seven-day session

    func testAnExpiredSessionIsDiscardedWithZeroProbeRequests() async throws {
        let total = DriveUploadLimits.chunkBytes * 2
        try seedItem(fileId: "stale-1", size: total)
        let payload = try UploadFixtures.makeFile(bytes: total, in: directory)
        let opened = clock.now()
        _ = try store.enqueueTransfer(
            Transfer(
                domainId: UploadFixtures.domainId,
                fileId: "stale-1",
                itemIdentifier: UploadFixtures.identifier("stale-1").rawValue,
                direction: .upload,
                operation: .modifyContent,
                requestedVersion: "cv-stale-1",
                totalBytes: total,
                confirmedOffset: DriveUploadLimits.chunkBytes,
                clonePath: payload.path,
                sessionUri: "https://upload.example/session/stale",
                sessionUriExpiresAt: opened.addingTimeInterval(DriveUploadLimits.sessionLifetime),
                state: .pending
            )
        )
        // Past the seven days, measured from the injected clock rather than from wall time.
        clock.advance(by: DriveUploadLimits.sessionLifetime + 60)

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performModify(
            item: TestItem(itemIdentifier: UploadFixtures.identifier("stale-1")),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.contents],
            contents: payload,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertEqual(writer.probeCount, 0, "there is nothing to ask a dead session (R10)")
        XCTAssertEqual(writer.sessionStarts.count, 1, "a fresh session is opened instead")
        XCTAssertEqual(writer.chunkRanges.first?.lowerBound, 0)
    }

    /// The positive control the test above needs: a session that is **not** expired *is* probed,
    /// so "zero probes" means the clock decided rather than that probing is broken.
    func testALiveSessionIsProbedAndResumesFromWhatTheServerReports() async throws {
        let total = DriveUploadLimits.chunkBytes * 2
        try seedItem(fileId: "live-1", size: total)
        let payload = try UploadFixtures.makeFile(bytes: total, in: directory)
        _ = try store.enqueueTransfer(
            Transfer(
                domainId: UploadFixtures.domainId,
                fileId: "live-1",
                itemIdentifier: UploadFixtures.identifier("live-1").rawValue,
                direction: .upload,
                operation: .modifyContent,
                requestedVersion: "cv-live-1",
                totalBytes: total,
                clonePath: payload.path,
                sessionUri: "https://upload.example/session/live",
                sessionUriExpiresAt: clock.now()
                    .addingTimeInterval(DriveUploadLimits.sessionLifetime),
                state: .pending
            )
        )
        writer.probeAnswers = [
            ResumableAnswer(
                status: 308,
                rangeHeader: "bytes=0-\(DriveUploadLimits.chunkBytes - 1)"
            )
        ]

        let coordinator = makeCoordinator()
        let outcome = await coordinator.performModify(
            item: TestItem(itemIdentifier: UploadFixtures.identifier("live-1")),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.contents],
            contents: payload,
            options: []
        )

        XCTAssertNil(outcome.error)
        XCTAssertEqual(writer.probeCount, 1, "a live session is asked where it got to")
        XCTAssertEqual(writer.sessionStarts.count, 0, "and is reused rather than reopened")
        XCTAssertEqual(
            writer.chunkRanges.first?.lowerBound,
            DriveUploadLimits.chunkBytes,
            "resuming at the byte after the server's Range"
        )
    }

    // MARK: - R22a — the replay attaches; nothing drains

    /// The system is the retry engine, so a relaunch scanner that started every non-terminal row
    /// would be a second driver for a file the replayed callback is already driving.
    func testANonTerminalRowIsClaimedByTheReplayedCallbackAndByNothingElse() async throws {
        let total: Int64 = 4_096
        try seedItem(fileId: "attach-1", size: total)
        let payload = try UploadFixtures.makeFile(bytes: total, in: directory)
        _ = try store.enqueueTransfer(
            Transfer(
                domainId: UploadFixtures.domainId,
                fileId: "attach-1",
                itemIdentifier: UploadFixtures.identifier("attach-1").rawValue,
                direction: .upload,
                operation: .modifyContent,
                requestedVersion: "cv-attach-1",
                totalBytes: total,
                clonePath: payload.path,
                state: .pending
            )
        )

        // Negative: with no callback, nothing runs. Constructing the coordinator, waiting, and
        // reading the store issues no request — there is no drainer to start one.
        let coordinator = makeCoordinator()
        try await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertEqual(writer.totalRequestCount, 0, "no drainer picked the row up")
        XCTAssertEqual(try rows(TransferState.nonTerminal).count, 1, "and it is still there")

        // Positive control: the replayed callback, with the same item identifier, claims that row
        // and continues it — rather than committing a second one.
        writer.fileToReturn = UploadFixtures.file(id: "attach-1")
        let outcome = await coordinator.performModify(
            item: TestItem(itemIdentifier: UploadFixtures.identifier("attach-1")),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.contents],
            contents: payload,
            options: []
        )
        XCTAssertNil(outcome.error)
        XCTAssertEqual(try rows().count, 1, "the replay attached to the row rather than adding one")
        XCTAssertEqual(try rows().first?.state, .completed)
        XCTAssertEqual(
            try rows().first?.attemptCount,
            1,
            "the claim counted one attempt against the existing row"
        )
    }

    // MARK: - R22 — cancellation

    /// Cancelling the `Progress` calls the handler **exactly once** with the header's cancellation
    /// tuple and writes the row `cancelled`.
    ///
    /// Asserting only the row state would pass while broken: the header treats a missing
    /// completion — "including crashes of the extension process" — as transient and **retries the
    /// creation**, so an implementation that cancelled the task and marked the row would upload
    /// the file a second time and the row would still read correctly.
    func testCancellingCallsTheHandlerExactlyOnceWithTheCancellationTuple() async throws {
        try seedItem(fileId: "cancel-1", size: 4_096)
        _ = try store.enqueueTransfer(
            Transfer(
                domainId: UploadFixtures.domainId,
                fileId: "cancel-1",
                itemIdentifier: UploadFixtures.identifier("cancel-1").rawValue,
                direction: .upload,
                operation: .modifyContent,
                requestedVersion: "cv-cancel-1",
                totalBytes: 4_096,
                state: .pending
            )
        )

        let coordinator = makeCoordinator()
        let calls = CallRecorder()

        // The cancel is placed *inside* the work rather than raced against it from out here.
        //
        // This test used to call `progress.cancel()` and sleep 50 ms, which asserted whatever
        // interleaving the machine happened to produce. It failed roughly 1 run in 8 under the
        // full suite and could not be reproduced at all with `--filter`, so what it was failing on
        // was never captured. The cause was its own precondition: a metadata-only modify is fast,
        // so `work()` sometimes finished first, and then there is legitimately no live row for
        // `markCancelled` to reach and nothing to record. Asserting a cancelled row in that
        // ordering asks the product to claim someone stopped an upload that had already finished.
        //
        // Cancelling from the writer pins the ordering the assertions below actually describe.
        let box = ProgressBox()
        let armed = DispatchSemaphore(value: 0)
        let store = try XCTUnwrap(self.store)
        writer.beforeUpdateMetadata = {
            armed.wait()
            box.value?.cancel()
            // Cancelling twice must not produce a second completion.
            box.value?.cancel()
            // And then wait until the cancellation has actually been *recorded* before letting
            // the work finish. Calling `cancel()` is not enough on its own: `Progress` invokes its
            // cancellation handler asynchronously, so returning from here immediately lets
            // `work()` complete and win the `OnceCompletion` race, and the completion then carries
            // the work's successful item instead of the header's cancellation tuple. That is the
            // real mechanism behind the 1-in-8 failure, and it is invisible to a test that pins
            // when `cancel()` is called rather than when its handler has run.
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                let cancelled =
                    (try? store.transferPage(
                        domainId: UploadFixtures.domainId,
                        states: [.cancelled],
                        after: nil,
                        limit: 5
                    )) ?? []
                if !cancelled.isEmpty { return }
                usleep(500)
            }
        }

        let progress = coordinator.modifyItem(
            TestItem(itemIdentifier: UploadFixtures.identifier("cancel-1")),
            baseVersion: NSFileProviderItemVersion(),
            changedFields: [.filename],
            contents: nil,
            options: [],
            completionHandler: { item, pending, shouldFetch, error in
                calls.record(item: item, pending: pending, shouldFetch: shouldFetch, error: error)
            }
        )
        box.value = progress
        armed.signal()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(calls.count, 1, "exactly once — a missing or doubled completion both bite")
        XCTAssertNil(calls.lastItem, "the header's tuple is (nil, [], NO, error)")
        XCTAssertEqual(calls.lastPending, [])
        XCTAssertEqual(calls.lastShouldFetch, false)
        XCTAssertEqual((calls.lastError as NSError?)?.code, NSUserCancelledError)
        XCTAssertEqual((calls.lastError as NSError?)?.domain, NSCocoaErrorDomain)
        XCTAssertEqual(try rows([.cancelled]).count, 1, "and the row is terminal")
    }

    /// A create that already returned a Drive `fileId` is **left as that file**. Undoing it with
    /// `files.delete` because the user cancelled the progress after Drive committed would delete a
    /// file that exists.
    func testCancellingAfterDriveCommittedDoesNotDeleteTheFile() async throws {
        _ = try store.enqueueTransfer(
            Transfer(
                domainId: UploadFixtures.domainId,
                fileId: "committed-1",
                itemIdentifier: UploadFixtures.identifier("template-c").rawValue,
                direction: .upload,
                operation: .create,
                requestedVersion: "",
                idempotencyKey: "committed-1",
                state: .inFlight
            )
        )

        let coordinator = makeCoordinator()
        coordinator.markCancelled(itemIdentifier: UploadFixtures.identifier("template-c").rawValue)

        XCTAssertEqual(writer.deletedFileIds, [], "a committed create is never undone")
        XCTAssertEqual(try rows([.cancelled]).count, 1)
    }

    // MARK: - Retention

    /// `completed` rows go at local midnight with a hard cap; `failed` and `cancelled` stay,
    /// because those are the rows carrying information the user has not acted on.
    func testCompletedRowsArePrunedAtMidnightWithACapAndFailuresSurvive() throws {
        // The store writes `completed_at` from its own clock, so the fixture needs a mutable one
        // to date a completion to yesterday. Without that the midnight half asserts only that
        // nothing was pruned, which is true of a prune that does nothing at all.
        let now = clock.now()
        let storeClock = MutableClock(
            Calendar.current.startOfDay(for: now).addingTimeInterval(-3_600)
        )
        let made = try UploadFixtures.makeStore(clock: storeClock)
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
        }
        let store = made.store
        func rows(_ states: [TransferState]) throws -> [Transfer] {
            try store.transferPage(
                domainId: UploadFixtures.domainId,
                states: states,
                after: nil,
                limit: 200
            )
        }
        let journal = TransferJournal(
            domainId: UploadFixtures.domainId,
            owner: "test-owner",
            store: store,
            clock: clock
        )
        let staleJournal = journal

        for index in 0..<2 {
            let row = try staleJournal.commit(
                itemIdentifier: "gdrive:d:myDrive:stale-\(index)",
                fileId: "stale-\(index)",
                operation: .create,
                requestedVersion: "",
                totalBytes: nil,
                clonePath: nil,
                idempotencyKey: nil
            )
            try store.finishTransfer(id: try XCTUnwrap(row.id), state: .completed)
        }
        let failed = try staleJournal.commit(
            itemIdentifier: "gdrive:d:myDrive:kept",
            fileId: "kept",
            operation: .create,
            requestedVersion: "",
            totalBytes: nil,
            clonePath: nil,
            idempotencyKey: nil
        )
        try store.finishTransfer(id: try XCTUnwrap(failed.id), state: .failed)

        XCTAssertEqual(try rows([.completed]).count, 2, "both were completed before midnight")

        // One row completed *today*, which must survive the same prune.
        storeClock.set(now)
        let today = try journal.commit(
            itemIdentifier: "gdrive:d:myDrive:today",
            fileId: "today",
            operation: .create,
            requestedVersion: "",
            totalBytes: nil,
            clonePath: nil,
            idempotencyKey: nil
        )
        try store.finishTransfer(id: try XCTUnwrap(today.id), state: .completed)

        let removed = try journal.pruneCompleted(cap: 200)
        XCTAssertEqual(removed, 2, "yesterday's completions go at midnight")
        XCTAssertEqual(try rows([.completed]).map(\.fileId), ["today"])
        XCTAssertEqual(try rows([.failed]).count, 1, "a failed row is never pruned")
    }

    func testTheJournalRefusesAnUploadRowWithNoItemIdentifier() {
        let journal = TransferJournal(
            domainId: UploadFixtures.domainId,
            owner: "test-owner",
            store: store,
            clock: clock
        )
        XCTAssertThrowsError(
            try journal.commit(
                itemIdentifier: "",
                fileId: "f",
                operation: .create,
                requestedVersion: "",
                totalBytes: nil,
                clonePath: nil,
                idempotencyKey: nil
            )
        ) { error in
            XCTAssertEqual(error as? TransferJournal.JournalError, .missingItemIdentifier)
        }
    }
}

/// Records what a completion handler was called with, and how many times.
final class CallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0
    private(set) var lastItem: NSFileProviderItem?
    private(set) var lastPending: NSFileProviderItemFields = []
    private(set) var lastShouldFetch = false
    private(set) var lastError: Error?

    func record(
        item: NSFileProviderItem?,
        pending: NSFileProviderItemFields,
        shouldFetch: Bool,
        error: Error?
    ) {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        lastItem = item
        lastPending = pending
        lastShouldFetch = shouldFetch
        lastError = error
    }
}
