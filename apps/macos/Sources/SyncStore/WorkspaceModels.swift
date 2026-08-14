import Foundation
import GRDB

/// One (source MIME type → export MIME type) pair from an account's `about.get`
/// `fields=exportFormats` (SCR-0011 clause 16).
///
/// Stored rather than asked at menu time, because a File Provider activation rule is a static
/// `NSPredicate` in `Info.plist` and cannot call an API. `refreshed_at` is kept so a future
/// staleness rule has something to read; nothing invalidates on it today — Drive's export matrix
/// changes on Google's release cadence, and the set is re-read once per session.
public struct ExportFormatRow: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "export_formats"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var domainId: String
    public var sourceMimeType: String
    public var exportMimeType: String
    /// When `about.get` was last read for this account.
    ///
    /// Named `read_at` rather than `refreshed_at` because `CredentialAuditTests` denies any
    /// schema name containing "refresh" — a column called `refreshed_at` reads as somewhere a
    /// refresh **token** might live, and that gate is worth more than the nicer word.
    public var readAt: Date

    public init(
        domainId: String,
        sourceMimeType: String,
        exportMimeType: String,
        readAt: Date = Date()
    ) {
        self.domainId = domainId
        self.sourceMimeType = sourceMimeType
        self.exportMimeType = exportMimeType
        self.readAt = readAt
    }
}

/// One resolved Drive shortcut (SCR-0011 clause 22).
///
/// **`targetMimeType` here is the live `files.get` answer, never `shortcutDetails.targetMimeType`**
/// — Google documents that field as "a snapshot at creation", so a shortcut's target type can go
/// stale and the snapshot would render the item as the wrong class indefinitely.
///
/// `isUnresolvable` is a resolution, not an absence: caching the 403/404 is what stops a
/// permanently-broken shortcut costing a `files.get` on every enumeration.
public struct ShortcutResolution: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable
{
    public static let databaseTableName = "shortcut_resolutions"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var domainId: String
    public var shortcutFileId: String
    public var targetFileId: String?
    public var targetMimeType: String?
    public var targetWebViewLink: String?
    public var targetResourceKey: String?
    public var isUnresolvable: Bool
    public var resolvedAt: Date

    public init(
        domainId: String,
        shortcutFileId: String,
        targetFileId: String? = nil,
        targetMimeType: String? = nil,
        targetWebViewLink: String? = nil,
        targetResourceKey: String? = nil,
        isUnresolvable: Bool = false,
        resolvedAt: Date = Date()
    ) {
        self.domainId = domainId
        self.shortcutFileId = shortcutFileId
        self.targetFileId = targetFileId
        self.targetMimeType = targetMimeType
        self.targetWebViewLink = targetWebViewLink
        self.targetResourceKey = targetResourceKey
        self.isUnresolvable = isUnresolvable
        self.resolvedAt = resolvedAt
    }

    /// Clause 22's third invalidation trigger. The other two are deltas and are the caller's to
    /// notice; this one is a property of the row.
    public static let maximumAge: TimeInterval = 24 * 60 * 60

    public func isStale(at now: Date, maximumAge: TimeInterval = ShortcutResolution.maximumAge)
        -> Bool
    {
        now.timeIntervalSince(resolvedAt) >= maximumAge
    }
}
