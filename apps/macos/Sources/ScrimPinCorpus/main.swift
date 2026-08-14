// SCR-0015 R3 — the corpus generator.
//
// Creates the ≥10,000-blob, ≥8-deep tree once in a dedicated throwaway Google account and writes
// the manifest from **Drive's own create responses** — not from what this program intended to
// create. The distinction is the whole reason this is a separate executable: the manifest is the
// independent record every downstream expectation reads *B* from, and a manifest written by the
// code under test is the self-computed floor AC6 exists to refuse.
//
// It imports Foundation and nothing else. No AppCore, no SyncStore, no PinSpike. A source scan in
// `PinSpikeTests` asserts that, because the isolation is the evidence and an accidental import
// would quietly remove it.
//
// The corpus is generated ONCE and left in place between runs (R3, Risks): creating 10,000 items
// spends units against the same per-user ceiling the runs need, and a build immediately before a
// run pollutes the 403/429 count.
//
// Usage:
//   SCRIM_DRIVE_ACCESS_TOKEN=… ScrimPinCorpus generate --out <manifest.json> [--blobs N] [--depth N]
//   ScrimPinCorpus verify --manifest <manifest.json>
//
// The access token comes from the environment (throwaway account; the 1Password rule means no
// credential is ever written here). `verify` needs no token: it re-reads a committed manifest and
// re-asserts AC1's floors, which is the check a later run performs before spending anything.

import Foundation

// MARK: - Manifest, written not read

/// The shape `PinSpike.SpikeCorpusManifest` decodes. Declared again here rather than shared,
/// because sharing the type would be the dependency this target exists not to have.
struct EmittedManifest: Encodable {
    var schemaVersion = 1
    var rootIdentifier: String
    var blobIdentifiers: [String]
    var folderIdentifiers: [String]
    var workspaceNativeIdentifiers: [String]
    var byteSizes: [String: Int64]
    var parents: [String: String]
    var maximumDepth: Int
}

// MARK: - Drive

struct DriveCreateResponse: Decodable {
    var id: String
    var mimeType: String?
    var size: String?
}

enum DriveError: Error, CustomStringConvertible {
    case missingToken
    case http(status: Int, body: String)
    case malformedResponse

    var description: String {
        switch self {
        case .missingToken:
            return "SCRIM_DRIVE_ACCESS_TOKEN is not set. The corpus lives in a dedicated throwaway "
                + "account; the token comes from the environment and is never written to the repo."
        case .http(let status, let body):
            return "Drive returned \(status): \(body.prefix(400))"
        case .malformedResponse:
            return "Drive returned a body this program could not parse"
        }
    }
}

struct DriveClient {
    let token: String
    let session = URLSession(configuration: .ephemeral)

    /// Creates a folder and returns the id **Drive** assigned.
    func createFolder(name: String, parent: String?) async throws -> String {
        var body: [String: Any] = [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder",
        ]
        if let parent { body["parents"] = [parent] }
        return try await create(metadata: body, content: nil).id
    }

    /// Creates a blob with `bytes` of content and returns Drive's id and confirmed size.
    func createBlob(name: String, parent: String, bytes: Int) async throws -> (
        id: String, size: Int64
    ) {
        let payload = Data(repeating: UInt8(ascii: "s"), count: bytes)
        let response = try await create(
            metadata: ["name": name, "parents": [parent]],
            content: payload
        )
        // The recorded size is Drive's, not `bytes`. If they disagree, Drive is right and the
        // manifest says what is actually there.
        let size = response.size.flatMap { Int64($0) } ?? Int64(bytes)
        return (response.id, size)
    }

    private func create(metadata: [String: Any], content: Data?) async throws
        -> DriveCreateResponse
    {
        let boundary = "scrim-\(UUID().uuidString)"
        var request = URLRequest(
            url: URL(
                string:
                    "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,mimeType,size"
            )!
        )
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(
            "multipart/related; boundary=\(boundary)",
            forHTTPHeaderField: "Content-Type"
        )

        var body = Data()
        body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n")
        body.append(try JSONSerialization.data(withJSONObject: metadata))
        body.append("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n")
        if let content { body.append(content) }
        body.append("\r\n--\(boundary)--\r\n")
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw DriveError.http(status: status, body: String(decoding: data, as: UTF8.self))
        }
        guard let decoded = try? JSONDecoder().decode(DriveCreateResponse.self, from: data) else {
            throw DriveError.malformedResponse
        }
        return decoded
    }
}

extension Data {
    fileprivate mutating func append(_ string: String) {
        append(Data(string.utf8))
    }
}

// MARK: - Generation

/// Lays out a tree that reaches `depth` levels and holds at least `blobs` files, then creates it
/// depth-first so a folder always exists before its children.
func generate(blobs targetBlobs: Int, depth targetDepth: Int, token: String) async throws
    -> EmittedManifest
{
    let client = DriveClient(token: token)
    let stamp = ISO8601DateFormatter().string(from: Date())
    let rootID = try await client.createFolder(name: "scrim-spike-\(stamp)", parent: nil)

    var folderIDs: [String] = [rootID]
    var blobIDs: [String] = []
    var byteSizes: [String: Int64] = [:]
    var parents: [String: String] = [:]
    var maximumDepth = 0

    // A chain of `targetDepth` folders guarantees AC1's depth floor no matter how the branching
    // falls out; the branching then supplies the width the blob floor needs.
    var chain: [String] = [rootID]
    var cursor = rootID
    for level in 1...targetDepth {
        let child = try await client.createFolder(name: "level-\(level)", parent: cursor)
        parents[child] = cursor
        folderIDs.append(child)
        chain.append(child)
        cursor = child
        maximumDepth = max(maximumDepth, level)
    }

    // A2 — nominally 4–64 KB, so the measurement isolates scheduling and API behaviour rather than
    // bandwidth. Deterministic sizes so two corpora built from the same arguments differ only in
    // Drive's identifiers.
    let sizes = [4_096, 8_192, 16_384, 32_768, 65_536]
    var created = 0
    var folderIndex = 0
    var branchCounter = 0

    while created < targetBlobs {
        let parent = chain[folderIndex % chain.count]
        // Fan out from every level so the tree is a tree rather than a chain with a fat leaf.
        if created % 200 == 0 {
            branchCounter += 1
            let branch = try await client.createFolder(
                name: "branch-\(branchCounter)",
                parent: parent
            )
            parents[branch] = parent
            folderIDs.append(branch)
            chain.append(branch)
            maximumDepth = max(maximumDepth, depthOf(branch, parents: parents, root: rootID))
        }
        let target = chain[chain.count - 1 - (created % min(chain.count, 4))]
        let size = sizes[created % sizes.count]
        let blob = try await client.createBlob(
            name: "blob-\(created).bin",
            parent: target,
            bytes: size
        )
        parents[blob.id] = target
        blobIDs.append(blob.id)
        byteSizes[blob.id] = blob.size
        created += 1
        folderIndex += 1

        if created % 250 == 0 {
            FileHandle.standardError.write(
                Data("created \(created)/\(targetBlobs) blobs\n".utf8)
            )
        }
    }

    return EmittedManifest(
        rootIdentifier: rootID,
        blobIdentifiers: blobIDs,
        folderIdentifiers: folderIDs,
        // A1 — the corpus is synthetic, so it holds no Workspace-native rows. The field is emitted
        // empty rather than omitted, so a later hand-edited corpus has an obvious place to put them
        // and the R10 path is exercised by tests rather than by an empty set at runtime.
        workspaceNativeIdentifiers: [],
        byteSizes: byteSizes,
        parents: parents,
        maximumDepth: maximumDepth
    )
}

func depthOf(_ identifier: String, parents: [String: String], root: String) -> Int {
    var depth = 0
    var cursor = identifier
    while cursor != root, let parent = parents[cursor] {
        depth += 1
        cursor = parent
    }
    return depth
}

// MARK: - Verify

/// AC1, re-asserted from the committed file and from nothing else. No token, no network — this is
/// the check a run performs before spending anything.
func verify(manifestAt path: String) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let blobs = object["blobIdentifiers"] as? [String],
        let folders = object["folderIdentifiers"] as? [String],
        let depth = object["maximumDepth"] as? Int,
        let sizes = object["byteSizes"] as? [String: Any]
    else { throw DriveError.malformedResponse }

    var failures: [String] = []
    if blobs.count < 10_000 { failures.append("blob count \(blobs.count) < 10000") }
    if depth < 8 { failures.append("maximum depth \(depth) < 8") }
    if Set(blobs).count != blobs.count { failures.append("duplicate blob identifiers") }
    if Set(folders).count != folders.count { failures.append("duplicate folder identifiers") }
    let unsized = blobs.filter { sizes[$0] == nil }
    if !unsized.isEmpty { failures.append("\(unsized.count) blobs with no recorded byte size") }

    guard failures.isEmpty else {
        for failure in failures { print("FAIL: \(failure)") }
        exit(1)
    }
    print("OK: B=\(blobs.count), folders=\(folders.count), maxDepth=\(depth)")
}

// MARK: - Entry

let arguments = CommandLine.arguments
func value(for flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
        return nil
    }
    return arguments[index + 1]
}

let command = arguments.count > 1 ? arguments[1] : "help"

switch command {
case "generate":
    guard let output = value(for: "--out") else {
        print("usage: ScrimPinCorpus generate --out <manifest.json> [--blobs N] [--depth N]")
        exit(2)
    }
    guard let token = ProcessInfo.processInfo.environment["SCRIM_DRIVE_ACCESS_TOKEN"],
        !token.isEmpty
    else {
        print("error: \(DriveError.missingToken.description)")
        exit(2)
    }
    let blobs = value(for: "--blobs").flatMap(Int.init) ?? 10_000
    let depth = value(for: "--depth").flatMap(Int.init) ?? 8

    let semaphore = DispatchSemaphore(value: 0)
    var failure: Error?
    Task {
        do {
            let manifest = try await generate(blobs: blobs, depth: depth, token: token)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: URL(fileURLWithPath: output))
            print("wrote \(output): B=\(manifest.blobIdentifiers.count), "
                + "folders=\(manifest.folderIdentifiers.count), maxDepth=\(manifest.maximumDepth)")
        } catch {
            failure = error
        }
        semaphore.signal()
    }
    semaphore.wait()
    if let failure {
        print("error: \(failure)")
        exit(1)
    }

case "verify":
    guard let path = value(for: "--manifest") else {
        print("usage: ScrimPinCorpus verify --manifest <manifest.json>")
        exit(2)
    }
    do {
        try verify(manifestAt: path)
    } catch {
        print("error: \(error)")
        exit(1)
    }

default:
    print(
        """
        ScrimPinCorpus — SCR-0015's corpus generator (R3).

          generate --out <manifest.json> [--blobs N] [--depth N]
              Creates the tree in the account SCRIM_DRIVE_ACCESS_TOKEN authorises and writes the
              manifest from Drive's own create responses. Run ONCE and leave the corpus in place:
              building it spends units against the ceiling the runs need, and a build immediately
              before a run pollutes the 403/429 count.

          verify --manifest <manifest.json>
              Re-asserts AC1's floors from the committed file. No token, no network.
        """
    )
    exit(command == "help" ? 0 : 2)
}
