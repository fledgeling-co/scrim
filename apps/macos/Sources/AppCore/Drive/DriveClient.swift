import Foundation

/// The shipping `DriveListing`.
///
/// **Every parameter that must be on every request is applied here, once.** `supportsAllDrives`,
/// `includeItemsFromAllDrives`, the field mask and `X-Goog-Drive-Resource-Keys` are properties of
/// the client, not of a call site — SCR-0007's review found `supportsAllDrives` missing at four
/// separate call sites, and a value applied in one place cannot be forgotten in four.
///
/// It holds no token. The access token is fetched per request through an injected async provider,
/// because the extension and the host each read it from their own process and a cached copy here
/// would diverge from the store's (`TokenProvider` is stateless for the same reason).
public struct DriveClient: DriveListing {
    public typealias AccessTokenProvider = @Sendable () async throws -> String

    private let http: HTTPPerforming
    private let accessToken: AccessTokenProvider
    private let baseURL: URL
    private let uploadBaseURL: URL

    public static let defaultBaseURL = URL(string: "https://www.googleapis.com/drive/v3/")!
    /// Uploads go to a different host path. Drive's resumable, multipart and media endpoints all
    /// live under `/upload/drive/v3/`, and posting bytes to the ordinary endpoint silently creates
    /// a file with the JSON as its contents.
    public static let defaultUploadBaseURL = URL(
        string: "https://www.googleapis.com/upload/drive/v3/"
    )!

    public init(
        http: HTTPPerforming,
        baseURL: URL = DriveClient.defaultBaseURL,
        uploadBaseURL: URL = DriveClient.defaultUploadBaseURL,
        accessToken: @escaping AccessTokenProvider
    ) {
        self.http = http
        self.baseURL = baseURL
        self.uploadBaseURL = uploadBaseURL
        self.accessToken = accessToken
    }

    public func listFiles(_ request: DriveFileListRequest) async throws -> DriveFileListPage {
        var query: [String: String] = [
            // Trashed items are enumerated by the trash enumerator, from its own query. A folder
            // listing that included them would show deleted files in their old folder.
            "q": request.trashedOnly
                ? "trashed = true"
                : "'\(Self.escapeQueryLiteral(request.parentId))' in parents and trashed = false",
            "fields": DriveFieldMask.filesList,
            "pageSize": String(min(request.pageSize, DriveLimits.maximumPageSize)),
            "orderBy": "name_natural,createdTime",
        ]
        if let pageToken = request.pageToken { query["pageToken"] = pageToken }
        if let driveId = request.driveId {
            // A shared-drive query needs both, or Drive searches the user's corpus and finds
            // nothing under a shared-drive parent.
            query["driveId"] = driveId
            query["corpora"] = "drive"
        }
        let data = try await get("files", query: query, resourceKeys: request.resourceKeys)
        return try Self.decodeFileListPage(data)
    }

    /// SCR-0012 R3 — the thumbnail `files.get`.
    ///
    /// `supportsAllDrives` and the resource-key header come from `authorizedRequest`, which is why
    /// this routes through the shared path rather than composing its own URL: SCR-0005's review
    /// found `supportsAllDrives` missing at four call sites that each built their own.
    public func thumbnailMetadata(
        _ request: DriveThumbnailMetadataRequest
    ) async throws -> DriveThumbnailMetadata {
        let data = try await get(
            "files/\(request.fileId)",
            query: ["fields": DriveFieldMask.thumbnailGet],
            resourceKeys: request.resourceKey.map { [request.fileId: $0] } ?? [:]
        )
        return try Self.decode(DriveThumbnailMetadata.self, from: data)
    }

    /// SCR-0013 R5 — the search call.
    ///
    /// **The corpus parameters are the correction, and they live here rather than at the call
    /// site.** `corpora=allDrives` + `spaces=drive` (with `supportsAllDrives` and
    /// `includeItemsFromAllDrives` from the shared request path) is the tree Finder shows: My Drive
    /// plus every shared drive. Drive's defaults are `corpora=user` and both all-drives flags
    /// false, which searches a *different* tree from the one on screen — Shared-with-me files the
    /// user has no Finder location for appear, and files inside a shared drive they are looking at
    /// do not.
    ///
    /// The field mask is `DriveFieldMask.filesList`, the same one enumeration sends, because this
    /// call's results are persisted (R16). A mask correct for resolving an item is short for
    /// storing one, and widening it costs nothing: a `files.list` is 100 quota units whatever it
    /// returns.
    public func searchFiles(_ request: DriveSearchRequest) async throws -> DriveFileListPage {
        var query: [String: String] = [
            "q": request.query,
            "fields": DriveFieldMask.filesList,
            "pageSize": String(min(max(request.pageSize, 1), DriveLimits.maximumPageSize)),
            "corpora": "allDrives",
            "spaces": "drive",
        ]
        if let pageToken = request.pageToken { query["pageToken"] = pageToken }
        let data = try await get("files", query: query, resourceKeys: [:])
        return try Self.decodeFileListPage(data)
    }

    public func listSharedDrives(        pageToken: String?,
        pageSize: Int
    ) async throws -> DriveSharedDrivePage {
        var query: [String: String] = [
            "fields": DriveFieldMask.drivesList,
            "pageSize": String(min(pageSize, 100)),
        ]
        if let pageToken { query["pageToken"] = pageToken }
        let data = try await get("drives", query: query, resourceKeys: [:])
        let decoded = try Self.decode(SharedDrivesEnvelope.self, from: data)
        return DriveSharedDrivePage(
            drives: decoded.drives ?? [],
            nextPageToken: decoded.nextPageToken
        )
    }

    public func startPageToken(scope: ChangeLogScope) async throws -> String {
        var query: [String: String] = ["supportsAllDrives": "true"]
        if let driveId = scope.driveId { query["driveId"] = driveId }
        let data = try await get("changes/startPageToken", query: query, resourceKeys: [:])
        let decoded = try Self.decode(StartPageTokenEnvelope.self, from: data)
        guard let token = decoded.startPageToken else {
            throw DriveFailure.transient(
                status: nil,
                detail: "changes.getStartPageToken returned no startPageToken"
            )
        }
        return token
    }

    public func listChanges(_ request: DriveChangeListRequest) async throws -> DriveChangePage {
        var query: [String: String] = [
            "pageToken": request.pageToken,
            "pageSize": String(min(request.pageSize, DriveLimits.maximumPageSize)),
            "fields": DriveFieldMask.changesList,
            // Clause 14 — removals must be visible, or a deleted file lives on locally forever.
            "includeRemoved": "true",
        ]
        if let driveId = request.scope.driveId { query["driveId"] = driveId }
        let data = try await get("changes", query: query, resourceKeys: [:])
        let decoded = try Self.decode(ChangesEnvelope.self, from: data)
        return DriveChangePage(
            changes: decoded.changes ?? [],
            nextPageToken: decoded.nextPageToken,
            newStartPageToken: decoded.newStartPageToken
        )
    }

    // MARK: - SCR-0011

    public func file(id: String, resourceKey: String?) async throws -> DriveFile {
        // The key goes through the same one request path as everything else, which is what makes
        // "never `fileId/`" a property of the client rather than of this call site: `get` omits
        // the header entirely for an empty dictionary.
        var keys: [String: String] = [:]
        if let resourceKey, !resourceKey.isEmpty { keys[id] = resourceKey }
        let data = try await get(
            "files/\(id)",
            query: ["fields": DriveFieldMask.filesGet],
            resourceKeys: keys
        )
        return try Self.decode(DriveFile.self, from: data)
    }

    public func exportFormats() async throws -> [String: [String]] {
        let data = try await get(
            "about",
            query: ["fields": DriveFieldMask.aboutExportFormats],
            resourceKeys: [:]
        )
        return try Self.decode(AboutEnvelope.self, from: data).exportFormats ?? [:]
    }

    // MARK: - The one request path

    /// Where a request is addressed. `absolute` exists for a resumable session URI, which Drive
    /// mints and which carries its own query.
    public enum DriveRequestBase: Sendable, Equatable {
        case api
        case upload
        case absolute(URL)
    }

    /// Read or write. Both send `supportsAllDrives`; only a read sends
    /// `includeItemsFromAllDrives`, which is a list-only parameter.
    public enum DriveRequestScope: Sendable, Equatable {
        case read
        case write
    }

    /// **The one place the always-on parameters and the bearer token are applied.**
    ///
    /// SCR-0007's review found `supportsAllDrives` missing at four separate call sites, and
    /// SCR-0007 clause 11a is explicit about what its absence costs: a rename, move, save, trash or
    /// empty-trash on a Shared Drive item returns `404 notFound`, clause 18 reads a 404 as "already
    /// gone", and Finder believes a file was deleted that is still on Drive. A value applied here
    /// cannot be forgotten at seven new write call sites, which is why the write verbs compose
    /// through this rather than standing up a second client.
    public func authorizedRequest(
        method: String,
        path: String = "",
        query: [String: String] = [:],
        scope: DriveRequestScope = .write,
        base: DriveRequestBase = .api,
        headers: [String: String] = [:],
        body: Data? = nil,
        resourceKeys: [String: String] = [:]
    ) async throws -> HTTPRequest {
        let url = try composeURL(path: path, query: query, scope: scope, base: base)
        let token = try await accessToken()
        var allHeaders = headers
        allHeaders["Authorization"] = "Bearer \(token)"
        if !resourceKeys.isEmpty {
            // Drive's documented header form: `fileId1/key1,fileId2/key2`. Without it a
            // link-shared file 404s even with a valid token.
            allHeaders["X-Goog-Drive-Resource-Keys"] =
                resourceKeys
                .sorted { $0.key < $1.key }
                .map { "\($0.key)/\($0.value)" }
                .joined(separator: ",")
        }
        return HTTPRequest(url: url, method: method, headers: allHeaders, body: body)
    }

    func composeURL(
        path: String,
        query: [String: String],
        scope: DriveRequestScope,
        base: DriveRequestBase
    ) throws -> URL {
        let root: URL
        switch base {
        case .api: root = path.isEmpty ? baseURL : baseURL.appendingPathComponent(path)
        case .upload: root = path.isEmpty ? uploadBaseURL : uploadBaseURL.appendingPathComponent(path)
        case let .absolute(url):
            // A session URI is Drive's own, complete with its query. Adding parameters to it is
            // not ours to do.
            guard query.isEmpty else {
                throw DriveFailure.transient(
                    status: nil,
                    detail: "a resumable session URI takes no extra query parameters"
                )
            }
            return url
        }
        var components = URLComponents(url: root, resolvingAgainstBaseURL: false)
        var items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        // Applied here and nowhere else. Required for a shared drive to be visible or writable at
        // all, and never a per-call decision.
        items.append(URLQueryItem(name: "supportsAllDrives", value: "true"))
        if scope == .read {
            items.append(URLQueryItem(name: "includeItemsFromAllDrives", value: "true"))
        }
        components?.queryItems = items.sorted { $0.name < $1.name }
        guard let url = components?.url else {
            throw DriveFailure.transient(status: nil, detail: "could not compose \(path) URL")
        }
        return url
    }

    /// SCR-0017 A7 and clause 1 — the pre-commit read.
    ///
    /// **One `files.get` (5 quota units), never a `files.list` (100).** Clause 1 has to compare the
    /// item's identity *immediately before commit*, and the stored row is as old as the last
    /// enumeration tick — up to the poll interval, default 30 seconds. Comparing against that would
    /// widen R1's residual race from milliseconds to the poll interval, on every save.
    ///
    /// The mask is `fileGroup`, the same field set enumeration reads, so the `contentVersion` this
    /// produces is derivable by SCR-0005's canonical formula rather than by a second one (B1).
    public func getFile(
        id: String,
        resourceKeys: [String: String]
    ) async throws -> DriveFile {
        let data = try await get(
            "files/\(id)",
            query: ["fields": DriveFieldMask.fileGroup],
            resourceKeys: resourceKeys
        )
        return try Self.decode(DriveFile.self, from: data)
    }

    private func get(
        _ path: String,
        query: [String: String],
        resourceKeys: [String: String]
    ) async throws -> Data {        let request = try await authorizedRequest(
            method: "GET",
            path: path,
            query: query,
            scope: .read,
            resourceKeys: resourceKeys
        )

        let response: HTTPResponse
        do {
            response = try await http.perform(request)
        } catch let failure as DriveFailure {
            throw failure
        } catch {
            throw DriveErrorClassifier.classify(transportError: error)
        }

        guard (200..<300).contains(response.status) else {
            throw DriveErrorClassifier.classify(status: response.status, body: response.body)
        }
        return response.body
    }

    // MARK: - Decoding

    static func decodeFileListPage(_ data: Data) throws -> DriveFileListPage {
        let decoded = try decode(FilesEnvelope.self, from: data)
        return DriveFileListPage(
            files: decoded.files ?? [],
            nextPageToken: decoded.nextPageToken,
            incompleteSearch: decoded.incompleteSearch ?? false
        )
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw DriveFailure.transient(
                status: nil,
                detail: "could not decode a Drive response: \(error)"
            )
        }
    }

    /// Drive's `q` is a quoted-string grammar: a `'` or `\` inside a literal has to be escaped or
    /// the query is either rejected or, worse, silently altered.
    static func escapeQueryLiteral(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    struct FilesEnvelope: Decodable {
        var files: [DriveFile]?
        var nextPageToken: String?
        var incompleteSearch: Bool?
    }

    struct ChangesEnvelope: Decodable {
        var changes: [DriveChange]?
        var nextPageToken: String?
        var newStartPageToken: String?
    }

    struct SharedDrivesEnvelope: Decodable {
        var drives: [DriveSharedDrive]?
        var nextPageToken: String?
    }

    struct StartPageTokenEnvelope: Decodable {
        var startPageToken: String?
    }

    struct AboutEnvelope: Decodable {
        var exportFormats: [String: [String]]?
    }
}
