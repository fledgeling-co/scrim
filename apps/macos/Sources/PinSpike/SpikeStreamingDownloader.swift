#if SCRIM_PIN_SPIKE

    import Foundation

    /// Arm B's shipping-shape byte path: `URLSessionDownloadTask`, writing to disk, and nothing
    /// else.
    ///
    /// R16 — no measurement path buffers a file body in memory. There is no `URLSessionDataTask`
    /// here, no `Data(contentsOf:)` without `.mappedIfSafe`, and no accumulating buffer on the
    /// success path. `SpikeSourceScanTests` asserts that structurally, with *this file* as its
    /// positive control: a scan whose only evidence is an absence reads a clean tree when it reads
    /// nothing at all.
    public final class SpikeStreamingDownloader: NSObject, SpikeContentStreaming, @unchecked Sendable
    {
        /// How much of a failing response is read back so the ledger can record Drive's `reason`.
        /// A ceiling, not a target.
        public static let errorBodyByteLimit = 8 * 1024

        private let configuration: URLSessionConfiguration

        public init(configuration: URLSessionConfiguration = .ephemeral) {
            self.configuration = configuration
            super.init()
        }

        public func stream(
            _ request: SpikeStreamRequest,
            to destination: URL
        ) async throws -> SpikeStreamResult {
            var urlRequest = URLRequest(url: request.url)
            urlRequest.httpMethod = "GET"
            for (field, value) in request.headers {
                urlRequest.setValue(value, forHTTPHeaderField: field)
            }

            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }

            // `download(for:)` is the streaming member of the async API — it hands back a file URL,
            // not bytes. `data(for:)` is the one that would buffer, and it is not used here.
            let (temporaryURL, response) = try await session.download(for: urlRequest)
            // A `file://` request comes back without an `HTTPURLResponse`, and AC12's 64 MB
            // fixture is served over one — a transfer that succeeded must not read as status 0.
            // Narrow on purpose: any other scheme without an HTTP response stays a failure, so a
            // transport that answered something unexpected is not quietly promoted.
            let status: Int
            if let http = response as? HTTPURLResponse {
                status = http.statusCode
            } else if request.url.isFileURL {
                status = 200
            } else {
                status = 0
            }

            guard (200..<300).contains(status) else {
                let prefix = Self.boundedPrefix(of: temporaryURL)
                try? FileManager.default.removeItem(at: temporaryURL)
                return SpikeStreamResult(status: status, bytesWritten: 0, errorBodyPrefix: prefix)
            }

            let written = Self.byteLength(of: temporaryURL)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.removeItem(at: destination)
            // The system hands the body back in its own temporary location, which may be on another
            // volume, so a move that can fall back to a copy is what is available.
            try FileManager.default.moveItem(at: temporaryURL, to: destination)
            return SpikeStreamResult(status: status, bytesWritten: written)
        }

        /// A bounded read, deliberately not `Data(contentsOf:)` — which would read the whole body
        /// however large a proxy decided to make it.
        static func boundedPrefix(of url: URL) -> Data {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
            defer { try? handle.close() }
            return (try? handle.read(upToCount: errorBodyByteLimit)) ?? Data()
        }

        static func byteLength(of url: URL) -> Int64 {
            guard
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                let size = attributes[.size] as? NSNumber
            else { return 0 }
            return size.int64Value
        }
    }

#endif
