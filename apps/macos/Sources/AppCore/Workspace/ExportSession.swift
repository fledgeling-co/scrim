import Foundation

/// Clause 18 — `files.export`, streamed to disk under the byte ceiling, never buffered.
///
/// **It reuses SCR-0006's `ContentDownloading` seam rather than adding a method to
/// `DriveListing`.** `DriveListing` returns decoded values from `Data`, which is exactly what this
/// path must not do: no documented memory limit exists for a File Provider extension, so a
/// near-10 MB body held in memory is an unattributable crash waiting to happen. The transport that
/// already streams to disk and never buffers is the one that should carry an export too. The plan
/// named `DriveListing` for both halves; `about.get` is there, and this half is here, with the
/// reason recorded rather than the divergence hidden.
///
/// **Every request on this path sends `X-Goog-Drive-Resource-Keys`.** Google's resource-keys
/// documentation states that a user holding only link-based access "might require a resource key",
/// supplied as `fileId/resourceKey`. This is easy to miss because `webViewLink` embeds the key, so
/// clause 6's open-in-browser path keeps working while export fails — the two fail independently.
/// A missing key is omitted entirely, never synthesised as `fileId/`.
public struct ExportSession: Sendable {
    public typealias AccessTokenProvider = @Sendable () async throws -> String

    private let transport: ContentDownloading
    private let accessToken: AccessTokenProvider
    private let baseURL: URL

    public init(
        transport: ContentDownloading,
        baseURL: URL = DriveClient.defaultBaseURL,
        accessToken: @escaping AccessTokenProvider
    ) {
        self.transport = transport
        self.baseURL = baseURL
        self.accessToken = accessToken
    }

    /// Streams one export to `destination`.
    ///
    /// On every non-success ending the partial file is removed **before** the outcome is returned,
    /// so a caller cannot observe a half-written `.docx` sitting in Downloads with the right name.
    public func export(
        fileId: String,
        resourceKey: String?,
        exportMimeType: String,
        to destination: URL
    ) async -> ExportOutcome {
        let token: String
        do {
            token = try await accessToken()
        } catch {
            return .failed(status: nil, detail: (error as NSError).localizedDescription)
        }

        let request = ContentDownloadRequest(
            url: exportURL(fileId: fileId, exportMimeType: exportMimeType),
            headers: headers(token: token, fileId: fileId, resourceKey: resourceKey)
        )

        let overran = OverrunFlag()
        let result: Result<ContentDownloadResult, Error> = await withCheckedContinuation {
            continuation in
            // `OverrunFlag` rather than `ContentFetcher`'s `OnceFlag`: that one lives inside a
            // `canImport(FileProvider)` guard, and this file has no reason to be behind it.
            let resumed = OverrunFlag()
            let handleBox = HandleBox()
            let observer = ContentDownloadObserver(
                didWriteBytes: { written in
                    // Clause 18's real detector. Cancelling mid-stream is what keeps a document
                    // Drive would have kept sending from ever reaching this machine.
                    guard ExportSizeGuard.exceedsCeiling(bytesWritten: written) else { return }
                    guard overran.claim() else { return }
                    handleBox.handle?.cancel()
                },
                didFinish: { outcome in
                    guard resumed.claim() else { return }
                    continuation.resume(returning: outcome)
                }
            )
            handleBox.handle = transport.startDownload(
                request,
                to: destination,
                observer: observer
            )
        }

        switch result {
        case let .success(response) where response.isSuccess:
            let written = byteLength(of: destination)
            // Belt and braces: a transport that delivered the whole body in one callback, or one
            // that reported no progress at all, must still be caught by the length on disk.
            if overran.isSet || ExportSizeGuard.exceedsCeiling(bytesWritten: written) {
                remove(destination)
                return .exceededExportLimit
            }
            markReadOnly(destination)
            return .completed(url: destination, byteCount: written)

        case let .success(response):
            remove(destination)
            if ExportSizeGuard.isExportSizeRejection(
                status: response.status,
                body: response.errorBodyPrefix
            ) {
                return .exceededExportLimit
            }
            return .failed(
                status: response.status,
                detail: DriveErrorClassifier.detail(from: response.errorBodyPrefix)
            )

        case let .failure(error):
            remove(destination)
            if overran.isSet { return .exceededExportLimit }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
                return .cancelled
            }
            return .failed(status: nil, detail: nsError.localizedDescription)
        }
    }

    // MARK: - Request composition

    func exportURL(fileId: String, exportMimeType: String) -> URL {
        let base = baseURL.appendingPathComponent("files")
            .appendingPathComponent(fileId)
            .appendingPathComponent("export")
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "mimeType", value: exportMimeType),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
        ]
        return components?.url ?? base
    }

    func headers(token: String, fileId: String, resourceKey: String?) -> [String: String] {
        var headers = ["Authorization": "Bearer \(token)"]
        if let resourceKey, !resourceKey.isEmpty {
            headers["X-Goog-Drive-Resource-Keys"] = "\(fileId)/\(resourceKey)"
        }
        return headers
    }

    // MARK: - The file

    /// Clause 20 — a Finder-level read-only marking, not a Drive permission change. A user who
    /// deliberately restores write permission is not prevented from editing the copy.
    private func markReadOnly(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isUserImmutable = true
        try? target.setResourceValues(values)
    }

    private func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func byteLength(of url: URL) -> Int64 {
        guard
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attributes[.size] as? NSNumber
        else { return 0 }
        return size.int64Value
    }
}

/// One-shot latch for the overrun, readable after the fact so the cancellation it caused is
/// reported as the ceiling rather than as a user cancel.
final class OverrunFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    var isSet: Bool { lock.withLock { taken } }

    func claim() -> Bool {
        lock.withLock {
            if taken { return false }
            taken = true
            return true
        }
    }
}

/// Parks the transport handle where the progress callback can reach it. The callback can fire
/// before `startDownload` has returned, which is why the box exists rather than a local.
final class HandleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ContentDownloadHandle?

    var handle: ContentDownloadHandle? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
