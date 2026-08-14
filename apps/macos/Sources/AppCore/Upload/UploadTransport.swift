import Foundation

/// A response with its headers intact.
///
/// `HTTPResponse` (SCR-0002's) carries only a status and a body, which is enough for a JSON API
/// and not enough here: the resumable protocol lives in `Location` and `Range`, and dropping them
/// would leave the session URI and the confirmed offset unreadable.
public struct UploadResponse: Sendable, Equatable {
    public var status: Int
    /// Header names are matched case-insensitively — HTTP does not promise a casing, and
    /// `URLSession` has been observed to normalise differently across versions.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        let wanted = name.lowercased()
        for (key, value) in headers where key.lowercased() == wanted { return value }
        return nil
    }
}

/// The transport for a Drive write.
///
/// **Every member that moves file bytes takes a file URL.** R14 is a property of this type rather
/// than a rule call sites are expected to remember: there is no member here that accepts a `Data`
/// body over a clone, so no implementation of it can buffer one.
public protocol UploadTransporting: Sendable {
    /// A request with no file body — the resumable initiate, the resume probe, a metadata
    /// `PATCH`, a `DELETE`, `files.generateIds`. Any body here is a few hundred bytes of JSON.
    func send(_ request: HTTPRequest) async throws -> UploadResponse
    /// Streams the whole file as the request body.
    func upload(_ request: HTTPRequest, fromFile fileURL: URL) async throws -> UploadResponse
    /// Streams one byte range of the file — a resumable chunk.
    func upload(
        _ request: HTTPRequest,
        fromFile fileURL: URL,
        byteRange: Range<Int64>
    ) async throws -> UploadResponse
}

public enum UploadTransportError: Error, Equatable {
    case notAnHTTPResponse
    case couldNotReadClone(String)
}

/// The shipping transport.
///
/// The ranged upload materialises its slice into a temp file and hands that to
/// `upload(for:fromFile:)` — the async spelling of `uploadTask(with:fromFile:)`. That is the
/// "file-slice equivalent" R14 names: `URLSession` has no ranged file-body variant, and the
/// alternative — reading the slice into memory — is the thing the requirement exists to prevent.
public struct URLSessionUploadTransport: UploadTransporting {
    private let session: URLSession
    private let scratchDirectory: URL

    public init(session: URLSession = .shared, scratchDirectory: URL? = nil) {
        self.session = session
        self.scratchDirectory = scratchDirectory ?? FileManager.default.temporaryDirectory
    }

    public func send(_ request: HTTPRequest) async throws -> UploadResponse {
        let (data, response) = try await session.data(for: Self.urlRequest(request))
        return try Self.response(data: data, response: response)
    }

    public func upload(_ request: HTTPRequest, fromFile fileURL: URL) async throws -> UploadResponse
    {
        let (data, response) = try await session.upload(
            for: Self.urlRequest(request),
            fromFile: fileURL
        )
        return try Self.response(data: data, response: response)
    }

    public func upload(
        _ request: HTTPRequest,
        fromFile fileURL: URL,
        byteRange: Range<Int64>
    ) async throws -> UploadResponse {
        let slice = try FileSlicing.materialise(
            fileURL,
            byteRange: byteRange,
            into: scratchDirectory
        )
        defer { try? FileManager.default.removeItem(at: slice) }
        return try await upload(request, fromFile: slice)
    }

    static func urlRequest(_ request: HTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (field, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        return urlRequest
    }

    static func response(data: Data, response: URLResponse) throws -> UploadResponse {
        guard let http = response as? HTTPURLResponse else {
            throw UploadTransportError.notAnHTTPResponse
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let name = key as? String, let text = value as? String { headers[name] = text }
        }
        return UploadResponse(status: http.statusCode, headers: headers, body: data)
    }
}

/// Copying bytes between files without ever holding the file.
///
/// The block size here is a *read* size, not an HTTP chunk size. R14's earlier phrasing — "no file
/// body is read into memory in chunks larger than one 256 KB frame" — read literally as a mandate
/// for 256 KB HTTP chunks, which is the pathological upload shape R7 rejects. These are different
/// numbers: 256 KB moves between two file descriptors, 8 MiB goes on the wire.
public enum FileSlicing {
    public static let copyBlockBytes = 256 * 1024

    public static func materialise(
        _ fileURL: URL,
        byteRange: Range<Int64>,
        into directory: URL
    ) throws -> URL {
        let destination = directory.appendingPathComponent(
            "scrim-chunk-\(UUID().uuidString).part"
        )
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        guard
            let source = try? FileHandle(forReadingFrom: fileURL),
            let sink = try? FileHandle(forWritingTo: destination)
        else {
            throw UploadTransportError.couldNotReadClone(fileURL.path)
        }
        defer {
            try? source.close()
            try? sink.close()
        }
        try source.seek(toOffset: UInt64(byteRange.lowerBound))
        var remaining = byteRange.upperBound - byteRange.lowerBound
        while remaining > 0 {
            let want = Int(min(Int64(copyBlockBytes), remaining))
            guard let block = try source.read(upToCount: want), !block.isEmpty else { break }
            try sink.write(contentsOf: block)
            remaining -= Int64(block.count)
        }
        return destination
    }

    /// The `multipart/related` body Drive wants for a small upload with metadata, composed **on
    /// disk**. The metadata part is a few hundred bytes; the file part is streamed through the
    /// same bounded copy.
    public static func multipartBody(
        metadata: Data,
        fileURL: URL,
        contentType: String,
        boundary: String,
        into directory: URL
    ) throws -> URL {
        let destination = directory.appendingPathComponent(
            "scrim-multipart-\(UUID().uuidString).part"
        )
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        guard let sink = try? FileHandle(forWritingTo: destination) else {
            throw UploadTransportError.couldNotReadClone(destination.path)
        }
        defer { try? sink.close() }

        var prologue = Data()
        prologue.append(Data("--\(boundary)\r\n".utf8))
        prologue.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        prologue.append(metadata)
        prologue.append(Data("\r\n--\(boundary)\r\n".utf8))
        prologue.append(Data("Content-Type: \(contentType)\r\n\r\n".utf8))
        try sink.write(contentsOf: prologue)

        guard let source = try? FileHandle(forReadingFrom: fileURL) else {
            throw UploadTransportError.couldNotReadClone(fileURL.path)
        }
        defer { try? source.close() }
        while let block = try source.read(upToCount: copyBlockBytes), !block.isEmpty {
            try sink.write(contentsOf: block)
        }

        try sink.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        return destination
    }
}
