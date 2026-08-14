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

    public static let defaultBaseURL = URL(string: "https://www.googleapis.com/drive/v3/")!

    public init(
        http: HTTPPerforming,
        baseURL: URL = DriveClient.defaultBaseURL,
        accessToken: @escaping AccessTokenProvider
    ) {
        self.http = http
        self.baseURL = baseURL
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

    public func listSharedDrives(
        pageToken: String?,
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

    // MARK: - The one request path

    private func get(
        _ path: String,
        query: [String: String],
        resourceKeys: [String: String]
    ) async throws -> Data {
        var components = URLComponents(
            url: baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )
        var items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        // Applied here and nowhere else. Both are required for a shared drive to be visible at
        // all, and neither is a per-call decision.
        items.append(URLQueryItem(name: "supportsAllDrives", value: "true"))
        items.append(URLQueryItem(name: "includeItemsFromAllDrives", value: "true"))
        components?.queryItems = items.sorted { $0.name < $1.name }
        guard let url = components?.url else {
            throw DriveFailure.transient(status: nil, detail: "could not compose \(path) URL")
        }

        let token = try await accessToken()
        var headers = ["Authorization": "Bearer \(token)"]
        if !resourceKeys.isEmpty {
            // Drive's documented header form: `fileId1/key1,fileId2/key2`. Without it a
            // link-shared file 404s even with a valid token.
            headers["X-Goog-Drive-Resource-Keys"] =
                resourceKeys
                .sorted { $0.key < $1.key }
                .map { "\($0.key)/\($0.value)" }
                .joined(separator: ",")
        }

        let response: HTTPResponse
        do {
            response = try await http.perform(
                HTTPRequest(url: url, method: "GET", headers: headers, body: nil)
            )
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
}
