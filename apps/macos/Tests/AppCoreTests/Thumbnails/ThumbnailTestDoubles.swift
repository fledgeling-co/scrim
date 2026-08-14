import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Scaffolding for the SCR-0012 suite.
///
/// **The store row is the fixture that matters.** A Drive fake that injects `thumbnailLink`s passes
/// AC1 over a domain that would be blank in production — that is exactly how this feature nearly
/// shipped with every criterion green and no previews in Finder. So the fixtures below build
/// *rows*, and the Drive double is only ever the `files.get` fallback.
enum ThumbnailFixtures {
    static let domainId = "domain-scr0012"
    static let domainIdentifier = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"

    static func identifier(_ fileId: String) -> String {
        DriveItemIdentifier(
            domainIdentifier: domainIdentifier,
            driveId: nil,
            fileId: fileId
        )!.rawValue
    }

    static func makeStore() throws -> (store: ExtensionStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0012Tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        return (store, directory)
    }

    static func makeCacheDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0012Cache", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// A row exactly as SCR-0005 writes one.
    static func row(
        fileId: String,
        name: String = "photo.jpg",
        mimeType: String = DriveMimeType.binary,
        thumbnailLink: String? = nil,
        thumbnailVersion: String? = nil,
        hasThumbnail: Bool = false,
        resourceKey: String? = nil
    ) -> Item {
        Item(
            fileId: fileId,
            domainId: domainId,
            parentId: "root",
            name: name,
            mimeType: mimeType,
            remoteSize: 1_024,
            contentVersion: "v1",
            isWorkspaceDoc: mimeType.hasPrefix(DriveMimeType.workspacePrefix),
            resourceKey: resourceKey,
            thumbnailLink: thumbnailLink,
            thumbnailVersion: thumbnailVersion,
            hasThumbnail: hasThumbnail
        )
    }

    static let allowedLink = "https://lh3.googleusercontent.com/d/abc=s220"

    /// A one-pixel PNG. Real leading bytes, because R9 reads them.
    static let pngBytes: Data = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    ])

    /// HTML claiming to be a PNG — the ordinary shape of an expired-link redirect.
    static let htmlBytes = Data("<!DOCTYPE html><html><body>Sign in</body></html>".utf8)
}

/// The App Group locator, pointed at a temp directory.
struct FixedAppGroupLocation: AppGroupLocating {
    let directory: URL
    func storeDirectory() throws -> URL { directory }
}

/// A sleeper that records the intervals and never waits. Backoff and admission are then assertable
/// without the wall clock, and a 200-item batch does not take a minute.
///
/// When given a clock it **advances it by the slept interval**, which is what makes a backoff
/// deterministic rather than a real 12-second wait: the scheduler's `notBefore` is compared against
/// that clock, so a recorded sleep is also an elapsed one.
final class ThumbnailSleeper: Sleeping, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []
    private let clock: ThumbnailClock?

    init(clock: ThumbnailClock? = nil) { self.clock = clock }

    var intervals: [TimeInterval] { lock.withLock { recorded } }

    func sleep(_ duration: TimeInterval) async throws {
        lock.withLock { recorded.append(duration) }
        clock?.advance(duration)
        await Task.yield()
    }
}

/// Jitter that always samples the ceiling, so a backoff assertion is exact.
struct CeilingJitter: JitterSource {
    func sample(in range: ClosedRange<TimeInterval>) -> TimeInterval { range.upperBound }
}

/// A clock that can be moved by hand.
final class ThumbnailClock: DateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_770_000_000)) { current = start }

    func now() -> Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

// MARK: - Drive

/// The `files.get` fallback, recorded. Everything else throws: R3 says `thumbnailMetadata` is the
/// only Drive call this path makes, and a double that quietly answers a `files.list` would hide a
/// path that made one.
final class RecordingThumbnailDrive: DriveListing, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [DriveThumbnailMetadataRequest] = []
    /// Answers, taken in order. An exhausted queue repeats the last one.
    var answers: [DriveThumbnailMetadata] = []
    var failure: Error?

    var requests: [DriveThumbnailMetadataRequest] { lock.withLock { recorded } }
    var requestCount: Int { lock.withLock { recorded.count } }

    func thumbnailMetadata(
        _ request: DriveThumbnailMetadataRequest
    ) async throws -> DriveThumbnailMetadata {
        let answer: DriveThumbnailMetadata? = lock.withLock {
            recorded.append(request)
            if answers.count > 1 { return answers.removeFirst() }
            return answers.first
        }
        if let failure { throw failure }
        return answer ?? DriveThumbnailMetadata()
    }

    private struct Unexpected: Error { let call: String }

    func listFiles(_ request: DriveFileListRequest) async throws -> DriveFileListPage {
        throw Unexpected(call: "listFiles")
    }
    func searchFiles(_ request: DriveSearchRequest) async throws -> DriveFileListPage {
        throw Unexpected(call: "searchFiles")
    }
    func listSharedDrives(pageToken: String?, pageSize: Int) async throws -> DriveSharedDrivePage {
        throw Unexpected(call: "listSharedDrives")
    }
    func startPageToken(scope: ChangeLogScope) async throws -> String {
        throw Unexpected(call: "startPageToken")
    }
    func listChanges(_ request: DriveChangeListRequest) async throws -> DriveChangePage {
        throw Unexpected(call: "listChanges")
    }
    func file(id: String, resourceKey: String?) async throws -> DriveFile {
        throw Unexpected(call: "file")
    }
    func exportFormats() async throws -> [String: [String]] {
        throw Unexpected(call: "exportFormats")
    }
}

// MARK: - Transport

/// One scripted response.
struct ScriptedThumbnailResponse {
    var status: Int
    var body: Data
    var declaredContentLength: Int64?
    var retryAfter: TimeInterval?
    var failure: ThumbnailTransportError?

    static func image(_ body: Data = ThumbnailFixtures.pngBytes) -> ScriptedThumbnailResponse {
        ScriptedThumbnailResponse(status: 200, body: body)
    }
    static func status(_ code: Int, retryAfter: TimeInterval? = nil) -> ScriptedThumbnailResponse {
        ScriptedThumbnailResponse(status: code, body: Data(), retryAfter: retryAfter)
    }
    static func failing(_ error: ThumbnailTransportError) -> ScriptedThumbnailResponse {
        ScriptedThumbnailResponse(status: 0, body: Data(), failure: error)
    }
}

/// The recording transport.
///
/// It streams for real — it writes the scripted body to the destination in `chunkBytes` slices and
/// reports the largest slice it held — because AC17 asserts the *per-fetch peak*, and a double that
/// reported a constant would pass over an implementation that buffered the lot.
final class ScriptedThumbnailTransport: ThumbnailStreaming, @unchecked Sendable {
    struct Observation {
        var request: ThumbnailRequest
        var bytesRead: Int64
        var peakResidentBytes: Int
    }

    private let lock = NSLock()
    private var recorded: [Observation] = []
    private var inFlight = 0
    private var maximumConcurrent = 0
    /// Responses per identifier-bearing URL. Keyed by URL string; taken in order, last repeats.
    var responses: [String: [ScriptedThumbnailResponse]] = [:]
    var fallback: ScriptedThumbnailResponse = .image()
    /// A per-request delay, so a concurrency assertion has a window in which to observe overlap.
    var delay: TimeInterval = 0
    /// When set, a fetch blocks until this is cleared — AC6's instrument.
    var blocks = false
    /// After this many requests, every further one reports `batchFailure` — AC9b's instrument.
    var globalFailureAfter: Int?

    var observations: [Observation] { lock.withLock { recorded } }
    var requestCount: Int { lock.withLock { recorded.count } }
    var maximumObservedConcurrency: Int { lock.withLock { maximumConcurrent } }
    var requestedURLs: [String] { lock.withLock { recorded.map(\.request.url.absoluteString) } }
    var bearerTokens: [String?] {
        lock.withLock { recorded.map { $0.request.headers["Authorization"] } }
    }

    func release() { lock.withLock { blocks = false } }

    func stream(
        _ request: ThumbnailRequest,
        to destination: URL,
        chunkBytes: Int,
        byteCap: Int64
    ) async -> Result<ThumbnailStreamReport, Error> {
        let index: Int = lock.withLock {
            inFlight += 1
            maximumConcurrent = max(maximumConcurrent, inFlight)
            return recorded.count
        }
        defer { lock.withLock { inFlight -= 1 } }

        while lock.withLock({ blocks }) {
            try? await Task.sleep(nanoseconds: 1_000_000)
            if Task.isCancelled { break }
        }
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }

        let response: ScriptedThumbnailResponse = lock.withLock {
            let key = request.url.absoluteString
            guard var queue = responses[key], !queue.isEmpty else { return fallback }
            let next = queue.count > 1 ? queue.removeFirst() : queue[0]
            responses[key] = queue
            return next
        }

        if let limit = globalFailureAfter, index >= limit {
            lock.withLock {
                recorded.append(Observation(request: request, bytesRead: 0, peakResidentBytes: 0))
            }
            return .failure(ThumbnailTransportError.batchFailure(domain: NSURLErrorDomain, code: -1009))
        }

        if let failure = response.failure {
            lock.withLock {
                recorded.append(Observation(request: request, bytesRead: 0, peakResidentBytes: 0))
            }
            return .failure(failure)
        }

        // R11's short-cut — a declared length over the cap opens no body at all.
        if let declared = response.declaredContentLength, declared > byteCap {
            lock.withLock {
                recorded.append(Observation(request: request, bytesRead: 0, peakResidentBytes: 0))
            }
            return .success(
                ThumbnailStreamReport(
                    status: response.status,
                    bytesRead: 0,
                    exceededByteCap: true,
                    peakResidentBytes: 0,
                    retryAfter: response.retryAfter
                )
            )
        }

        guard (200..<300).contains(response.status) else {
            lock.withLock {
                recorded.append(
                    Observation(
                        request: request,
                        bytesRead: Int64(response.body.count),
                        peakResidentBytes: response.body.count
                    )
                )
            }
            return .success(
                ThumbnailStreamReport(
                    status: response.status,
                    bytesRead: Int64(response.body.count),
                    peakResidentBytes: response.body.count,
                    retryAfter: response.retryAfter
                )
            )
        }

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: destination) else {
            return .failure(
                ThumbnailTransportError.transport(
                    domain: NSCocoaErrorDomain,
                    code: NSFileWriteUnknownError
                )
            )
        }
        defer { try? handle.close() }

        var written: Int64 = 0
        var peak = 0
        var offset = 0
        while offset < response.body.count {
            let end = min(offset + chunkBytes, response.body.count)
            let chunk = response.body.subdata(in: offset..<end)
            if written + Int64(chunk.count) > byteCap {
                // Abandoned mid-stream: nothing further is read.
                peak = max(peak, chunk.count)
                written += Int64(chunk.count)
                lock.withLock {
                    recorded.append(
                        Observation(request: request, bytesRead: written, peakResidentBytes: peak)
                    )
                }
                return .success(
                    ThumbnailStreamReport(
                        status: response.status,
                        bytesRead: written,
                        exceededByteCap: true,
                        peakResidentBytes: peak,
                        retryAfter: response.retryAfter
                    )
                )
            }
            peak = max(peak, chunk.count)
            try? handle.write(contentsOf: chunk)
            written += Int64(chunk.count)
            offset = end
        }
        lock.withLock {
            recorded.append(
                Observation(request: request, bytesRead: written, peakResidentBytes: peak)
            )
        }
        return .success(
            ThumbnailStreamReport(
                status: response.status,
                bytesRead: written,
                peakResidentBytes: peak,
                retryAfter: response.retryAfter
            )
        )
    }
}

// MARK: - Auth

final class RecordingThumbnailTokens: ThumbnailTokenProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []
    var token = "token-1"
    var refreshedToken = "token-2"
    var failure: Error?

    var calls: [Bool] { lock.withLock { recorded } }
    var forcedRefreshCount: Int { lock.withLock { recorded.filter { $0 }.count } }

    func accessToken(forcingRefresh: Bool) async throws -> String {
        lock.withLock { recorded.append(forcingRefresh) }
        if let failure { throw failure }
        return forcingRefresh ? refreshedToken : token
    }
}

// MARK: - Store write-back

final class RecordingThumbnailMetadataRecorder: ThumbnailMetadataRecording, @unchecked Sendable {
    struct Record: Equatable {
        var fileId: String
        var link: String?
        var version: String?
        var hasThumbnail: Bool
    }

    private let lock = NSLock()
    private var recorded: [Record] = []
    var records: [Record] { lock.withLock { recorded } }

    func recordThumbnailMetadata(
        domainId: String,
        fileId: String,
        thumbnailLink: String?,
        thumbnailVersion: String?,
        hasThumbnail: Bool
    ) throws {
        lock.withLock {
            recorded.append(
                Record(
                    fileId: fileId,
                    link: thumbnailLink,
                    version: thumbnailVersion,
                    hasThumbnail: hasThumbnail
                )
            )
        }
    }
}

// MARK: - The content collaborator (R2 / AC1)

/// **The only route from `AppCore` to item content.** `ContentDownloading` is the seam SCR-0006's
/// fetcher transfers through; a thumbnail path that materialized anything would have to reach it.
///
/// The recorder carries a positive control in `NoRouteToContentTests`: the same instance, driven by
/// a `ContentFetcher`, records a non-zero count. Without that, a module that never references the
/// collaborator and a recorder that silently records nothing are indistinguishable.
final class RecordingContentCollaborator: ContentDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ContentDownloadRequest] = []

    var callCount: Int { lock.withLock { recorded.count } }
    var requests: [ContentDownloadRequest] { lock.withLock { recorded } }

    func startDownload(
        _ request: ContentDownloadRequest,
        to destination: URL,
        observer: ContentDownloadObserver
    ) -> ContentDownloadHandle {
        lock.withLock { recorded.append(request) }
        observer.didReceiveResponse(200, 0)
        observer.didFinish(.success(ContentDownloadResult(status: 200, bytesWritten: 0)))
        return NoopDownloadHandle()
    }
}

final class NoopDownloadHandle: ContentDownloadHandle, @unchecked Sendable {
    func cancel() {}
}

// MARK: - Assembly

/// One assembled service plus the doubles behind it, so a test names only what it varies.
struct ThumbnailHarness {
    let store: ExtensionStore
    let storeDirectory: URL
    let cacheDirectory: URL
    let drive: RecordingThumbnailDrive
    let transport: ScriptedThumbnailTransport
    let tokens: RecordingThumbnailTokens
    let recorder: RecordingThumbnailMetadataRecorder
    let cache: DiskThumbnailCache
    let scheduler: ThumbnailScheduler
    let interactiveFetches: MutableInteractiveFetchCount
    let sleeper: ThumbnailSleeper
    let service: ThumbnailService
    let configuration: ThumbnailConfiguration

    static func make(
        rows: [Item] = [],
        configuration: ThumbnailConfiguration = ThumbnailConfiguration(
            admissionPollInterval: 0.001
        ),
        transport: ScriptedThumbnailTransport = ScriptedThumbnailTransport(),
        drive: RecordingThumbnailDrive = RecordingThumbnailDrive(),
        cache: DiskThumbnailCache? = nil,
        cacheDirectory: URL? = nil,
        clock: DateProviding = SystemClock(),
        sleeper: ThumbnailSleeper? = nil
    ) throws -> ThumbnailHarness {
        let (store, storeDirectory) = try ThumbnailFixtures.makeStore()
        if !rows.isEmpty { try store.upsertItems(rows) }
        let cacheDir = try cacheDirectory ?? ThumbnailFixtures.makeCacheDirectory()
        let diskCache =
            cache
            ?? DiskThumbnailCache(
                location: FixedAppGroupLocation(directory: cacheDir),
                configuration: configuration,
                clock: clock
            )
        let tokens = RecordingThumbnailTokens()
        let recorder = RecordingThumbnailMetadataRecorder()
        let interactive = MutableInteractiveFetchCount()
        let sleeper = sleeper ?? ThumbnailSleeper()
        let scheduler = ThumbnailScheduler(
            label: "thumbnails",
            configuration: configuration,
            transport: transport,
            interactiveFetches: interactive,
            clock: clock,
            sleeper: sleeper,
            jitter: CeilingJitter()
        )
        let service = ThumbnailService(
            domainId: ThumbnailFixtures.domainId,
            domainIdentifier: ThumbnailFixtures.domainIdentifier,
            store: store,
            drive: drive,
            cache: diskCache,
            scheduler: scheduler,
            tokens: tokens,
            metadataRecorder: recorder,
            configuration: configuration
        )
        return ThumbnailHarness(
            store: store,
            storeDirectory: storeDirectory,
            cacheDirectory: cacheDir,
            drive: drive,
            transport: transport,
            tokens: tokens,
            recorder: recorder,
            cache: diskCache,
            scheduler: scheduler,
            interactiveFetches: interactive,
            sleeper: sleeper,
            service: service,
            configuration: configuration
        )
    }

    func tearDown() {
        store.close()
        try? FileManager.default.removeItem(at: storeDirectory)
        try? FileManager.default.removeItem(at: cacheDirectory)
    }
}

/// What one batch produced. Every assertion in the suite reads this rather than a shared mutable.
final class BatchResult: @unchecked Sendable {
    struct PerItem {
        var identifier: String
        var data: Data?
        var error: Error?
    }

    private let lock = NSLock()
    private var items: [PerItem] = []
    private var completions: [Error?] = []
    let finished = XCTestExpectation(description: "completionHandler")

    var perItem: [PerItem] { lock.withLock { items } }
    var completionCalls: Int { lock.withLock { completions.count } }
    var completionError: Error? { lock.withLock { completions.first ?? nil } }
    var itemsWithImages: [PerItem] { perItem.filter { $0.data != nil } }
    var itemsWithErrors: [PerItem] { perItem.filter { $0.error != nil } }
    var itemsWithNothing: [PerItem] { perItem.filter { $0.data == nil && $0.error == nil } }

    func record(_ identifier: String, _ data: Data?, _ error: Error?) {
        lock.withLock { items.append(PerItem(identifier: identifier, data: data, error: error)) }
    }

    func complete(_ error: Error?) {
        lock.withLock { completions.append(error) }
        finished.fulfill()
    }

    /// The count of per-item handlers that ran, before the completion handler was called.
    var handlerCount: Int { lock.withLock { items.count } }
}

extension XCTestCase {
    /// Runs one batch and waits for its `completionHandler`. Returns the progress so a test can
    /// assert the counter, and the result so it can assert the callbacks.
    @discardableResult
    func runBatch(
        _ service: ThumbnailService,
        identifiers: [String],
        timeout: TimeInterval = 10,
        beforeWaiting: ((Progress, BatchResult) -> Void)? = nil
    ) -> (progress: Progress, result: BatchResult) {
        let result = BatchResult()
        let progress = service.fetchThumbnails(
            for: identifiers,
            perThumbnail: { identifier, data, error in result.record(identifier, data, error) },
            completion: { error in result.complete(error) }
        )
        beforeWaiting?(progress, result)
        wait(for: [result.finished], timeout: timeout)
        return (progress, result)
    }
}
