import Foundation

/// The streaming transport seam.
///
/// **Separate from `HTTPPerforming` on purpose.** That protocol (SCR-0002) returns an
/// `HTTPResponse` carrying `Data`, which is exactly what clause 4 forbids on this path: a 5 GB
/// file must cost the same resident memory as a 5 MB one, and the extension has no documented
/// memory ceiling to discover the difference against. Everything here writes to disk.
public struct ContentDownloadRequest: Sendable, Equatable {
    public var url: URL
    public var headers: [String: String]

    public init(url: URL, headers: [String: String] = [:]) {
        self.url = url
        self.headers = headers
    }
}

public struct ContentDownloadResult: Sendable, Equatable {
    public var status: Int
    public var bytesWritten: Int64
    /// A bounded prefix of the response, read **only** when the status is not a success — the
    /// classifier needs Drive's `reason` field to tell a rate-limit 403 from a permission one.
    /// A success body is never read; it is the file.
    public var errorBodyPrefix: Data

    public init(status: Int, bytesWritten: Int64, errorBodyPrefix: Data = Data()) {
        self.status = status
        self.bytesWritten = bytesWritten
        self.errorBodyPrefix = errorBodyPrefix
    }

    public var isSuccess: Bool { (200..<300).contains(status) }
}

/// Callbacks, in the order they fire. `didFinish` fires exactly once.
public struct ContentDownloadObserver: Sendable {
    public var didReceiveResponse: @Sendable (_ status: Int, _ expectedLength: Int64) -> Void
    public var didWriteBytes: @Sendable (_ totalBytesWritten: Int64) -> Void
    public var didFinish: @Sendable (Result<ContentDownloadResult, Error>) -> Void

    public init(
        didReceiveResponse: @escaping @Sendable (Int, Int64) -> Void = { _, _ in },
        didWriteBytes: @escaping @Sendable (Int64) -> Void = { _ in },
        didFinish: @escaping @Sendable (Result<ContentDownloadResult, Error>) -> Void
    ) {
        self.didReceiveResponse = didReceiveResponse
        self.didWriteBytes = didWriteBytes
        self.didFinish = didFinish
    }
}

public protocol ContentDownloadHandle: AnyObject, Sendable {
    func cancel()
}

public protocol ContentDownloading: Sendable {
    /// Streams the body to `destination`, replacing whatever is there, and reports through
    /// `observer`. Returns synchronously with a handle a `Progress` cancellation can reach.
    ///
    /// On a non-success status the destination is left untouched and the body comes back as a
    /// bounded prefix instead.
    func startDownload(
        _ request: ContentDownloadRequest,
        to destination: URL,
        observer: ContentDownloadObserver
    ) -> ContentDownloadHandle
}

/// The shipping transport: `URLSessionDownloadTask`, writing to disk, and nothing else.
///
/// There is no `URLSessionDataTask` here, no `Data(contentsOf:)` and no accumulating buffer on the
/// success path — `FetchSourceScanTests` asserts that structurally, because a byte-count
/// assertion passes just as happily on an implementation that buffers.
public final class URLSessionContentDownloader: NSObject, ContentDownloading, @unchecked Sendable {
    /// How much of a failing response is read back for classification. Drive's error envelope is
    /// a few hundred bytes; this is a ceiling, not a target.
    public static let errorBodyByteLimit = 8 * 1024

    private let configuration: URLSessionConfiguration
    private let delegateQueue: OperationQueue

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
        delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.name = "scrim.fledgeling.app.fetch"
        super.init()
    }

    public func startDownload(
        _ request: ContentDownloadRequest,
        to destination: URL,
        observer: ContentDownloadObserver
    ) -> ContentDownloadHandle {
        let delegate = DownloadDelegate(destination: destination, observer: observer)
        // One session per transfer, invalidated on finish: a delegate-backed session retains its
        // delegate until it is invalidated, and a shared one would keep every completed fetch's
        // delegate alive for the life of the extension process.
        let session = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: delegateQueue
        )
        delegate.session = session

        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = "GET"
        for (field, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        let task = session.downloadTask(with: urlRequest)
        delegate.task = task
        task.resume()
        return delegate
    }

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate,
        ContentDownloadHandle, @unchecked Sendable
    {
        private let destination: URL
        private let observer: ContentDownloadObserver
        private let lock = NSLock()
        private var finished = false
        private var sawResponse = false
        private var storedSession: URLSession?
        private var storedTask: URLSessionDownloadTask?

        var session: URLSession? {
            get { lock.withLock { storedSession } }
            set { lock.withLock { storedSession = newValue } }
        }

        var task: URLSessionDownloadTask? {
            get { lock.withLock { storedTask } }
            set { lock.withLock { storedTask = newValue } }
        }

        init(destination: URL, observer: ContentDownloadObserver) {
            self.destination = destination
            self.observer = observer
            super.init()
        }

        func cancel() { task?.cancel() }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            announceResponse(of: downloadTask, expected: totalBytesExpectedToWrite)
            observer.didWriteBytes(totalBytesWritten)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            announceResponse(of: downloadTask, expected: downloadTask.countOfBytesExpectedToReceive)

            guard (200..<300).contains(status) else {
                // The failing body is on disk like any other; read a bounded prefix so the
                // classifier can see Drive's `reason`, then drop it. The staging file is not
                // written, so nothing has to be undone.
                let prefix = Self.boundedPrefix(of: location)
                try? FileManager.default.removeItem(at: location)
                finish(
                    .success(
                        ContentDownloadResult(
                            status: status,
                            bytesWritten: 0,
                            errorBodyPrefix: prefix
                        )
                    )
                )
                return
            }

            do {
                let written = Self.byteLength(of: location)
                // `rename` inside the same directory would be cheapest, but the system hands us a
                // file in its own temporary location, which may be on another volume — so a move
                // that can fall back to a copy is what is available. `moveItem` does both.
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
                finish(
                    .success(ContentDownloadResult(status: status, bytesWritten: written))
                )
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didCompleteWithError error: Error?
        ) {
            if let error {
                finish(.failure(error))
            } else {
                // Success already reported from `didFinishDownloadingTo`; `finish` is idempotent.
                finish(
                    .failure(
                        NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown)
                    )
                )
            }
        }

        private func announceResponse(of task: URLSessionTask, expected: Int64) {
            lock.lock()
            let first = !sawResponse
            sawResponse = true
            lock.unlock()
            guard first else { return }
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            observer.didReceiveResponse(status, expected)
        }

        private func finish(_ result: Result<ContentDownloadResult, Error>) {
            lock.lock()
            let alreadyFinished = finished
            finished = true
            let session = storedSession
            storedSession = nil
            storedTask = nil
            lock.unlock()
            guard !alreadyFinished else { return }
            observer.didFinish(result)
            session?.finishTasksAndInvalidate()
        }

        /// Bounded read of a failing response, without `Data(contentsOf:)` — which would read the
        /// whole body however large a proxy decided to make it.
        static func boundedPrefix(of url: URL) -> Data {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
            defer { try? handle.close() }
            return (try? handle.read(upToCount: URLSessionContentDownloader.errorBodyByteLimit))
                ?? Data()
        }

        static func byteLength(of url: URL) -> Int64 {
            guard
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                let size = attributes[.size] as? NSNumber
            else { return 0 }
            return size.int64Value
        }
    }
}
