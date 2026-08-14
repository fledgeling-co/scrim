import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Scaffolding for the SCR-0005 suite.
///
/// The Drive client is a recording double rather than a stub with canned answers: several criteria
/// (AC2's page sizes, AC14's byte-identical tokens, AC7's single signal) are assertions about the
/// *requests* the extension made, not only about what came back.
enum EnumerationFixtures {
    static let domainId = "domain-scr0005"
    static let domainIdentifier = "11111111-2222-3333-4444-555555555555"

    static func makeStore(_ function: StaticString = #function) throws -> (
        store: ExtensionStore, directory: URL
    ) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0005Tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        return (store, directory)
    }

    static func file(
        id: String,
        name: String,
        parents: [String] = ["root"],
        mimeType: String = DriveMimeType.binary,
        trashed: Bool = false,
        version: Int64 = 1,
        md5: String? = "d41d8cd98f00b204e9800998ecf8427e",
        driveId: String? = nil
    ) -> DriveFile {
        DriveFile(
            id: id,
            name: name,
            mimeType: mimeType,
            parents: parents,
            trashed: trashed,
            driveId: driveId,
            version: version,
            modifiedTime: "2026-08-15T10:00:00.000Z",
            size: 1_024,
            md5Checksum: md5,
            headRevisionId: md5 == nil ? nil : "rev-\(id)"
        )
    }
}

/// A `DriveListing` that answers from a script and records every request.
final class RecordingDriveClient: DriveListing, @unchecked Sendable {
    struct Recorded {
        var fileListRequests: [DriveFileListRequest] = []
        var searchRequests: [DriveSearchRequest] = []
        /// The largest number of search calls that were inside `searchFiles` at once. R8 says at
        /// most one per enumerator, and a count of 1 is only meaningful because the double takes
        /// long enough for a concurrent implementation to overlap.
        var maximumConcurrentSearches = 0
        /// How many times a search call was cancelled while in flight (AC7).
        var searchCancellations = 0
        var changeListRequests: [DriveChangeListRequest] = []
        var startPageTokenScopes: [ChangeLogScope] = []
        var sharedDriveRequests = 0
        /// SCR-0011 clause 22 — every `files.get` this feature issues, with the resource key it
        /// carried. The pair is what the resource-key criterion asserts: the header is easy to
        /// omit and the omission hides, because `webViewLink` embeds the key so open-in-browser
        /// keeps working while resolution fails.
        var fileGetRequests: [(id: String, resourceKey: String?)] = []
        var exportFormatsRequests = 0
    }

    private let lock = NSLock()
    private var recorded = Recorded()

    /// Answers, keyed by the parent the request names. Each entry is a queue: the first call takes
    /// the first page, the second the second, so a multi-page folder is expressed as a list.
    var fileListPages: [String: [DriveFileListPage]] = [:]
    /// Generates a page on demand instead of holding a scripted one. AC6 needs it: a scripted
    /// 100,000-file corpus is tens of megabytes resident *in the double*, so a memory measurement
    /// taken against it measures the harness rather than the enumerator.
    var fileListGenerator: (@Sendable (DriveFileListRequest) -> DriveFileListPage)?
    var trashPages: [DriveFileListPage] = []
    var sharedDrives: [DriveSharedDrive] = []
    var startPageTokens: [String: String] = [:]
    /// Change pages per log scope, taken in order.
    var changePages: [String: [DriveChangePage]] = [:]
    /// Search pages, taken in order. An exhausted queue answers with an empty final page.
    var searchPages: [DriveFileListPage] = []
    /// Failures to raise from `searchFiles` instead of answering, taken in order.
    var searchFailures: [DriveFailure?] = []
    /// How long `searchFiles` takes before answering. Non-zero by default so a concurrency
    /// assertion has a window in which to observe an overlap — with an instantaneous double,
    /// "never two in flight" is true of every implementation.
    var searchDelay: TimeInterval = 0.02
    /// When true, `searchFiles` never answers: it waits until the task is cancelled, records the
    /// cancellation and throws. AC7's instrument.
    var searchHoldsUntilCancelled = false
    private var inFlightSearches = 0
    /// Failures to raise instead of answering, per call kind. Each is taken once, in order.
    var changeListFailures: [DriveFailure] = []
    var sharedDriveFailure: DriveFailure?
    /// SCR-0011 — `files.get` answers keyed by file id, and failures taken in order.
    var files: [String: DriveFile] = [:]
    var fileGetFailures: [String: DriveFailure] = [:]
    /// SCR-0011 clause 16 — what `about.get` returns, and a failure to raise instead.
    var exportFormats: [String: [String]] = [:]
    var exportFormatsFailure: DriveFailure?

    func snapshot() -> Recorded {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    /// SCR-0012 R3 — this suite never exercises the thumbnail fallback, and a double that answered
    /// it would hide an enumerator that started making one.
    func thumbnailMetadata(
        _ request: DriveThumbnailMetadataRequest
    ) async throws -> DriveThumbnailMetadata {
        XCTFail("SCR-0005 made an unexpected thumbnail files.get for \(request.fileId)")
        return DriveThumbnailMetadata()
    }

    func listFiles(_ request: DriveFileListRequest) async throws -> DriveFileListPage {
        lock.lock()
        recorded.fileListRequests.append(request)
        lock.unlock()

        if request.trashedOnly {
            lock.lock()
            let page = trashPages.isEmpty ? nil : trashPages.removeFirst()
            lock.unlock()
            return page ?? DriveFileListPage(files: [])
        }
        lock.lock()
        let generator = fileListGenerator
        lock.unlock()
        if let generator { return generator(request) }
        lock.lock()
        let page = fileListPages[request.parentId]?.isEmpty == false
            ? fileListPages[request.parentId]!.removeFirst()
            : nil
        lock.unlock()
        return page ?? DriveFileListPage(files: [])
    }

    func searchFiles(_ request: DriveSearchRequest) async throws -> DriveFileListPage {
        lock.lock()
        recorded.searchRequests.append(request)
        inFlightSearches += 1
        recorded.maximumConcurrentSearches = max(
            recorded.maximumConcurrentSearches,
            inFlightSearches
        )
        let holds = searchHoldsUntilCancelled
        let delay = searchDelay
        let failure = searchFailures.isEmpty ? nil : searchFailures.removeFirst()
        // A call that fails takes no page off the queue: the page it would have answered with is
        // what the retry is for, and consuming it here would make every retry answer empty.
        let page = failure == nil && !searchPages.isEmpty ? searchPages.removeFirst() : nil
        lock.unlock()

        defer {
            lock.lock()
            inFlightSearches -= 1
            lock.unlock()
        }

        if holds {
            await withTaskCancellationHandler {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000)
                }
            } onCancel: {
                lock.lock()
                recorded.searchCancellations += 1
                lock.unlock()
            }
            throw CancellationError()
        }

        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        if let failure { throw failure }
        return page ?? DriveFileListPage(files: [])
    }

    func listSharedDrives(pageToken: String?, pageSize: Int) async throws -> DriveSharedDrivePage {        lock.lock()
        recorded.sharedDriveRequests += 1
        let failure = sharedDriveFailure
        let drives = sharedDrives
        lock.unlock()
        if let failure { throw failure }
        return DriveSharedDrivePage(drives: drives)
    }

    func startPageToken(scope: ChangeLogScope) async throws -> String {
        lock.lock()
        recorded.startPageTokenScopes.append(scope)
        let token = startPageTokens[scope.storeScope]
        lock.unlock()
        return token ?? "start-\(scope.storeScope)"
    }

    func listChanges(_ request: DriveChangeListRequest) async throws -> DriveChangePage {
        lock.lock()
        recorded.changeListRequests.append(request)
        let failure = changeListFailures.isEmpty ? nil : changeListFailures.removeFirst()
        let page = changePages[request.scope.storeScope]?.isEmpty == false
            ? changePages[request.scope.storeScope]!.removeFirst()
            : nil
        lock.unlock()
        if let failure { throw failure }
        return page ?? DriveChangePage(changes: [], newStartPageToken: request.pageToken)
    }

    func file(id: String, resourceKey: String?) async throws -> DriveFile {
        lock.lock()
        recorded.fileGetRequests.append((id: id, resourceKey: resourceKey))
        let failure = fileGetFailures[id]
        let file = files[id]
        lock.unlock()
        if let failure { throw failure }
        guard let file else {
            // An unscripted id is a 404, which is clause 24's own door rather than a harness
            // convenience — a test that forgets to seed a target gets the fallback it asked for.
            throw DriveFailure.transient(status: 404, detail: "no such file: \(id)")
        }
        return file
    }

    func exportFormats() async throws -> [String: [String]] {
        lock.lock()
        recorded.exportFormatsRequests += 1
        let failure = exportFormatsFailure
        let formats = exportFormats
        lock.unlock()
        if let failure { throw failure }
        return formats
    }
}

/// AC7's instrument. It records the container it was asked to signal, which is the half a real
/// `NSFileProviderManager` cannot answer — and the negative half (that no folder identifier was
/// ever passed) is only assertable because `SyncSignalling` has no member that could carry one.
final class RecordingSignalling: SyncSignalling, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var workingSetSignals: [String] = []

    func signalWorkingSet(domainId: String) async throws {
        lock.lock()
        workingSetSignals.append(domainId)
        lock.unlock()
    }
}

/// Hands out a fixed sequence, so "the sub-second component differs between retries" is a
/// deterministic assertion rather than a coin toss. (`RecordingJitter` in `Auth/TestDoubles.swift`
/// returns one fraction of every range, which cannot express "different each time".)
final class SequenceJitter: JitterSource, @unchecked Sendable {
    private let lock = NSLock()
    private let values: [TimeInterval]
    private var index = 0

    init(values: [TimeInterval]) { self.values = values }

    func sample(in range: ClosedRange<TimeInterval>) -> TimeInterval {
        lock.lock()
        let value = values[index % values.count]
        index += 1
        lock.unlock()
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

final class MutableReachability: NetworkReachability, @unchecked Sendable {
    private let lock = NSLock()
    private var reachable: Bool

    init(isReachable: Bool = true) { self.reachable = isReachable }

    var isReachable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return reachable
    }

    func set(_ value: Bool) {
        lock.lock()
        reachable = value
        lock.unlock()
    }
}
