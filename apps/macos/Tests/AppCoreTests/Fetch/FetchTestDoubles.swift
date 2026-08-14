import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Scaffolding for the SCR-0006 suite.
///
/// The transport is a **script plus a recorder**, for the same reason SCR-0005's Drive client is:
/// several criteria (AC12's "no `alt=media` request at all", clause 4's URL shape, the resource-key
/// header) are assertions about the request that was made, not only about what came back.
enum FetchFixtures {
    static let domainId = "domain-scr0006"
    static let domainIdentifier = "66666666-0006-0006-0006-666666666666"

    static func makeStore() throws -> (store: ExtensionStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0006Tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        return (store, directory)
    }

    static func makeStagingDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0006Staging", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func row(
        fileId: String = "file-1",
        name: String = "report.pdf",
        mimeType: String = "application/pdf",
        size: Int64? = 12,
        contentVersion: String = "aabbccdd",
        isWorkspaceDoc: Bool = false,
        resourceKey: String? = nil
    ) -> Item {
        Item(
            fileId: fileId,
            domainId: domainId,
            parentId: "root",
            name: name,
            mimeType: mimeType,
            remoteSize: size,
            contentVersion: contentVersion,
            metadataVersion: "11223344",
            isWorkspaceDoc: isWorkspaceDoc,
            resourceKey: resourceKey
        )
    }

    static func identifier(for row: Item) -> NSFileProviderItemIdentifier {
        NSFileProviderItemIdentifier(
            DriveItemIdentifier(
                domainIdentifier: domainIdentifier,
                driveId: row.driveId,
                fileId: row.fileId
            )!.rawValue
        )
    }

    /// A Drive error envelope, in the shape the classifier parses.
    static func driveErrorBody(reason: String, message: String = "denied") -> Data {
        let json = """
            {"error":{"code":403,"message":"\(message)",
            "errors":[{"reason":"\(reason)","message":"\(message)","domain":"global"}]}}
            """
        return Data(json.utf8)
    }
}

/// A `ContentDownloading` that answers from a script and records every request.
///
/// It runs the transfer off the calling thread on purpose: a transport that completed inline would
/// make "the `Progress` is returned before the transfer completes" (clause 1) unfalsifiable —
/// every assertion would pass on an implementation that never returned early at all.
final class ScriptedContentDownloader: ContentDownloading, @unchecked Sendable {
    enum Outcome {
        /// A successful body, delivered in `chunks` pieces so progress has something to advance
        /// through.
        case body(Data, chunks: Int)
        /// A body of `totalBytes` that is never materialised in memory anywhere — the AC4 lane.
        case synthesised(totalBytes: Int64, chunkBytes: Int)
        case status(Int, body: Data)
        case transport(NSError)
        /// Starts and never finishes. What a cancellation test needs.
        case stall
    }

    private let lock = NSLock()
    private var script: [Outcome]
    private var recordedRequests: [ContentDownloadRequest] = []
    private var recordedDestinations: [URL] = []
    /// Runs between chunks. The throttle AC3 needs, and the hook a race test cancels from.
    var betweenChunks: (@Sendable (Int64) -> Void)?

    init(_ script: [Outcome]) { self.script = script }

    var requests: [ContentDownloadRequest] { lock.withLock { recordedRequests } }
    var destinations: [URL] { lock.withLock { recordedDestinations } }

    private func nextOutcome() -> Outcome {
        lock.withLock {
            guard script.count > 1 else { return script.first ?? .stall }
            return script.removeFirst()
        }
    }

    func startDownload(
        _ request: ContentDownloadRequest,
        to destination: URL,
        observer: ContentDownloadObserver
    ) -> ContentDownloadHandle {
        lock.withLock {
            recordedRequests.append(request)
            recordedDestinations.append(destination)
        }
        let outcome = nextOutcome()
        let handle = Handle()
        DispatchQueue.global().async { [betweenChunks] in
            switch outcome {
            case let .body(data, chunks):
                Self.stream(
                    total: Int64(data.count),
                    chunkBytes: max(1, data.count / max(1, chunks)),
                    filler: { offset, length in
                        data.subdata(in: Int(offset)..<Int(offset) + length)
                    },
                    to: destination,
                    observer: observer,
                    handle: handle,
                    betweenChunks: betweenChunks
                )

            case let .synthesised(totalBytes, chunkBytes):
                let chunk = Data(repeating: 0x5A, count: chunkBytes)
                Self.stream(
                    total: totalBytes,
                    chunkBytes: chunkBytes,
                    filler: { _, length in
                        length == chunkBytes ? chunk : chunk.prefix(length)
                    },
                    to: destination,
                    observer: observer,
                    handle: handle,
                    betweenChunks: betweenChunks
                )

            case let .status(status, body):
                observer.didReceiveResponse(status, Int64(body.count))
                observer.didFinish(
                    .success(
                        ContentDownloadResult(
                            status: status,
                            bytesWritten: 0,
                            errorBodyPrefix: body
                        )
                    )
                )

            case let .transport(error):
                observer.didFinish(.failure(error))

            case .stall:
                handle.awaitCancellation()
                observer.didFinish(
                    .failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
                )
            }
        }
        return handle
    }

    /// Writes to disk a chunk at a time. Nothing here accumulates, which is what lets the same
    /// double drive a 12-byte fixture and a 10 GB one.
    private static func stream(
        total: Int64,
        chunkBytes: Int,
        filler: (Int64, Int) -> Data,
        to destination: URL,
        observer: ContentDownloadObserver,
        handle: Handle,
        betweenChunks: (@Sendable (Int64) -> Void)?
    ) {
        observer.didReceiveResponse(200, total)
        guard let output = try? FileHandle(forWritingTo: destination) else {
            observer.didFinish(
                .failure(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT)))
            )
            return
        }
        var written: Int64 = 0
        while written < total {
            if handle.isCancelled {
                try? output.close()
                observer.didFinish(
                    .failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
                )
                return
            }
            let length = Int(min(Int64(chunkBytes), total - written))
            output.write(filler(written, length))
            written += Int64(length)
            observer.didWriteBytes(written)
            betweenChunks?(written)
        }
        try? output.close()
        observer.didFinish(.success(ContentDownloadResult(status: 200, bytesWritten: written)))
    }

    final class Handle: ContentDownloadHandle, @unchecked Sendable {
        private let lock = NSLock()
        private let semaphore = DispatchSemaphore(value: 0)
        private var cancelled = false

        var isCancelled: Bool { lock.withLock { cancelled } }

        func cancel() {
            lock.withLock { cancelled = true }
            semaphore.signal()
        }

        func awaitCancellation() { semaphore.wait() }
    }
}

/// A `WorkspaceContentProviding` that records that it was reached — AC12's other half.
final class RecordingWorkspaceProvider: WorkspaceContentProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []

    var reachedFileIds: [String] { lock.withLock { seen } }

    func fetchWorkspaceContents(
        _ request: WorkspaceContentRequest,
        completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        lock.withLock { seen.append(request.row.fileId) }
        return UnavailableWorkspaceContentProvider()
            .fetchWorkspaceContents(request, completionHandler: completionHandler)
    }
}

/// A recording sleeper, so clause 14's retry budget is assertable without waiting for it.
final class RecordingFetchSleeper: Sleeping, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []

    var slept: [TimeInterval] { lock.withLock { recorded } }

    func sleep(_ duration: TimeInterval) async throws {
        lock.withLock { recorded.append(duration) }
    }
}

/// A clock a test moves by hand, so the 10-second budget is reached in no time at all.
final class SteppingClock: DateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    /// Added to `now()` on every read, so a retry loop advances without a real wait.
    var stepPerRead: TimeInterval = 0

    func now() -> Date {
        lock.withLock {
            let value = current
            current = current.addingTimeInterval(stepPerRead)
            return value
        }
    }
}

extension XCTestCase {
    /// Builds a `ContentFetcher` over the real store, with everything else injected.
    func makeContentFetcher(
        store: ExtensionStore,
        transport: ContentDownloading,
        stagingDirectory: URL,
        workspaceProvider: WorkspaceContentProviding = UnavailableWorkspaceContentProvider(),
        recoveryNotifier: FetchRecoveryNotifying = InMemoryFetchRecoveryNotifier(),
        sink: LogSink = CapturingLogSink(),
        tuning: ContentFetcher.Tuning = ContentFetcher.Tuning(),
        clock: DateProviding = SteppingClock(),
        sleeper: Sleeping = RecordingFetchSleeper(),
        accessToken: @escaping ContentFetcher.AccessTokenProvider = { _ in "test-token" }
    ) -> ContentFetcher {
        ContentFetcher(
            domainId: FetchFixtures.domainId,
            domainIdentifier: FetchFixtures.domainIdentifier,
            store: store,
            transport: transport,
            accessToken: accessToken,
            stagingDirectory: { stagingDirectory },
            workspaceProvider: workspaceProvider,
            recoveryNotifier: recoveryNotifier,
            log: FetchLog(sink: sink),
            tuning: tuning,
            clock: clock,
            sleeper: sleeper
        )
    }
}

/// Collects one `fetchContents`-shaped completion, and counts how many times it was called.
final class FetchOutcomeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(URL?, NSFileProviderItem?, Error?)] = []
    private let expectation: XCTestExpectation
    /// The progress reading taken *inside* the completion handler — what AC3 needs, because a
    /// reading taken afterwards cannot distinguish "advanced during" from "set at the end".
    private(set) var completedUnitCountAtCompletion: Int64 = -1
    private var progress: Progress?

    init(expectation: XCTestExpectation) { self.expectation = expectation }

    func attach(to progress: Progress) { self.progress = progress }

    var handler: (URL?, NSFileProviderItem?, Error?) -> Void {
        { [weak self] url, item, error in
            guard let self else { return }
            self.lock.withLock {
                if self.calls.isEmpty {
                    self.completedUnitCountAtCompletion = self.progress?.completedUnitCount ?? -1
                }
                self.calls.append((url, item, error))
            }
            self.expectation.fulfill()
        }
    }

    var callCount: Int { lock.withLock { calls.count } }
    var url: URL? { lock.withLock { calls.first?.0 } }
    var item: NSFileProviderItem? { lock.withLock { calls.first?.1 } }
    var error: NSError? { lock.withLock { calls.first?.2 as NSError? } }
}
