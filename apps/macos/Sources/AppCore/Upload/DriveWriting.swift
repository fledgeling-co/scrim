import Foundation

/// The metadata half of a Drive write. A few hundred bytes of JSON at most — this is never where
/// file content goes.
public struct DriveMetadataPatch: Sendable, Equatable {
    /// The **pre-generated** Drive id, sent as `id` on `files.create` (clause 12). A replayed
    /// create re-sends the same one and Drive answers `409 Conflict`, so there is never a second
    /// file to go looking for.
    public var id: String?
    public var name: String?
    public var mimeType: String?
    public var parents: [String]?
    public var trashed: Bool?
    /// RFC 3339. Only sent when `.contentModificationDate` actually changed.
    public var modifiedTime: String?

    public init(
        id: String? = nil,
        name: String? = nil,
        mimeType: String? = nil,
        parents: [String]? = nil,
        trashed: Bool? = nil,
        modifiedTime: String? = nil
    ) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.parents = parents
        self.trashed = trashed
        self.modifiedTime = modifiedTime
    }

    /// R4 — the request is **not** bodiless. A metadata-only `PATCH` carries no `uploadType` and
    /// no content bytes, and still has a small JSON body; "zero body bytes" would be false, and a
    /// pure move legitimately serialises to `{}`.
    public func json() -> Data {
        var fields: [String] = []
        func quote(_ value: String) -> String {
            var escaped = ""
            for character in value.unicodeScalars {
                switch character {
                case "\"": escaped += "\\\""
                case "\\": escaped += "\\\\"
                case "\n": escaped += "\\n"
                case "\r": escaped += "\\r"
                case "\t": escaped += "\\t"
                default:
                    if character.value < 0x20 {
                        escaped += String(format: "\\u%04x", character.value)
                    } else {
                        escaped.unicodeScalars.append(character)
                    }
                }
            }
            return "\"\(escaped)\""
        }
        // Ordered deliberately, so a captured request is comparable across runs.
        if let id { fields.append("\"id\":\(quote(id))") }
        if let name { fields.append("\"name\":\(quote(name))") }
        if let mimeType { fields.append("\"mimeType\":\(quote(mimeType))") }
        if let parents {
            fields.append("\"parents\":[\(parents.map(quote).joined(separator: ","))]")
        }
        if let trashed { fields.append("\"trashed\":\(trashed)") }
        if let modifiedTime { fields.append("\"modifiedTime\":\(quote(modifiedTime))") }
        return Data("{\(fields.joined(separator: ","))}".utf8)
    }

    public var isEmpty: Bool {
        id == nil && name == nil && mimeType == nil && parents == nil && trashed == nil
            && modifiedTime == nil
    }
}

/// One answer from the resumable protocol. A `308` and a `404` are protocol answers rather than
/// failures, so they come back as values; anything genuinely wrong throws.
public struct ResumableAnswer: Sendable, Equatable {
    public var status: Int
    /// Drive's `Range` on a `308`. Absent means zero bytes received.
    public var rangeHeader: String?
    /// Present on the `200`/`201` that ends the upload.
    public var file: DriveFile?
    public var failure: DriveWriteFailure?

    public init(
        status: Int,
        rangeHeader: String? = nil,
        file: DriveFile? = nil,
        failure: DriveWriteFailure? = nil
    ) {
        self.status = status
        self.rangeHeader = rangeHeader
        self.file = file
        self.failure = failure
    }

    public var isComplete: Bool { status == 200 || status == 201 }
}

/// The Drive verbs this feature writes with.
public protocol DriveWriting: Sendable {
    /// 5 quota units, and the whole of clause 12's replay safety: an id the server will not issue
    /// twice, minted before the first byte.
    func generateFileIds(count: Int) async throws -> [String]
    /// `files.create` with no content — a folder, a Workspace stub, or the metadata half.
    func createMetadata(_ patch: DriveMetadataPatch) async throws -> DriveFile
    /// `files.update` — a rename, a move, a trash, an untrash. No `uploadType`, no bytes.
    func updateMetadata(
        fileId: String,
        patch: DriveMetadataPatch,
        addParents: [String],
        removeParents: [String]
    ) async throws -> DriveFile
    /// A `media` or `multipart` upload of a whole file, streamed from disk.
    func uploadWholeFile(
        fileId: String?,
        patch: DriveMetadataPatch,
        plan: UploadPlan,
        fileURL: URL,
        contentType: String,
        addParents: [String],
        removeParents: [String]
    ) async throws -> DriveFile
    /// Opens a resumable session and returns its URI. The one priced call of a resumable upload.
    func startResumableSession(
        fileId: String?,
        patch: DriveMetadataPatch,
        totalBytes: Int64,
        contentType: String,
        addParents: [String],
        removeParents: [String]
    ) async throws -> URL
    func putChunk(
        sessionUri: URL,
        fileURL: URL,
        byteRange: Range<Int64>,
        totalBytes: Int64
    ) async throws -> ResumableAnswer
    /// The empty `PUT` with `Content-Range: bytes *​/TOTAL` that asks how much Drive has.
    func probeSession(sessionUri: URL, totalBytes: Int64) async throws -> ResumableAnswer
    /// `files.delete` — permanent (clause 18).
    func deleteFile(fileId: String) async throws
}

extension DriveWriteFailure {
    /// The answer a replayed create gets when it re-sends an id Drive already issued.
    public var isConflict: Bool { status == 409 }
}

/// The shipping writer.
///
/// **Every request is composed by `DriveClient.authorizedRequest`**, which is the one site that
/// applies `supportsAllDrives` and the bearer token (R11a). The plan asked for the conformance to
/// sit on `DriveClient` itself; it sits here instead for one reason, recorded rather than glossed:
/// `DriveClient` performs through `HTTPPerforming`, whose `HTTPResponse` carries a status and a
/// body and **no headers** — and the entire resumable protocol lives in `Location` and `Range`.
/// Widening that protocol would reshape every SCR-0005 call site; composing through the same
/// request builder keeps the invariant the review actually cared about.
public struct DriveWriter: DriveWriting {
    private let client: DriveClient
    private let transport: UploadTransporting
    private let scratchDirectory: URL

    public init(
        client: DriveClient,
        transport: UploadTransporting,
        scratchDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.client = client
        self.transport = transport
        self.scratchDirectory = scratchDirectory
    }

    // MARK: - Ids

    public func generateFileIds(count: Int) async throws -> [String] {
        let request = try await client.authorizedRequest(
            method: "GET",
            path: "files/generateIds",
            query: ["count": String(count), "type": "files"],
            scope: .write
        )
        let response = try await perform(request)
        struct Envelope: Decodable { var ids: [String]? }
        guard
            let ids = try? JSONDecoder().decode(Envelope.self, from: response.body).ids,
            ids.count >= count
        else {
            throw DriveWriteFailure(
                status: response.status,
                message: "files.generateIds returned no ids"
            )
        }
        return Array(ids.prefix(count))
    }

    // MARK: - Metadata

    public func createMetadata(_ patch: DriveMetadataPatch) async throws -> DriveFile {
        let request = try await client.authorizedRequest(
            method: "POST",
            path: "files",
            query: ["fields": DriveFieldMask.fileGroup],
            headers: ["Content-Type": "application/json; charset=UTF-8"],
            body: patch.json()
        )
        return try decodeFile(try await perform(request))
    }

    public func updateMetadata(
        fileId: String,
        patch: DriveMetadataPatch,
        addParents: [String],
        removeParents: [String]
    ) async throws -> DriveFile {
        let request = try await client.authorizedRequest(
            method: "PATCH",
            path: "files/\(fileId)",
            query: Self.parentQuery(
                addParents: addParents,
                removeParents: removeParents,
                extra: ["fields": DriveFieldMask.fileGroup]
            ),
            headers: ["Content-Type": "application/json; charset=UTF-8"],
            body: patch.json()
        )
        return try decodeFile(try await perform(request))
    }

    public func deleteFile(fileId: String) async throws {
        let request = try await client.authorizedRequest(
            method: "DELETE",
            path: "files/\(fileId)"
        )
        let response = try await transport.send(request)
        // The header's already-deleted-remotely guidance: an item that is already gone is a
        // success, because the outcome the caller asked for holds.
        guard (200..<300).contains(response.status) || response.status == 404 else {
            throw DriveWriteFailure.parse(status: response.status, body: response.body)
        }
    }

    // MARK: - Content

    public func uploadWholeFile(
        fileId: String?,
        patch: DriveMetadataPatch,
        plan: UploadPlan,
        fileURL: URL,
        contentType: String,
        addParents: [String],
        removeParents: [String]
    ) async throws -> DriveFile {
        guard let uploadType = plan.uploadTypeParameter, plan.movesContent else {
            throw DriveWriteFailure(message: "uploadWholeFile called for a metadata-only plan")
        }
        var query = Self.parentQuery(
            addParents: addParents,
            removeParents: removeParents,
            extra: ["uploadType": uploadType, "fields": DriveFieldMask.fileGroup]
        )
        query["uploadType"] = uploadType

        if plan == .multipart {
            let boundary = "scrim-\(UUID().uuidString)"
            let body = try FileSlicing.multipartBody(
                metadata: patch.json(),
                fileURL: fileURL,
                contentType: contentType,
                boundary: boundary,
                into: scratchDirectory
            )
            defer { try? FileManager.default.removeItem(at: body) }
            let request = try await client.authorizedRequest(
                method: fileId == nil ? "POST" : "PATCH",
                path: fileId.map { "files/\($0)" } ?? "files",
                query: query,
                base: .upload,
                headers: ["Content-Type": "multipart/related; boundary=\(boundary)"]
            )
            return try decodeFile(try await performUpload(request, fromFile: body))
        }

        let request = try await client.authorizedRequest(
            method: fileId == nil ? "POST" : "PATCH",
            path: fileId.map { "files/\($0)" } ?? "files",
            query: query,
            base: .upload,
            headers: ["Content-Type": contentType]
        )
        return try decodeFile(try await performUpload(request, fromFile: fileURL))
    }

    public func startResumableSession(
        fileId: String?,
        patch: DriveMetadataPatch,
        totalBytes: Int64,
        contentType: String,
        addParents: [String],
        removeParents: [String]
    ) async throws -> URL {
        var query = Self.parentQuery(
            addParents: addParents,
            removeParents: removeParents,
            extra: ["fields": DriveFieldMask.fileGroup]
        )
        query["uploadType"] = "resumable"
        let request = try await client.authorizedRequest(
            method: fileId == nil ? "POST" : "PATCH",
            path: fileId.map { "files/\($0)" } ?? "files",
            query: query,
            base: .upload,
            headers: [
                "Content-Type": "application/json; charset=UTF-8",
                "X-Upload-Content-Type": contentType,
                "X-Upload-Content-Length": String(totalBytes),
            ],
            body: patch.json()
        )
        let response = try await transport.send(request)
        guard (200..<300).contains(response.status) else {
            throw DriveWriteFailure.parse(status: response.status, body: response.body)
        }
        guard
            let location = response.header("Location"),
            let url = URL(string: location)
        else {
            throw DriveWriteFailure(
                status: response.status,
                message: "the resumable session opened with no Location header"
            )
        }
        return url
    }

    public func putChunk(
        sessionUri: URL,
        fileURL: URL,
        byteRange: Range<Int64>,
        totalBytes: Int64
    ) async throws -> ResumableAnswer {
        let request = try await client.authorizedRequest(
            method: "PUT",
            base: .absolute(sessionUri),
            headers: [
                "Content-Range": ChunkPlan.contentRange(byteRange, totalBytes: totalBytes),
                "Content-Length": String(byteRange.upperBound - byteRange.lowerBound),
            ]
        )
        let response = try await transport.upload(
            request,
            fromFile: fileURL,
            byteRange: byteRange
        )
        return Self.answer(from: response)
    }

    public func probeSession(sessionUri: URL, totalBytes: Int64) async throws -> ResumableAnswer {
        let request = try await client.authorizedRequest(
            method: "PUT",
            base: .absolute(sessionUri),
            headers: [
                "Content-Range": ChunkPlan.probeRange(totalBytes: totalBytes),
                "Content-Length": "0",
            ]
        )
        return Self.answer(from: try await transport.send(request))
    }

    // MARK: - Plumbing

    /// `addParents` and `removeParents` are **query** parameters on `files.update`, not body
    /// fields — Drive v3 removed `parents` from the update body entirely. A move sent in the body
    /// is accepted and does nothing.
    static func parentQuery(
        addParents: [String],
        removeParents: [String],
        extra: [String: String]
    ) -> [String: String] {
        var query = extra
        if !addParents.isEmpty { query["addParents"] = addParents.joined(separator: ",") }
        if !removeParents.isEmpty {
            query["removeParents"] = removeParents.joined(separator: ",")
        }
        return query
    }

    static func answer(from response: UploadResponse) -> ResumableAnswer {
        if response.isComplete {
            return ResumableAnswer(
                status: response.status,
                file: try? JSONDecoder().decode(DriveFile.self, from: response.body)
            )
        }
        if response.status == 308 {
            return ResumableAnswer(status: 308, rangeHeader: response.header("Range"))
        }
        return ResumableAnswer(
            status: response.status,
            failure: DriveWriteFailure.parse(status: response.status, body: response.body)
        )
    }

    private func perform(_ request: HTTPRequest) async throws -> UploadResponse {
        let response: UploadResponse
        do {
            response = try await transport.send(request)
        } catch {
            throw Self.transportFailure(error)
        }
        guard (200..<300).contains(response.status) else {
            throw DriveWriteFailure.parse(status: response.status, body: response.body)
        }
        return response
    }

    private func performUpload(
        _ request: HTTPRequest,
        fromFile fileURL: URL
    ) async throws -> UploadResponse {
        let response: UploadResponse
        do {
            response = try await transport.upload(request, fromFile: fileURL)
        } catch {
            throw Self.transportFailure(error)
        }
        guard (200..<300).contains(response.status) else {
            throw DriveWriteFailure.parse(status: response.status, body: response.body)
        }
        return response
    }

    static func transportFailure(_ error: Error) -> DriveWriteFailure {
        if let failure = error as? DriveWriteFailure { return failure }
        return DriveWriteFailure(
            message: String(describing: error),
            isTransportFailure: true
        )
    }

    private func decodeFile(_ response: UploadResponse) throws -> DriveFile {
        guard let file = try? JSONDecoder().decode(DriveFile.self, from: response.body) else {
            throw DriveWriteFailure(
                status: response.status,
                message: "Drive returned a body this build could not read as a file"
            )
        }
        return file
    }
}

extension UploadResponse {
    var isComplete: Bool { status == 200 || status == 201 }
}
