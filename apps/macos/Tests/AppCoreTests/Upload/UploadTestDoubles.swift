import FileProvider
import Foundation
import SyncStore
import UniformTypeIdentifiers
import XCTest

@testable import AppCore

/// Scaffolding for the SCR-0007 suite.
///
/// The Drive writer is a **recording** double rather than a stub with canned answers, for the same
/// reason SCR-0005's is: most of this feature's criteria are assertions about the requests that
/// were made — that a rename carried no `uploadType`, that a replayed create issued no
/// `files.list`, that a trash issued no `deleteItem` — and a double that only returns values can
/// answer none of them.
enum UploadFixtures {
    static let domainId = "domain-scr0007"
    static let domainIdentifier = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"

    static func identifier(_ fileId: String, driveId: String? = nil) -> NSFileProviderItemIdentifier
    {
        NSFileProviderItemIdentifier(
            DriveItemIdentifier(
                domainIdentifier: domainIdentifier,
                driveId: driveId,
                fileId: fileId
            )!.rawValue
        )
    }

    static func makeStore(clock: StoreClock = SystemClock()) throws -> (
        store: ExtensionStore, directory: URL
    ) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0007Tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            clock: clock,
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        return (store, directory)
    }

    /// A real file on disk with `bytes` bytes, written in blocks so a 2 GB fixture is a *sparse*
    /// file rather than 2 GB of resident memory in the harness.
    static func makeFile(bytes: Int64, in directory: URL, name: String = "payload.bin") throws -> URL
    {
        let url = directory.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard bytes > 0 else { return url }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        // Grow the file to the requested length without writing it: a sparse file has the size
        // the size checks read, which is what the plan and the row care about.
        try handle.truncate(atOffset: UInt64(bytes))
        return url
    }

    static func file(
        id: String,
        name: String = "report.pdf",
        parents: [String] = ["root"],
        mimeType: String = DriveMimeType.binary,
        trashed: Bool = false,
        version: Int64 = 7,
        md5: String? = "d41d8cd98f00b204e9800998ecf8427e"
    ) -> DriveFile {
        DriveFile(
            id: id,
            name: name,
            mimeType: mimeType,
            parents: parents,
            trashed: trashed,
            version: version,
            modifiedTime: "2026-08-15T10:00:00.000Z",
            size: 1_024,
            md5Checksum: md5,
            headRevisionId: md5 == nil ? nil : "rev-\(id)"
        )
    }
}

/// A minimal `NSFileProviderItem` a test can hand to the coordinator.
final class TestItem: NSObject, NSFileProviderItem {
    var itemIdentifier: NSFileProviderItemIdentifier
    var parentItemIdentifier: NSFileProviderItemIdentifier
    var filename: String
    var contentType: UTType
    var documentSize: NSNumber?
    var contentModificationDate: Date??
    var itemVersion: NSFileProviderItemVersion
    var extendedAttributes: [String: Data]
    /// `tagData` is an **optional** protocol requirement, so the system reaches it through
    /// `respondsToSelector:` rather than through a witness table. A Swift stored property typed
    /// `Data??` is not representable in Objective-C and therefore answers `false` to that check —
    /// the double would silently report "no tags" whatever the test set. `@objc` with an
    /// `NSData?` storage is what makes it visible.
    @objc var tagData: Data?

    init(
        itemIdentifier: NSFileProviderItemIdentifier,
        parentItemIdentifier: NSFileProviderItemIdentifier = .rootContainer,
        filename: String = "report.pdf",
        contentType: UTType = .data,
        documentSize: NSNumber? = nil,
        contentModificationDate: Date? = nil,
        extendedAttributes: [String: Data] = [:],
        tagData: Data? = nil
    ) {
        self.itemIdentifier = itemIdentifier
        self.parentItemIdentifier = parentItemIdentifier
        self.filename = filename
        self.contentType = contentType
        self.documentSize = documentSize
        self.contentModificationDate = contentModificationDate.map { Optional($0) }
        self.itemVersion = NSFileProviderItemVersion(
            contentVersion: Data("cv".utf8),
            metadataVersion: Data("mv".utf8)
        )
        self.extendedAttributes = extendedAttributes
        self.tagData = tagData
        super.init()
    }
}

/// Every Drive write this feature can make, recorded.
final class RecordingDriveWriter: DriveWriting, @unchecked Sendable {
    struct MetadataCall: Equatable {
        var fileId: String?
        var patchJSON: String
        var addParents: [String]
        var removeParents: [String]
    }

    struct ContentCall: Equatable {
        var fileId: String?
        var uploadType: String?
        var addParents: [String]
        var removeParents: [String]
        var byteCount: Int64
    }

    private let lock = NSLock()

    /// A synchronous critical section. Calling `lock()` directly from an `async` function is
    /// unavailable in Swift 6 mode; hopping through a non-async frame is not.
    private func mutate<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private(set) var generateIdsCalls = 0
    private(set) var createCalls: [MetadataCall] = []
    private(set) var updateCalls: [MetadataCall] = []
    private(set) var uploadCalls: [ContentCall] = []
    private(set) var sessionStarts: [ContentCall] = []
    private(set) var chunkRanges: [Range<Int64>] = []
    private(set) var probeCount = 0
    private(set) var deletedFileIds: [String] = []
    /// The negative half of AC4: this feature must never issue one, at all.
    private(set) var listCalls = 0

    var idsToGenerate: [String] = ["generated-id"]
    var fileToReturn: DriveFile = UploadFixtures.file(id: "generated-id")
    /// Thrown by the next create, then discarded. `DriveWriteFailure(status: 409)` is what a
    /// replayed pre-generated id gets.
    var createFailures: [DriveWriteFailure] = []
    var updateFailures: [DriveWriteFailure] = []
    var deleteFailures: [DriveWriteFailure] = []
    var uploadFailures: [DriveWriteFailure] = []
    var sessionURI = URL(string: "https://upload.example/session/1")!
    /// Answers for successive `putChunk` calls; the last one repeats.
    var chunkAnswers: [ResumableAnswer] = []
    var probeAnswers: [ResumableAnswer] = []

    func generateFileIds(count: Int) async throws -> [String] {
        mutate {
            generateIdsCalls += 1
            return Array(idsToGenerate.prefix(count))
        }
    }

    func createMetadata(_ patch: DriveMetadataPatch) async throws -> DriveFile {
        let (failure, file) = mutate { () -> (DriveWriteFailure?, DriveFile) in
            createCalls.append(
                MetadataCall(
                    fileId: nil,
                    patchJSON: String(decoding: patch.json(), as: UTF8.self),
                    addParents: [],
                    removeParents: []
                )
            )
            return (createFailures.isEmpty ? nil : createFailures.removeFirst(), fileToReturn)
        }
        if let failure { throw failure }
        return file
    }

    /// Runs at the top of `updateMetadata`, before anything is recorded.
    ///
    /// Exists so a test can place another event *inside* the work rather than racing it from
    /// outside. A cancellation test that calls `progress.cancel()` and then sleeps is sampling
    /// whichever interleaving the machine produced; one that cancels from in here has pinned it.
    var beforeUpdateMetadata: (@Sendable () -> Void)?

    func updateMetadata(
        fileId: String,
        patch: DriveMetadataPatch,
        addParents: [String],
        removeParents: [String]
    ) async throws -> DriveFile {
        beforeUpdateMetadata?()
        let (failure, file) = mutate { () -> (DriveWriteFailure?, DriveFile) in
            updateCalls.append(
                MetadataCall(
                    fileId: fileId,
                    patchJSON: String(decoding: patch.json(), as: UTF8.self),
                    addParents: addParents,
                    removeParents: removeParents
                )
            )
            return (updateFailures.isEmpty ? nil : updateFailures.removeFirst(), fileToReturn)
        }
        if let failure { throw failure }
        return file
    }

    func uploadWholeFile(
        fileId: String?,
        patch: DriveMetadataPatch,
        plan: UploadPlan,
        fileURL: URL,
        contentType: String,
        addParents: [String],
        removeParents: [String]
    ) async throws -> DriveFile {
        let size =
            (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let (failure, file) = mutate { () -> (DriveWriteFailure?, DriveFile) in
            uploadCalls.append(
                ContentCall(
                    fileId: fileId,
                    uploadType: plan.uploadTypeParameter,
                    addParents: addParents,
                    removeParents: removeParents,
                    byteCount: size
                )
            )
            return (uploadFailures.isEmpty ? nil : uploadFailures.removeFirst(), fileToReturn)
        }
        if let failure { throw failure }
        return file
    }

    func startResumableSession(
        fileId: String?,
        patch: DriveMetadataPatch,
        totalBytes: Int64,
        contentType: String,
        addParents: [String],
        removeParents: [String]
    ) async throws -> URL {
        mutate {
            sessionStarts.append(
                ContentCall(
                    fileId: fileId,
                    uploadType: "resumable",
                    addParents: addParents,
                    removeParents: removeParents,
                    byteCount: totalBytes
                )
            )
            return sessionURI
        }
    }

    func putChunk(
        sessionUri: URL,
        fileURL: URL,
        byteRange: Range<Int64>,
        totalBytes: Int64
    ) async throws -> ResumableAnswer {
        mutate {
            chunkRanges.append(byteRange)
            return chunkAnswers.count > 1
                ? chunkAnswers.removeFirst()
                : (chunkAnswers.first ?? ResumableAnswer(status: 200, file: fileToReturn))
        }
    }

    func probeSession(sessionUri: URL, totalBytes: Int64) async throws -> ResumableAnswer {
        mutate {
            probeCount += 1
            return probeAnswers.count > 1
                ? probeAnswers.removeFirst()
                : (probeAnswers.first ?? ResumableAnswer(status: 200, file: fileToReturn))
        }
    }

    func deleteFile(fileId: String) async throws {
        let failure = mutate { () -> DriveWriteFailure? in
            deletedFileIds.append(fileId)
            return deleteFailures.isEmpty ? nil : deleteFailures.removeFirst()
        }
        if let failure { throw failure }
    }

    var totalRequestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return generateIdsCalls + createCalls.count + updateCalls.count + uploadCalls.count
            + sessionStarts.count + chunkRanges.count + probeCount + deletedFileIds.count
            + listCalls
    }
}

/// An `UploadTransporting` that records the composed `HTTPRequest`, which is what AC5, AC6 and
/// AC11 assert on: the query parameters, the absence of `uploadType`, and the body size.
final class RecordingUploadTransport: UploadTransporting, @unchecked Sendable {
    struct Sent {
        var request: HTTPRequest
        var fileURL: URL?
        var byteRange: Range<Int64>?
        /// Snapshotted at send time. The production path deletes a composed multipart body as
        /// soon as the request returns — correctly — so a test that read it afterwards would find
        /// nothing.
        var bodyOnDisk: Data?
    }

    private let lock = NSLock()
    private(set) var sent: [Sent] = []
    var responses: [UploadResponse] = []

    func send(_ request: HTTPRequest) async throws -> UploadResponse {
        record(Sent(request: request, fileURL: nil, byteRange: nil))
        return next()
    }

    func upload(_ request: HTTPRequest, fromFile fileURL: URL) async throws -> UploadResponse {
        record(
            Sent(
                request: request,
                fileURL: fileURL,
                byteRange: nil,
                bodyOnDisk: try? Data(contentsOf: fileURL)
            )
        )
        return next()
    }

    func upload(
        _ request: HTTPRequest,
        fromFile fileURL: URL,
        byteRange: Range<Int64>
    ) async throws -> UploadResponse {
        record(Sent(request: request, fileURL: fileURL, byteRange: byteRange))
        return next()
    }

    private func record(_ entry: Sent) {
        lock.lock()
        defer { lock.unlock() }
        sent.append(entry)
    }

    private func next() -> UploadResponse {
        lock.lock()
        defer { lock.unlock() }
        if responses.count > 1 { return responses.removeFirst() }
        return responses.first ?? UploadResponse(status: 200, body: Data("{\"id\":\"f\"}".utf8))
    }
}

extension HTTPRequest {
    /// The query as a dictionary, for assertions about what a request carried.
    var queryItems: [String: String] {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var result: [String: String] = [:]
        for item in components?.queryItems ?? [] { result[item.name] = item.value ?? "" }
        return result
    }
}
