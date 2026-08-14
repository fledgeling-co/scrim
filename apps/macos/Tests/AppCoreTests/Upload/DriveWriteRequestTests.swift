import Foundation
import XCTest

@testable import AppCore

/// The composed requests, which is what AC5, AC6 and AC11 actually assert on.
///
/// A byte counter over an upload session cannot answer any of them: a metadata `PATCH` never opens
/// one. These read the request the writer built.
final class DriveWriteRequestTests: XCTestCase {
    private var transport: RecordingUploadTransport!
    private var writer: DriveWriter!
    private var scratch: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        transport = RecordingUploadTransport()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("SCR0007Requests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        writer = DriveWriter(
            client: DriveClient(
                http: NeverCalledHTTP(),
                baseURL: URL(string: "https://drive.example/drive/v3/")!,
                uploadBaseURL: URL(string: "https://drive.example/upload/drive/v3/")!,
                accessToken: { "token-1" }
            ),
            transport: transport,
            scratchDirectory: scratch
        )
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
        try super.tearDownWithError()
    }

    private func lastRequest() throws -> HTTPRequest {
        try XCTUnwrap(transport.sent.last?.request)
    }

    // MARK: - AC5 — a rename

    /// One `files.update` carrying a `name`, **no** `uploadType` parameter, and a body under 1 KB
    /// that is not empty — R4 is explicit that a metadata `PATCH` is not bodiless.
    func testARenameIsOnePatchWithNoUploadTypeAndASmallBody() async throws {
        transport.responses = [
            UploadResponse(status: 200, body: Data("{\"id\":\"f1\",\"name\":\"new.pdf\"}".utf8))
        ]
        _ = try await writer.updateMetadata(
            fileId: "f1",
            patch: DriveMetadataPatch(name: "new.pdf"),
            addParents: [],
            removeParents: []
        )

        let request = try lastRequest()
        XCTAssertEqual(request.method, "PATCH")
        XCTAssertEqual(transport.sent.count, 1, "exactly one request")
        XCTAssertNil(request.queryItems["uploadType"], "a rename opens no upload of any kind")
        XCTAssertEqual(request.queryItems["supportsAllDrives"], "true")
        XCTAssertNil(transport.sent.last?.fileURL, "and streams no file")

        let body = try XCTUnwrap(request.body)
        XCTAssertLessThan(body.count, 1_024, "the body is metadata, not content")
        XCTAssertFalse(body.isEmpty, "and it is not bodiless (R4)")
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("\"name\":\"new.pdf\""))
    }

    // MARK: - AC6 — a move

    func testAMoveCarriesAddParentsAndRemoveParentsAsQueryParameters() async throws {
        transport.responses = [UploadResponse(status: 200, body: Data("{\"id\":\"f1\"}".utf8))]
        _ = try await writer.updateMetadata(
            fileId: "f1",
            patch: DriveMetadataPatch(),
            addParents: ["folder-new"],
            removeParents: ["folder-old"]
        )

        let request = try lastRequest()
        XCTAssertEqual(request.queryItems["addParents"], "folder-new")
        XCTAssertEqual(request.queryItems["removeParents"], "folder-old")
        XCTAssertNil(request.queryItems["uploadType"])
        XCTAssertEqual(request.queryItems["supportsAllDrives"], "true")
        let body = try XCTUnwrap(request.body)
        XCTAssertLessThan(body.count, 1_024)
        XCTAssertEqual(
            String(decoding: body, as: UTF8.self),
            "{}",
            """
            Drive v3 removed `parents` from the update body: a move sent in the body is accepted \
            and does nothing, so the parents are query parameters and the body is legitimately \
            empty JSON
            """
        )
    }

    // MARK: - R11a — supportsAllDrives on every verb

    /// Without it, a rename, move, save, trash or empty-trash on a Shared Drive item returns
    /// **404 `notFound`** — and clause 18 reads a 404 as "already gone" and completes the delete as
    /// success. The file stays on Drive, Finder believes it is deleted, and the next enumeration
    /// puts it back. Nothing else catches its omission until a user with a Shared Drive hits it.
    func testEveryWriteVerbCarriesSupportsAllDrives() async throws {
        let payload = scratch.appendingPathComponent("payload.bin")
        FileManager.default.createFile(atPath: payload.path, contents: Data(repeating: 7, count: 64))

        transport.responses = [
            UploadResponse(status: 200, body: Data("{\"ids\":[\"generated\"]}".utf8))
        ]
        _ = try await writer.generateFileIds(count: 1)

        transport.responses = [UploadResponse(status: 200, body: Data("{\"id\":\"f\"}".utf8))]
        _ = try await writer.createMetadata(DriveMetadataPatch(id: "f", name: "n"))

        transport.responses = [UploadResponse(status: 200, body: Data("{\"id\":\"f\"}".utf8))]
        _ = try await writer.updateMetadata(
            fileId: "f",
            patch: DriveMetadataPatch(trashed: true),
            addParents: [],
            removeParents: []
        )

        transport.responses = [UploadResponse(status: 204)]
        try await writer.deleteFile(fileId: "f")

        transport.responses = [UploadResponse(status: 200, body: Data("{\"id\":\"f\"}".utf8))]
        _ = try await writer.uploadWholeFile(
            fileId: "f",
            patch: DriveMetadataPatch(),
            plan: .media,
            fileURL: payload,
            contentType: "application/pdf",
            addParents: [],
            removeParents: []
        )

        transport.responses = [
            UploadResponse(
                status: 200,
                headers: ["Location": "https://drive.example/session/9"]
            )
        ]
        _ = try await writer.startResumableSession(
            fileId: "f",
            patch: DriveMetadataPatch(),
            totalBytes: 64,
            contentType: "application/pdf",
            addParents: [],
            removeParents: []
        )

        XCTAssertEqual(transport.sent.count, 6, "the scan must have covered every verb")
        for entry in transport.sent {
            XCTAssertEqual(
                entry.request.queryItems["supportsAllDrives"],
                "true",
                "\(entry.request.method) \(entry.request.url.path) is missing supportsAllDrives"
            )
            XCTAssertEqual(entry.request.headers["Authorization"], "Bearer token-1")
        }
    }

    /// The negative control the rule needs: a **session URI** takes no parameters of ours. It is
    /// Drive's own URL, complete with its query, and adding to it is not ours to do.
    func testAChunkPutGoesToTheSessionURIUntouched() async throws {
        let payload = scratch.appendingPathComponent("chunk.bin")
        FileManager.default.createFile(
            atPath: payload.path,
            contents: Data(repeating: 3, count: 1_024)
        )
        transport.responses = [UploadResponse(status: 308, headers: ["Range": "bytes=0-511"])]

        let answer = try await writer.putChunk(
            sessionUri: URL(string: "https://drive.example/session/9?upload_id=abc")!,
            fileURL: payload,
            byteRange: 0..<512,
            totalBytes: 1_024
        )

        XCTAssertEqual(answer.status, 308)
        XCTAssertEqual(answer.rangeHeader, "bytes=0-511")
        let request = try lastRequest()
        XCTAssertEqual(
            request.url.absoluteString,
            "https://drive.example/session/9?upload_id=abc",
            "the session URI is used verbatim"
        )
        XCTAssertEqual(request.headers["Content-Range"], "bytes 0-511/1024")
        XCTAssertEqual(transport.sent.last?.byteRange, 0..<512)
        XCTAssertEqual(transport.sent.last?.fileURL, payload, "streamed from the file, not a Data")
    }

    func testTheResumeProbeIsAnEmptyPutWithAStarRange() async throws {
        transport.responses = [UploadResponse(status: 308, headers: ["Range": "bytes=0-42"])]
        let answer = try await writer.probeSession(
            sessionUri: URL(string: "https://drive.example/session/9")!,
            totalBytes: 100
        )
        XCTAssertEqual(answer.rangeHeader, "bytes=0-42")
        let request = try lastRequest()
        XCTAssertEqual(request.method, "PUT")
        XCTAssertEqual(request.headers["Content-Range"], "bytes */100")
        XCTAssertEqual(request.headers["Content-Length"], "0")
        XCTAssertNil(request.body, "a probe sends no bytes")
        XCTAssertNil(transport.sent.last?.fileURL)
    }

    /// A resumable session opens against the **upload** host. Posting bytes to the ordinary
    /// endpoint silently creates a file whose contents are the JSON metadata.
    func testContentRequestsGoToTheUploadHost() async throws {
        transport.responses = [
            UploadResponse(status: 200, headers: ["Location": "https://drive.example/session/1"])
        ]
        _ = try await writer.startResumableSession(
            fileId: nil,
            patch: DriveMetadataPatch(id: "new"),
            totalBytes: 10,
            contentType: "application/pdf",
            addParents: [],
            removeParents: []
        )
        let request = try lastRequest()
        XCTAssertTrue(
            request.url.path.hasPrefix("/upload/drive/v3/"),
            "content goes to the upload host: \(request.url.path)"
        )
        XCTAssertEqual(request.queryItems["uploadType"], "resumable")
        XCTAssertEqual(request.headers["X-Upload-Content-Length"], "10")
        XCTAssertEqual(request.method, "POST", "a create with no fileId is a POST")
    }

    /// The shipping client's own half of clause 18's already-gone rule: a `404` on a delete is not
    /// raised at all, so the coordinator never has to decide about it.
    func testTheClientAbsorbsAFourOhFourOnDelete() async throws {
        transport.responses = [
            UploadResponse(status: 404, body: Data("{\"error\":{\"message\":\"not found\"}}".utf8))
        ]
        try await writer.deleteFile(fileId: "gone")

        // The positive control: a 403 on the same verb does raise.
        transport.responses = [
            UploadResponse(
                status: 403,
                body: Data(
                    "{\"error\":{\"errors\":[{\"reason\":\"insufficientFilePermissions\"}]}}".utf8
                )
            )
        ]
        do {
            try await writer.deleteFile(fileId: "not-mine")
            XCTFail("a permission refusal must not read as a delete that happened")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure.status, 403)
            XCTAssertTrue(failure.isPermissionRefused)
        }
    }

    /// A `409` on a create is the answer clause 12 depends on, so it must survive as a `409`
    /// rather than being flattened into a generic failure.
    func testAConflictSurvivesAsAConflict() async throws {
        transport.responses = [
            UploadResponse(
                status: 409,
                body: Data("{\"error\":{\"message\":\"A file with this id already exists\"}}".utf8)
            )
        ]
        do {
            _ = try await writer.createMetadata(DriveMetadataPatch(id: "taken"))
            XCTFail("a 409 must not read as success")
        } catch let failure as DriveWriteFailure {
            XCTAssertTrue(failure.isConflict)
            XCTAssertEqual(failure.status, 409)
        }
    }

    // MARK: - The multipart body

    /// Composed on disk and streamed, never assembled in memory (R14).
    func testTheMultipartBodyIsComposedOnDiskAndCarriesBothParts() async throws {
        let payload = scratch.appendingPathComponent("multi.bin")
        FileManager.default.createFile(atPath: payload.path, contents: Data("PAYLOAD".utf8))
        transport.responses = [UploadResponse(status: 200, body: Data("{\"id\":\"f\"}".utf8))]

        _ = try await writer.uploadWholeFile(
            fileId: nil,
            patch: DriveMetadataPatch(id: "f", name: "n.pdf"),
            plan: .multipart,
            fileURL: payload,
            contentType: "application/pdf",
            addParents: [],
            removeParents: []
        )

        let entry = try XCTUnwrap(transport.sent.last)
        XCTAssertEqual(entry.request.queryItems["uploadType"], "multipart")
        let bodyURL = try XCTUnwrap(entry.fileURL, "the body is a file, not a Data")
        XCTAssertNotEqual(bodyURL, payload, "the composed body is its own file")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: bodyURL.path),
            "and it is removed once the request returns rather than left in the container"
        )
        let composed = String(decoding: try XCTUnwrap(entry.bodyOnDisk), as: UTF8.self)
        XCTAssertTrue(composed.contains("\"name\":\"n.pdf\""), "the metadata part")
        XCTAssertTrue(composed.contains("PAYLOAD"), "and the content part")
        XCTAssertTrue(
            entry.request.headers["Content-Type"]?.hasPrefix("multipart/related; boundary=") == true
        )
    }

    // MARK: - Slicing

    func testAByteRangeIsMaterialisedExactly() throws {
        let source = scratch.appendingPathComponent("source.bin")
        FileManager.default.createFile(
            atPath: source.path,
            contents: Data((0..<200).map { UInt8($0 % 251) })
        )
        let slice = try FileSlicing.materialise(source, byteRange: 50..<130, into: scratch)
        defer { try? FileManager.default.removeItem(at: slice) }
        let bytes = try Data(contentsOf: slice)
        XCTAssertEqual(bytes.count, 80)
        XCTAssertEqual(bytes.first, UInt8(50 % 251))
        XCTAssertEqual(bytes.last, UInt8(129 % 251))
    }
}

/// The `HTTPPerforming` the write path must never reach: every write goes through the transport,
/// and the client is used only to compose the request.
struct NeverCalledHTTP: HTTPPerforming {
    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        XCTFail("a write must not go through the read client's HTTP path")
        return HTTPResponse(status: 500, body: Data())
    }
}
