import Foundation

/// The Drive fields this product asks for, in **one** place.
///
/// Two properties matter and neither is obvious from a call site:
///
/// - **Widening this list does not change what a call costs.** A `files.list` is 100 quota units
///   whether it returns three fields or thirty. So the only reason a field is ever missing is
///   that nobody wrote it down — and that is exactly how three downstream features (SCR-0009's
///   Sharing decoration, SCR-0011's resource keys, SCR-0012's thumbnails) came to depend on
///   fields no enumerator requested. `spec-SCR-0001`'s consolidated table is the storage half of
///   this list; this is the request half, and **a spec that needs a Drive field adds it here**.
/// - **A field mask is not optional on `files.list`.** Omitting `fields` returns Drive's small
///   default set, which does not include `parents`, `md5Checksum` or `capabilities` — so an
///   enumerator that forgets it silently loses the tree structure rather than failing.
public enum DriveFieldMask {
    /// Per-file fields. Ordered by what they are for rather than alphabetically, so a reader can
    /// see which feature loses what if one is dropped.
    static let fileFields: [String] = [
        // Identity and structure (SCR-0005 clauses 3, 4, 7).
        "id", "name", "mimeType", "parents", "trashed", "driveId",
        // Versioning (clause 5). `version` feeds `metadataVersion` only — never
        // `contentVersion`, because it increments on rename and would invalidate the local copy.
        "version", "modifiedTime", "size", "md5Checksum", "sha256Checksum", "headRevisionId",
        // Shortcuts (clause 7's `symlinkTargetPath` mapping).
        "shortcutDetails(targetId,targetMimeType,targetResourceKey)",
        // Capabilities, the subset that feeds the emitted File Provider capabilities and
        // therefore has to move `metadataVersion` when it changes.
        "capabilities(canEdit,canRename,canDelete,canAddChildren,canDownload)",
        // Downstream contract (spec-SCR-0001's consolidated table). Free to request.
        "resourceKey", "webViewLink",
        "thumbnailLink", "thumbnailVersion", "hasThumbnail",
        "shared", "ownedByMe",
        // SCR-0013 R9 — `NSFileProviderSearchResult` declares `creationDate` and `lastUsedDate`,
        // and nothing else in the mask carries either. Both are nullable in the protocol and are
        // left nil when Drive omits them rather than defaulted to a substituted date, so a mask
        // that omitted them would report every search hit as having no dates at all — with every
        // criterion in that spec green, because "absent from the response" and "absent on the
        // file" are the same thing from inside it.
        "createdTime", "viewedByMeTime",
    ]

    static var fileGroup: String { fileFields.joined(separator: ",") }

    /// `fields` for `files.list`.
    public static var filesList: String { "nextPageToken,incompleteSearch,files(\(fileGroup))" }

    /// `fields` for `changes.list`. `newStartPageToken` appears only on the final page and is what
    /// the next tick starts from, so leaving it out of the mask strands the loop on one page.
    public static var changesList: String {
        "nextPageToken,newStartPageToken,changes(changeType,fileId,removed,driveId,time,file(\(fileGroup)))"
    }

    /// `fields` for `drives.list` — the shared drives whose change logs the loop must also read.
    public static var drivesList: String { "nextPageToken,drives(id,name)" }

    /// `fields` for a single `files.get` (SCR-0011 clause 22). The same per-file group, so a
    /// shortcut's resolved target is described exactly as a listed file would be — anything less
    /// would give the resolution a narrower row than the enumeration writes for everything else.
    public static var filesGet: String { fileGroup }

    /// `fields` for `about.get` (SCR-0011 clause 16). Only the export matrix: `about.get` will
    /// otherwise return a large object, and every other field on it belongs to a feature that has
    /// not asked for one.
    public static let aboutExportFormats = "exportFormats"

    /// SCR-0012 R3 — `fields` for the thumbnail `files.get` fallback.
    ///
    /// Deliberately *narrower* than `fileFields`, which is the one place in this enum that widening
    /// is not free: this call fires once per uncached identifier during a gallery scroll, and the
    /// only thing the thumbnail path can do with any other field is store a partial row over a
    /// complete one.
    public static let thumbnailGet = "thumbnailLink,thumbnailVersion,hasThumbnail"
}

/// One Drive file as this product reads it. A boundary type: every field is exactly what the API
/// returns, and nothing here is derived (CP §1 — parse at the boundary, never trust the shape).
public struct DriveFile: Sendable, Equatable, Decodable {
    public var id: String
    public var name: String
    public var mimeType: String
    /// Drive still returns several parents for legacy data even though `files.update` no longer
    /// accepts them. Clause 7 picks one canonically rather than assuming there is only one.
    public var parents: [String]
    public var trashed: Bool
    public var driveId: String?
    /// "Captures every server-side change" — including renames and moves. This is why it feeds
    /// `metadataVersion` and never `contentVersion` (clause 5).
    public var version: Int64?
    public var modifiedTime: String?
    /// SCR-0013 R9 — `NSFileProviderSearchResult.creationDate`. Nullable there, so nil here when
    /// Drive omits it rather than substituted with anything.
    public var createdTime: String?
    /// SCR-0013 R9 — `NSFileProviderSearchResult.lastUsedDate`.
    public var viewedByMeTime: String?
    public var size: Int64?
    public var md5Checksum: String?
    public var sha256Checksum: String?
    public var headRevisionId: String?
    public var resourceKey: String?
    public var webViewLink: String?
    public var thumbnailLink: String?
    public var thumbnailVersion: String?
    public var hasThumbnail: Bool
    public var shared: Bool
    public var ownedByMe: Bool
    public var shortcutDetails: DriveShortcutDetails?
    public var capabilities: DriveCapabilities?

    public init(
        id: String,
        name: String,
        mimeType: String = DriveMimeType.binary,
        parents: [String] = [],
        trashed: Bool = false,
        driveId: String? = nil,
        version: Int64? = nil,
        modifiedTime: String? = nil,
        createdTime: String? = nil,
        viewedByMeTime: String? = nil,
        size: Int64? = nil,
        md5Checksum: String? = nil,
        sha256Checksum: String? = nil,
        headRevisionId: String? = nil,
        resourceKey: String? = nil,
        webViewLink: String? = nil,
        thumbnailLink: String? = nil,
        thumbnailVersion: String? = nil,
        hasThumbnail: Bool = false,
        shared: Bool = false,
        ownedByMe: Bool = true,
        shortcutDetails: DriveShortcutDetails? = nil,
        capabilities: DriveCapabilities? = nil
    ) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.parents = parents
        self.trashed = trashed
        self.driveId = driveId
        self.version = version
        self.modifiedTime = modifiedTime
        self.createdTime = createdTime
        self.viewedByMeTime = viewedByMeTime
        self.size = size
        self.md5Checksum = md5Checksum
        self.sha256Checksum = sha256Checksum
        self.headRevisionId = headRevisionId
        self.resourceKey = resourceKey
        self.webViewLink = webViewLink
        self.thumbnailLink = thumbnailLink
        self.thumbnailVersion = thumbnailVersion
        self.hasThumbnail = hasThumbnail
        self.shared = shared
        self.ownedByMe = ownedByMe
        self.shortcutDetails = shortcutDetails
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType) ?? DriveMimeType.binary
        parents = try container.decodeIfPresent([String].self, forKey: .parents) ?? []
        trashed = try container.decodeIfPresent(Bool.self, forKey: .trashed) ?? false
        driveId = try container.decodeIfPresent(String.self, forKey: .driveId)
        // Drive serialises `version` and `size` as **strings** (int64 format in the discovery
        // document), not numbers. Decoding them as Int would fail on every real response.
        version = try container.decodeInt64IfPresent(forKey: .version)
        modifiedTime = try container.decodeIfPresent(String.self, forKey: .modifiedTime)
        createdTime = try container.decodeIfPresent(String.self, forKey: .createdTime)
        viewedByMeTime = try container.decodeIfPresent(String.self, forKey: .viewedByMeTime)
        size = try container.decodeInt64IfPresent(forKey: .size)
        md5Checksum = try container.decodeIfPresent(String.self, forKey: .md5Checksum)
        sha256Checksum = try container.decodeIfPresent(String.self, forKey: .sha256Checksum)
        headRevisionId = try container.decodeIfPresent(String.self, forKey: .headRevisionId)
        resourceKey = try container.decodeIfPresent(String.self, forKey: .resourceKey)
        webViewLink = try container.decodeIfPresent(String.self, forKey: .webViewLink)
        thumbnailLink = try container.decodeIfPresent(String.self, forKey: .thumbnailLink)
        thumbnailVersion = try container.decodeIfPresent(String.self, forKey: .thumbnailVersion)
        hasThumbnail = try container.decodeIfPresent(Bool.self, forKey: .hasThumbnail) ?? false
        shared = try container.decodeIfPresent(Bool.self, forKey: .shared) ?? false
        ownedByMe = try container.decodeIfPresent(Bool.self, forKey: .ownedByMe) ?? true
        shortcutDetails = try container.decodeIfPresent(
            DriveShortcutDetails.self,
            forKey: .shortcutDetails
        )
        capabilities = try container.decodeIfPresent(DriveCapabilities.self, forKey: .capabilities)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, mimeType, parents, trashed, driveId, version, modifiedTime, size
        case createdTime, viewedByMeTime
        case md5Checksum, sha256Checksum, headRevisionId, resourceKey, webViewLink
        case thumbnailLink, thumbnailVersion, hasThumbnail, shared, ownedByMe
        case shortcutDetails, capabilities
    }

    public var isFolder: Bool { mimeType == DriveMimeType.folder }
    public var isShortcut: Bool { mimeType == DriveMimeType.shortcut }
    /// Workspace-native: no `md5Checksum`, no `sha256Checksum`, no `headRevisionId`, and no
    /// byte stream to fetch. Detected by mime prefix rather than by an absent checksum, because
    /// an absent checksum is also what a folder and a shortcut look like.
    public var isWorkspaceNative: Bool {
        mimeType.hasPrefix(DriveMimeType.workspacePrefix) && !isFolder && !isShortcut
    }
}

public enum DriveMimeType {
    public static let folder = "application/vnd.google-apps.folder"
    public static let shortcut = "application/vnd.google-apps.shortcut"
    public static let workspacePrefix = "application/vnd.google-apps."
    public static let binary = "application/octet-stream"
}

public struct DriveShortcutDetails: Sendable, Equatable, Decodable {
    public var targetId: String?
    public var targetMimeType: String?
    public var targetResourceKey: String?

    public init(targetId: String? = nil, targetMimeType: String? = nil, targetResourceKey: String? = nil) {
        self.targetId = targetId
        self.targetMimeType = targetMimeType
        self.targetResourceKey = targetResourceKey
    }
}

/// The capability subset that feeds the emitted File Provider capabilities.
///
/// It is exactly this subset, and not Drive's full `capabilities` object, because
/// `metadataVersion` includes it (clause 5): a version that moved on a capability the product
/// never emits would invalidate metadata for no observable reason, and one that failed to move on
/// a capability it *does* emit would leave Finder showing a stale permission.
public struct DriveCapabilities: Sendable, Equatable, Decodable {
    public var canEdit: Bool
    public var canRename: Bool
    public var canDelete: Bool
    public var canAddChildren: Bool
    public var canDownload: Bool

    public init(
        canEdit: Bool = true,
        canRename: Bool = true,
        canDelete: Bool = true,
        canAddChildren: Bool = true,
        canDownload: Bool = true
    ) {
        self.canEdit = canEdit
        self.canRename = canRename
        self.canDelete = canDelete
        self.canAddChildren = canAddChildren
        self.canDownload = canDownload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        canEdit = try container.decodeIfPresent(Bool.self, forKey: .canEdit) ?? true
        canRename = try container.decodeIfPresent(Bool.self, forKey: .canRename) ?? true
        canDelete = try container.decodeIfPresent(Bool.self, forKey: .canDelete) ?? true
        canAddChildren = try container.decodeIfPresent(Bool.self, forKey: .canAddChildren) ?? true
        canDownload = try container.decodeIfPresent(Bool.self, forKey: .canDownload) ?? true
    }

    enum CodingKeys: String, CodingKey {
        case canEdit, canRename, canDelete, canAddChildren, canDownload
    }

    /// The stable serialisation that feeds `metadataVersion`. Order is fixed here so the digest
    /// is identical on every machine.
    var versionToken: String {
        [canEdit, canRename, canDelete, canAddChildren, canDownload]
            .map { $0 ? "1" : "0" }
            .joined()
    }
}

/// One shared drive. Its own change log is why it appears here at all (clause 14).
public struct DriveSharedDrive: Sendable, Equatable, Decodable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// A `changes.list` entry.
public struct DriveChange: Sendable, Equatable, Decodable {
    public var fileId: String
    /// *"Whether the file or shared drive has been removed from this list of changes, for example
    /// by deletion or loss of access."* Both have the same consequence locally, and neither is a
    /// trash: a trashed file arrives with `removed == false` and `file.trashed == true`.
    public var removed: Bool
    public var driveId: String?
    public var changeType: String?
    public var file: DriveFile?

    public init(
        fileId: String,
        removed: Bool = false,
        driveId: String? = nil,
        changeType: String? = "file",
        file: DriveFile? = nil
    ) {
        self.fileId = fileId
        self.removed = removed
        self.driveId = driveId
        self.changeType = changeType
        self.file = file
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fileId = try container.decodeIfPresent(String.self, forKey: .fileId) ?? ""
        removed = try container.decodeIfPresent(Bool.self, forKey: .removed) ?? false
        driveId = try container.decodeIfPresent(String.self, forKey: .driveId)
        changeType = try container.decodeIfPresent(String.self, forKey: .changeType)
        file = try container.decodeIfPresent(DriveFile.self, forKey: .file)
    }

    enum CodingKeys: String, CodingKey { case fileId, removed, driveId, changeType, file }
}

extension KeyedDecodingContainer {
    /// Drive serialises its `int64` fields as JSON strings. A plain `decodeIfPresent(Int64.self)`
    /// therefore throws on every real response, so both shapes are accepted and anything else is
    /// treated as absent rather than fatal — a boundary type must not fail the whole page over
    /// one unparsable scalar.
    func decodeInt64IfPresent(forKey key: Key) throws -> Int64? {
        if let value = try? decodeIfPresent(Int64.self, forKey: key) { return value }
        if let text = try? decodeIfPresent(String.self, forKey: key) { return Int64(text) }
        return nil
    }
}
