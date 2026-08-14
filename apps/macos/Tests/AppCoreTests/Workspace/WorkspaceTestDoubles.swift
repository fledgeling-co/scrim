import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// Scaffolding for the SCR-0011 suite.
enum WorkspaceFixtures {
    static let domainId = "domain-scr0011"
    static let domainIdentifier = "00110011-0011-0011-0011-001100110011"

    static let documentMime = "application/vnd.google-apps.document"
    static let spreadsheetMime = "application/vnd.google-apps.spreadsheet"
    static let presentationMime = "application/vnd.google-apps.presentation"
    static let drawingMime = "application/vnd.google-apps.drawing"
    static let videoMime = "application/vnd.google-apps.video"

    static let docx =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    static let xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"

    static func makeStore() throws -> (store: ExtensionStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0011Tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.syncstore.test.\(UUID().uuidString)"
        )
        return (store, directory)
    }

    static func makeDirectory(_ name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0011-\(name)", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func row(
        fileId: String = "doc-1",
        name: String = "Quarterly plan.gdoc",
        mimeType: String = documentMime,
        webViewLink: String? = "https://docs.google.com/document/d/doc-1/edit",
        thumbnailVersion: String? = "tv-1",
        remoteSize: Int64? = 400_000,
        resourceKey: String? = nil,
        isShortcut: Bool = false,
        shortcutTargetId: String? = nil
    ) -> Item {
        Item(
            fileId: fileId,
            domainId: domainId,
            parentId: "root",
            name: name,
            mimeType: mimeType,
            remoteSize: remoteSize,
            contentVersion: "aabbccdd",
            metadataVersion: "11223344",
            isShortcut: isShortcut,
            shortcutTargetId: shortcutTargetId,
            isWorkspaceDoc: WorkspaceKind.kind(forMimeType: mimeType) != nil,
            resourceKey: resourceKey,
            webViewLink: webViewLink,
            thumbnailVersion: thumbnailVersion
        )
    }

    static func file(
        id: String = "doc-1",
        name: String = "Quarterly plan",
        mimeType: String = documentMime,
        version: Int64 = 1,
        modifiedTime: String = "2026-08-15T10:00:00.000Z",
        webViewLink: String? = "https://docs.google.com/document/d/doc-1/edit",
        thumbnailVersion: String? = "tv-1",
        resourceKey: String? = nil,
        shortcutDetails: DriveShortcutDetails? = nil
    ) -> DriveFile {
        DriveFile(
            id: id,
            name: name,
            mimeType: mimeType,
            parents: ["root"],
            version: version,
            modifiedTime: modifiedTime,
            size: 400_000,
            resourceKey: resourceKey,
            webViewLink: webViewLink,
            thumbnailVersion: thumbnailVersion,
            shortcutDetails: shortcutDetails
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

    /// Drive's export matrix, trimmed to the three types the suite uses.
    static let exportMatrix: [String: [String]] = [
        documentMime: [docx, "application/pdf", "text/markdown", "text/plain"],
        spreadsheetMime: [xlsx, "application/pdf", "text/csv"],
        drawingMime: ["application/pdf", "image/png"],
    ]

    static func driveErrorBody(reason: String, code: Int = 403) -> Data {
        Data(
            """
            {"error":{"code":\(code),"message":"nope",
            "errors":[{"reason":"\(reason)","message":"nope","domain":"global"}]}}
            """.utf8
        )
    }
}

/// A clock the tests move by hand — the 24-hour cache rule is otherwise only assertable by
/// waiting a day.
final class SettableClock: DateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }

    func now() -> Date { lock.withLock { current } }
    func advance(by interval: TimeInterval) { lock.withLock { current += interval } }
}

/// A `ContentDownloading` for the export path.
///
/// Separate from SCR-0006's `ScriptedContentDownloader` for one reason that matters: that one
/// writes into a file the caller has already created, because a fetch stages through
/// `StagingLocation`. An export writes to a destination that does not exist yet, which is the real
/// `URLSessionContentDownloader`'s behaviour — it moves a completed download onto the path.
final class ScriptedExportDownloader: ContentDownloading, @unchecked Sendable {
    enum Outcome {
        /// `totalBytes` delivered in `chunkBytes` pieces, never held whole in memory.
        case body(totalBytes: Int64, chunkBytes: Int)
        case status(Int, body: Data)
        case transport(NSError)
    }

    private let lock = NSLock()
    private let outcome: Outcome
    private var recorded: [ContentDownloadRequest] = []
    /// What the transport actually wrote before it was cancelled — the number the ceiling test
    /// needs, because a guard that fires *after* the whole body is on disk is not a guard.
    private(set) var bytesDelivered: Int64 = 0

    init(_ outcome: Outcome) { self.outcome = outcome }

    var requests: [ContentDownloadRequest] { lock.withLock { recorded } }

    func startDownload(
        _ request: ContentDownloadRequest,
        to destination: URL,
        observer: ContentDownloadObserver
    ) -> ContentDownloadHandle {
        lock.withLock { recorded.append(request) }
        let handle = Handle()
        DispatchQueue.global().async { [self] in
            switch outcome {
            case let .body(totalBytes, chunkBytes):
                observer.didReceiveResponse(200, totalBytes)
                FileManager.default.createFile(atPath: destination.path, contents: nil)
                guard let output = try? FileHandle(forWritingTo: destination) else {
                    observer.didFinish(.failure(NSError(domain: NSPOSIXErrorDomain, code: 2)))
                    return
                }
                let chunk = Data(repeating: 0x41, count: chunkBytes)
                var written: Int64 = 0
                while written < totalBytes {
                    if handle.isCancelled {
                        try? output.close()
                        lock.withLock { bytesDelivered = written }
                        observer.didFinish(
                            .failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
                        )
                        return
                    }
                    let length = Int(min(Int64(chunkBytes), totalBytes - written))
                    output.write(length == chunkBytes ? chunk : chunk.prefix(length))
                    written += Int64(length)
                    observer.didWriteBytes(written)
                }
                try? output.close()
                lock.withLock { bytesDelivered = written }
                observer.didFinish(
                    .success(ContentDownloadResult(status: 200, bytesWritten: written))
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
            }
        }
        return handle
    }

    final class Handle: ContentDownloadHandle, @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }
}
