import Foundation

/// The change log a request reads (clause 14).
///
/// **Shared drives keep change logs separate from the user's.** Google's `about-changelogs`:
/// *"After a file is moved to a shared drive, that shared drive change log continues logging
/// changes for that file, not the user change log"*, and in the other direction *"changes to those
/// items are tracked in the user change log, not the shared drive change log."* So an account with
/// N shared drives has N+1 logs, each with its own token row.
///
/// `includeItemsFromAllDrives` does **not** make the user log a superset: it governs which *items*
/// a response may contain, not which log is read.
public enum ChangeLogScope: Hashable, Sendable, Comparable {
    case userLog
    case sharedDrive(String)

    /// Sentinel used in the `sync_anchors.scope` column. Prefixed so `changeLogAnchors` can find
    /// every log row without matching an unrelated scope.
    public static let prefix = "changes:"
    public static let userLogSentinel = "myDrive"

    public var storeScope: String {
        switch self {
        case .userLog: return "\(Self.prefix)\(Self.userLogSentinel)"
        case let .sharedDrive(id): return "\(Self.prefix)\(id)"
        }
    }

    /// The `driveId` the Drive request carries: absent for the user log.
    public var driveId: String? {
        switch self {
        case .userLog: return nil
        case let .sharedDrive(id): return id
        }
    }

    public init?(storeScope: String) {
        guard storeScope.hasPrefix(Self.prefix) else { return nil }
        let raw = String(storeScope.dropFirst(Self.prefix.count))
        self = raw == Self.userLogSentinel ? .userLog : .sharedDrive(raw)
    }

    public static func < (lhs: ChangeLogScope, rhs: ChangeLogScope) -> Bool {
        lhs.storeScope < rhs.storeScope
    }
}

public struct DriveFileListRequest: Sendable, Equatable {
    /// Parent folder id, or a shared drive id when listing that drive's root. Ignored when
    /// `trashedOnly` is set: Drive's trash is a flag on the file, not a folder, so a trash listing
    /// is a query over the corpus rather than over a parent.
    public var parentId: String
    public var pageSize: Int
    public var pageToken: String?
    /// Set when the parent lives in a shared drive: Drive needs `driveId` + `corpora=drive` to
    /// scope the query, and returns nothing useful without it.
    public var driveId: String?
    /// Resource keys for any link-shared ancestor, sent in `X-Goog-Drive-Resource-Keys`.
    public var resourceKeys: [String: String]
    /// The `.trashContainer` enumerator's query (A3 — trash is read-only here; it enumerates,
    /// and restore and permanent delete are not built).
    public var trashedOnly: Bool

    public init(
        parentId: String,
        pageSize: Int,
        pageToken: String? = nil,
        driveId: String? = nil,
        resourceKeys: [String: String] = [:],
        trashedOnly: Bool = false
    ) {
        self.parentId = parentId
        self.pageSize = pageSize
        self.pageToken = pageToken
        self.driveId = driveId
        self.resourceKeys = resourceKeys
        self.trashedOnly = trashedOnly
    }
}

public struct DriveFileListPage: Sendable, Equatable {
    public var files: [DriveFile]
    public var nextPageToken: String?
    public var incompleteSearch: Bool

    public init(files: [DriveFile], nextPageToken: String? = nil, incompleteSearch: Bool = false) {
        self.files = files
        self.nextPageToken = nextPageToken
        self.incompleteSearch = incompleteSearch
    }
}

/// SCR-0013 R5 — one search request.
///
/// It carries the composed `q` expression and nothing that decides *which corpus* is searched:
/// `corpora`, `spaces`, `supportsAllDrives`, `includeItemsFromAllDrives` and the field mask are
/// applied in the client, once, for the same reason the listing parameters are. Leaving them at
/// their defaults searches the wrong tree — Drive defaults `corpora` to `user`, which returns
/// Shared-with-me files that have **no Finder location at all** and misses files the user can
/// already see inside a shared drive.
public struct DriveSearchRequest: Sendable, Equatable {
    /// The whole `q` expression, already escaped by `SearchQuery`. Never a raw user string.
    public var query: String
    public var pageSize: Int
    public var pageToken: String?

    public init(query: String, pageSize: Int, pageToken: String? = nil) {
        self.query = query
        self.pageSize = pageSize
        self.pageToken = pageToken
    }
}

public struct DriveChangeListRequest: Sendable, Equatable {    public var scope: ChangeLogScope
    public var pageToken: String
    public var pageSize: Int

    public init(scope: ChangeLogScope, pageToken: String, pageSize: Int) {
        self.scope = scope
        self.pageToken = pageToken
        self.pageSize = pageSize
    }
}

public struct DriveChangePage: Sendable, Equatable {
    public var changes: [DriveChange]
    public var nextPageToken: String?
    /// Present only on the final page. Persisting it is what advances the log (clause 14).
    public var newStartPageToken: String?

    public init(
        changes: [DriveChange],
        nextPageToken: String? = nil,
        newStartPageToken: String? = nil
    ) {
        self.changes = changes
        self.nextPageToken = nextPageToken
        self.newStartPageToken = newStartPageToken
    }
}

public struct DriveSharedDrivePage: Sendable, Equatable {
    public var drives: [DriveSharedDrive]
    public var nextPageToken: String?

    public init(drives: [DriveSharedDrive], nextPageToken: String? = nil) {
        self.drives = drives
        self.nextPageToken = nextPageToken
    }
}

/// The whole Drive surface this feature touches.
///
/// **Every request goes through one implementation, and that implementation — not each call site —
/// applies `supportsAllDrives`, `includeItemsFromAllDrives`, the field mask and the resource-key
/// header.** SCR-0007's review found `supportsAllDrives` omitted at *four* call sites; a parameter
/// applied in one place cannot be forgotten in four.
/// SCR-0012 R3 — the `files.get` fallback, and the only Drive call the thumbnail path makes.
///
/// It is here rather than in the thumbnail module for the reason every other request is: this is
/// where `supportsAllDrives`, the field mask and `X-Goog-Drive-Resource-Keys` are applied once. A
/// second client would be a second place to forget them.
public struct DriveThumbnailMetadataRequest: Sendable, Equatable {
    public var fileId: String
    /// Sent as `X-Goog-Drive-Resource-Keys`; without it a link-shared file 404s with a valid token.
    public var resourceKey: String?

    public init(fileId: String, resourceKey: String? = nil) {
        self.fileId = fileId
        self.resourceKey = resourceKey
    }
}

/// The three fields SCR-0012 R3 asks for, and nothing else.
///
/// `thumbnailVersion` is decoded as a **`String`**: Drive's reference types it `string` with
/// `int64` format, so a numeric decode fails on the first response rather than on an edge case.
public struct DriveThumbnailMetadata: Sendable, Equatable, Decodable {
    public var thumbnailLink: String?
    public var thumbnailVersion: String?
    public var hasThumbnail: Bool

    public init(
        thumbnailLink: String? = nil,
        thumbnailVersion: String? = nil,
        hasThumbnail: Bool = false
    ) {
        self.thumbnailLink = thumbnailLink
        self.thumbnailVersion = thumbnailVersion
        self.hasThumbnail = hasThumbnail
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        thumbnailLink = try container.decodeIfPresent(String.self, forKey: .thumbnailLink)
        thumbnailVersion = try container.decodeIfPresent(String.self, forKey: .thumbnailVersion)
        hasThumbnail = try container.decodeIfPresent(Bool.self, forKey: .hasThumbnail) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case thumbnailLink, thumbnailVersion, hasThumbnail
    }
}

public protocol DriveListing: Sendable {
    func listFiles(_ request: DriveFileListRequest) async throws -> DriveFileListPage
    /// SCR-0012 R3 — one `files.get` (5 units), field-masked to the three thumbnail fields.
    func thumbnailMetadata(
        _ request: DriveThumbnailMetadataRequest
    ) async throws -> DriveThumbnailMetadata
    /// SCR-0013 R5 — a search over the whole corpus the domain enumerates.
    func searchFiles(_ request: DriveSearchRequest) async throws -> DriveFileListPage
    func listSharedDrives(pageToken: String?, pageSize: Int) async throws -> DriveSharedDrivePage
    /// Clause 13 — called **once per change log**: with no `driveId` for the user log, and once
    /// per shared drive with that drive's id.
    func startPageToken(scope: ChangeLogScope) async throws -> String
    func listChanges(_ request: DriveChangeListRequest) async throws -> DriveChangePage
    /// SCR-0011 clause 22 — one file by id, for resolving a shortcut's target.
    ///
    /// `resourceKey` is the **target's** key (`shortcutDetails.targetResourceKey`), sent as
    /// `id/resourceKey`. Without it a link-shared target 404s and falls through to clause 24's
    /// `.glink` fallback even though the user can open the same file in a browser — and it is
    /// omitted entirely when absent, never sent as `id/`.
    func file(id: String, resourceKey: String?) async throws -> DriveFile
    /// SCR-0011 clause 16 — `about.get?fields=exportFormats`, source MIME → export MIME types.
    ///
    /// Called once per account per session. The result is what the stored `app.scrim.canExport`
    /// boolean is derived from, because a File Provider activation rule is a static `NSPredicate`
    /// and cannot ask Drive anything at menu time.
    func exportFormats() async throws -> [String: [String]]
}

public enum DriveLimits {
    /// Drive's documented maximum `pageSize` for `files.list` and `changes.list`.
    public static let maximumPageSize = 1_000
    /// Clause 9 — what the extension asks for when the observer offers no suggestion. Both
    /// `suggestedPageSize` and `suggestedBatchSize` are `@optional` protocol properties, so
    /// "absent" and "reported as 0" are both normal and both land here.
    public static let defaultPageSize = 200

    /// Clamps an observer's suggestion into Drive's range. A suggestion of 0 means the observer
    /// did not offer one.
    public static func pageSize(suggested: Int?) -> Int {
        guard let suggested, suggested > 0 else { return defaultPageSize }
        return min(suggested, maximumPageSize)
    }
}
