import Foundation

/// One image GET. Composed only by `ThumbnailRequestBuilder`, whose signature takes no size.
public struct ThumbnailRequest: Sendable, Equatable {
    public var url: URL
    public var headers: [String: String]

    public init(url: URL, headers: [String: String] = [:]) {
        self.url = url
        self.headers = headers
    }
}

/// What one streamed fetch did.
public struct ThumbnailStreamReport: Sendable, Equatable {
    public var status: Int
    /// Body bytes actually read. **AC16 asserts this, not only the outcome** — an implementation
    /// that reads all 4 MB and then discards it satisfies an outcome-only assertion while being the
    /// exact failure R10 exists to stop.
    public var bytesRead: Int64
    /// R11 — the transport was cancelled mid-body because the cap tripped.
    public var exceededByteCap: Bool
    /// The largest number of body bytes this fetch held resident at once. The shipping transport
    /// reports its chunk buffer; the recording double reports what it actually held (AC17).
    public var peakResidentBytes: Int
    /// A `Retry-After`, in seconds, when the response carried one (R17).
    ///
    /// The failing body is deliberately **not** carried. SCR-0006's content path reads a bounded
    /// error prefix because it has to tell a rate-limit 403 from a permission one; here the status
    /// alone decides every branch (R6, R17), so reading the body would be bytes fetched for nobody.
    public var retryAfter: TimeInterval?

    public init(
        status: Int,
        bytesRead: Int64 = 0,
        exceededByteCap: Bool = false,
        peakResidentBytes: Int = 0,
        retryAfter: TimeInterval? = nil
    ) {
        self.status = status
        self.bytesRead = bytesRead
        self.exceededByteCap = exceededByteCap
        self.peakResidentBytes = peakResidentBytes
        self.retryAfter = retryAfter
    }

    public var isSuccess: Bool { (200..<300).contains(status) }
}

public enum ThumbnailTransportError: Error, Equatable {
    /// R5 — a redirect pointed outside the allowlist. **No request was issued to that host**, which
    /// is the property that matters: following it would hand the bearer token to whoever owns it.
    case redirectRefused(host: String)
    /// R19/AC9b — a failure that applies to the whole batch rather than to one item. The batch
    /// stops starting new items and the `completionHandler` carries this.
    case batchFailure(domain: String, code: Int)
    case transport(domain: String, code: Int)
}

/// R10/R11 — the streaming seam.
///
/// **Deliberately not `HTTPPerforming`.** That protocol (SCR-0002) returns an `HTTPResponse`
/// carrying `Data`, which is exactly what R10 forbids: the body must reach a cache file in bounded
/// chunks, and a response over `byteCap` must be abandoned *mid-stream* rather than read and then
/// rejected. A buffering seam cannot express either.
public protocol ThumbnailStreaming: Sendable {
    func stream(
        _ request: ThumbnailRequest,
        to destination: URL,
        chunkBytes: Int,
        byteCap: Int64
    ) async -> Result<ThumbnailStreamReport, Error>
}

/// The shipping transport: `URLSession.bytes`, a fixed chunk buffer, and a redirect delegate that
/// refuses anything outside `ThumbnailHostPolicy`.
///
/// It owns its `URLSession` — and therefore its own connection pool — which is half of R13. The
/// other half is that the scheduler holding it shares no object with the content-transfer path.
public final class URLSessionThumbnailStreamer: NSObject, ThumbnailStreaming, @unchecked Sendable {
    private let session: URLSession
    private let delegate = RedirectPolicyDelegate()

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "scrim.fledgeling.app.thumbnails"
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
        super.init()
    }

    /// The session retains its delegate until invalidated, so a long-lived streamer must be told
    /// when it is finished with.
    public func invalidate() { session.finishTasksAndInvalidate() }

    public func stream(
        _ request: ThumbnailRequest,
        to destination: URL,
        chunkBytes: Int,
        byteCap: Int64
    ) async -> Result<ThumbnailStreamReport, Error> {
        guard ThumbnailHostPolicy.allows(request.url) else {
            return .failure(
                ThumbnailTransportError.redirectRefused(host: request.url.host ?? "<none>")
            )
        }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = "GET"
        for (field, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: field) }

        do {
            let (bytes, response) = try await session.bytes(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                return .failure(
                    ThumbnailTransportError.transport(domain: NSURLErrorDomain, code: NSURLErrorUnknown)
                )
            }
            let retryAfter = Self.retryAfter(from: http)

            guard (200..<300).contains(http.statusCode) else {
                // The body is never opened: nothing branches on it, and abandoning the sequence
                // cancels the task.
                return .success(
                    ThumbnailStreamReport(
                        status: http.statusCode,
                        bytesRead: 0,
                        peakResidentBytes: 0,
                        retryAfter: retryAfter
                    )
                )
            }

            // R11's short-cut: a declared `Content-Length` over the cap does not open the body at
            // all. The task is cancelled before a byte is read.
            if http.expectedContentLength > 0, http.expectedContentLength > byteCap {
                return .success(
                    ThumbnailStreamReport(
                        status: http.statusCode,
                        bytesRead: 0,
                        exceededByteCap: true,
                        peakResidentBytes: 0,
                        retryAfter: retryAfter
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

            var buffer = Data()
            buffer.reserveCapacity(chunkBytes)
            var total: Int64 = 0
            var peak = 0
            for try await byte in bytes {
                buffer.append(byte)
                total += 1
                if total > byteCap {
                    // Abandoned mid-stream: the iteration stops, which cancels the underlying task.
                    peak = max(peak, buffer.count)
                    return .success(
                        ThumbnailStreamReport(
                            status: http.statusCode,
                            bytesRead: total,
                            exceededByteCap: true,
                            peakResidentBytes: peak,
                            retryAfter: retryAfter
                        )
                    )
                }
                if buffer.count >= chunkBytes {
                    peak = max(peak, buffer.count)
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            peak = max(peak, buffer.count)
            if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
            return .success(
                ThumbnailStreamReport(
                    status: http.statusCode,
                    bytesRead: total,
                    peakResidentBytes: peak,
                    retryAfter: retryAfter
                )
            )
        } catch let error as ThumbnailTransportError {
            return .failure(error)
        } catch {
            let nsError = error as NSError
            return .failure(
                ThumbnailTransportError.transport(domain: nsError.domain, code: nsError.code)
            )
        }
    }

    static func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespaces)) { return seconds }
        return nil
    }

    /// R5's redirect half. Returning `nil` stops the redirect being followed, so **no request is
    /// ever issued to the foreign host** — the token never leaves.
    private final class RedirectPolicyDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable
    {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let url = request.url, ThumbnailHostPolicy.allows(url) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }
}
