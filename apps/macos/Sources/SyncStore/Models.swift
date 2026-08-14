import Foundation
import GRDB

/// Item metadata, keyed by the Drive `fileId` — the stable identity, never a path
/// (`SYNTHESIS.md`).
public struct Item: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "items"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var fileId: String
    public var domainId: String
    public var parentId: String?
    public var name: String
    public var mimeType: String
    public var remoteModifiedAt: Date?
    public var remoteSize: Int64?
    /// Drive's own `version` field.
    public var driveVersion: Int64?
    /// Opaque content-version token; what `fetchContents` must return unchanged.
    public var contentVersion: String
    public var isTrashed: Bool
    public var isShortcut: Bool
    public var shortcutTargetId: String?
    public var isWorkspaceDoc: Bool

    /// Null for every Workspace-native document. Docs Editors files carry no `md5Checksum`
    /// ("only applicable to files with binary content"), no `sha256Checksum` (excluded for
    /// "Docs Editors or shortcut files") and no `headRevisionId` — Drive v3 `files` reference via
    /// `claude-local.md` §2.4. A null checksum is never a corruption signal (R6).
    public var md5Checksum: String?
    public var sha256Checksum: String?

    /// CACHE of state macOS is authoritative about. The system can evict without telling us, so
    /// these drift and must be reconciled, never trusted as truth (R5, spec risk 7).
    public var isMaterialized: Bool
    public var localBytes: Int64

    public var updatedAt: Date

    public init(
        fileId: String,
        domainId: String,
        parentId: String? = nil,
        name: String,
        mimeType: String,
        remoteModifiedAt: Date? = nil,
        remoteSize: Int64? = nil,
        driveVersion: Int64? = nil,
        contentVersion: String,
        isTrashed: Bool = false,
        isShortcut: Bool = false,
        shortcutTargetId: String? = nil,
        isWorkspaceDoc: Bool = false,
        md5Checksum: String? = nil,
        sha256Checksum: String? = nil,
        isMaterialized: Bool = false,
        localBytes: Int64 = 0,
        updatedAt: Date = Date()
    ) {
        self.fileId = fileId
        self.domainId = domainId
        self.parentId = parentId
        self.name = name
        self.mimeType = mimeType
        self.remoteModifiedAt = remoteModifiedAt
        self.remoteSize = remoteSize
        self.driveVersion = driveVersion
        self.contentVersion = contentVersion
        self.isTrashed = isTrashed
        self.isShortcut = isShortcut
        self.shortcutTargetId = shortcutTargetId
        self.isWorkspaceDoc = isWorkspaceDoc
        self.md5Checksum = md5Checksum
        self.sha256Checksum = sha256Checksum
        self.isMaterialized = isMaterialized
        self.localBytes = localBytes
        self.updatedAt = updatedAt
    }
}

extension Item {
    /// Explicit row mapping rather than the Codable-derived one.
    ///
    /// This is the only record type read 1,000 rows at a time against a 100,000-item domain, and
    /// Codable decoding is where that read's time goes: measured on the reference machine, a
    /// 1,000-row page costs 2.7 ms to query and 44 ms to decode through Codable with
    /// `convertFromSnakeCase`. AC8's 50 ms budget is a decoding budget, not a query one. The
    /// `Codable` conformance stays for callers that want it; GRDB uses these instead.
    public init(row: Row) {
        fileId = row["file_id"]
        domainId = row["domain_id"]
        parentId = row["parent_id"]
        name = row["name"]
        mimeType = row["mime_type"]
        remoteModifiedAt = row["remote_modified_at"]
        remoteSize = row["remote_size"]
        driveVersion = row["drive_version"]
        contentVersion = row["content_version"]
        isTrashed = row["is_trashed"]
        isShortcut = row["is_shortcut"]
        shortcutTargetId = row["shortcut_target_id"]
        isWorkspaceDoc = row["is_workspace_doc"]
        md5Checksum = row["md5_checksum"]
        sha256Checksum = row["sha256_checksum"]
        isMaterialized = row["is_materialized"]
        localBytes = row["local_bytes"]
        updatedAt = row["updated_at"]
    }

    public func encode(to container: inout PersistenceContainer) {
        container["file_id"] = fileId
        container["domain_id"] = domainId
        container["parent_id"] = parentId
        container["name"] = name
        container["mime_type"] = mimeType
        container["remote_modified_at"] = remoteModifiedAt
        container["remote_size"] = remoteSize
        container["drive_version"] = driveVersion
        container["content_version"] = contentVersion
        container["is_trashed"] = isTrashed
        container["is_shortcut"] = isShortcut
        container["shortcut_target_id"] = shortcutTargetId
        container["is_workspace_doc"] = isWorkspaceDoc
        container["md5_checksum"] = md5Checksum
        container["sha256_checksum"] = sha256Checksum
        container["is_materialized"] = isMaterialized
        container["local_bytes"] = localBytes
        container["updated_at"] = updatedAt
    }
}

/// One row per (domain, enumerator scope): the serialised Drive `startPageToken` used as the
/// File Provider sync anchor (`claude-local.md` §1.4).
///
/// The column is named `anchor_cursor` rather than `page_token` on purpose: AC6(b) forbids any
/// schema name matching a credential vocabulary that includes `token`, and this value is a
/// pagination cursor, not credential material. Keeping the denylist absolute is worth the rename.
public struct SyncAnchor: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "sync_anchors"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var domainId: String
    public var scope: String
    public var anchorCursor: String
    public var obtainedAt: Date
    /// An expired anchor is marked, never deleted, so the "does a startPageToken expire?" open
    /// question can be answered without a migration (R7).
    public var isValid: Bool

    public init(
        domainId: String,
        scope: String,
        anchorCursor: String,
        obtainedAt: Date = Date(),
        isValid: Bool = true
    ) {
        self.domainId = domainId
        self.scope = scope
        self.anchorCursor = anchorCursor
        self.obtainedAt = obtainedAt
        self.isValid = isValid
    }
}

public enum TransferDirection: String, Codable, CaseIterable, Sendable {
    case upload
    case download
}

public enum TransferState: String, Codable, CaseIterable, Sendable {
    case pending
    case inFlight
    case completed
    case failed
    case cancelled

    public static let nonTerminal: [TransferState] = [.pending, .inFlight]
    public var isTerminal: Bool { !TransferState.nonTerminal.contains(self) }
}

/// A durable bounded work queue row (R8).
public struct Transfer: Codable, FetchableRecord, MutablePersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "transfers"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var id: Int64?
    public var domainId: String
    public var fileId: String
    public var direction: TransferDirection
    public var requestedVersion: String
    public var bytesTransferred: Int64
    public var totalBytes: Int64?
    /// Drive resumable-upload session URI.
    public var sessionUri: String?
    /// A Drive resumable-upload session URI expires after about a week (`SYNTHESIS.md`,
    /// "Drive economics"), which is why the expiry is durable rather than derived.
    public var sessionUriExpiresAt: Date?
    public var attemptCount: Int
    public var nextAttemptAt: Date?
    public var state: TransferState
    public var leaseOwner: String?
    public var leaseHeartbeatAt: Date?
    public var createdAt: Date

    public init(
        id: Int64? = nil,
        domainId: String,
        fileId: String,
        direction: TransferDirection,
        requestedVersion: String,
        bytesTransferred: Int64 = 0,
        totalBytes: Int64? = nil,
        sessionUri: String? = nil,
        sessionUriExpiresAt: Date? = nil,
        attemptCount: Int = 0,
        nextAttemptAt: Date? = nil,
        state: TransferState = .pending,
        leaseOwner: String? = nil,
        leaseHeartbeatAt: Date? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.domainId = domainId
        self.fileId = fileId
        self.direction = direction
        self.requestedVersion = requestedVersion
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
        self.sessionUri = sessionUri
        self.sessionUriExpiresAt = sessionUriExpiresAt
        self.attemptCount = attemptCount
        self.nextAttemptAt = nextAttemptAt
        self.state = state
        self.leaseOwner = leaseOwner
        self.leaseHeartbeatAt = leaseHeartbeatAt
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// A pin root: the durable record of a commitment that must survive reboot (R10, `DESIGN.md`).
public struct Pin: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "pins"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var fileId: String
    public var domainId: String
    public var accountId: String
    public var pinnedAt: Date

    public init(fileId: String, domainId: String, accountId: String, pinnedAt: Date = Date()) {
        self.fileId = fileId
        self.domainId = domainId
        self.accountId = accountId
        self.pinnedAt = pinnedAt
    }
}

/// Attributes a descendant to the pin root that put it there (R10). A pin root is a member of
/// itself so occupancy counts it.
public struct PinMembership: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "pin_membership"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var pinRootId: String
    public var fileId: String
    public var domainId: String

    public init(pinRootId: String, fileId: String, domainId: String) {
        self.pinRootId = pinRootId
        self.fileId = fileId
        self.domainId = domainId
    }
}

/// Conflict resolution state.
///
/// There is deliberately no case for "resolved by discarding a side" (R11): both versions
/// survive and the user deletes one (`DESIGN.md`). Adding one here would make the product's
/// promise unrepresentable in its own store.
public enum ConflictResolution: String, Codable, CaseIterable, Sendable {
    /// Discovered, nothing presented yet.
    case unresolved
    /// Both sides exist side by side in the tree; the user has not acted.
    case bothPresented
    /// The user acted on one of the surviving sides.
    case userResolved
}

public struct Conflict: Codable, FetchableRecord, MutablePersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "conflicts"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var id: Int64?
    public var domainId: String
    public var localFileId: String
    public var localDisplayName: String
    public var remoteFileId: String
    public var remoteDisplayName: String
    public var discoveredAt: Date
    public var resolution: ConflictResolution

    public init(
        id: Int64? = nil,
        domainId: String,
        localFileId: String,
        localDisplayName: String,
        remoteFileId: String,
        remoteDisplayName: String,
        discoveredAt: Date = Date(),
        resolution: ConflictResolution = .unresolved
    ) {
        self.id = id
        self.domainId = domainId
        self.localFileId = localFileId
        self.localDisplayName = localDisplayName
        self.remoteFileId = remoteFileId
        self.remoteDisplayName = remoteDisplayName
        self.discoveredAt = discoveredAt
        self.resolution = resolution
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// Machine-readable error classification (R12).
///
/// Three of the four failure classes — rate limiting, automatic eviction, offline — are normal
/// operation, and presenting them as errors generates support load for a system working correctly
/// (`DESIGN.md`, Writing). `isFault` is what a UI branches on.
public enum ErrorClass: String, Codable, CaseIterable, Sendable {
    // Non-faults: the system working as designed.
    case rateLimited
    case automaticallyEvicted
    case offline
    case quotaPaused

    // Faults: something is actually wrong.
    case authenticationFailed
    case diskFull
    case remoteRejected
    case transferFailed
    case storeCorrupted
    case unknown

    public var isFault: Bool {
        switch self {
        case .rateLimited, .automaticallyEvicted, .offline, .quotaPaused:
            return false
        case .authenticationFailed, .diskFull, .remoteRejected, .transferFailed,
            .storeCorrupted, .unknown:
            return true
        }
    }
}

public struct ErrorRecord: Codable, FetchableRecord, MutablePersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "errors"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var id: Int64?
    public var domainId: String
    public var errorClass: ErrorClass
    /// Denormalised from `errorClass` so a SQL-only consumer can filter faults without knowing
    /// the enum. Written by the store, never by a caller.
    public var isFault: Bool
    public var fileId: String?
    public var message: String
    public var firstSeenAt: Date
    public var lastSeenAt: Date
    public var occurrenceCount: Int

    public init(
        id: Int64? = nil,
        domainId: String,
        errorClass: ErrorClass,
        fileId: String? = nil,
        message: String,
        firstSeenAt: Date = Date(),
        lastSeenAt: Date = Date(),
        occurrenceCount: Int = 1
    ) {
        self.id = id
        self.domainId = domainId
        self.errorClass = errorClass
        self.isFault = errorClass.isFault
        self.fileId = fileId
        self.message = message
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.occurrenceCount = occurrenceCount
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// The names this store can represent. Semantics belong to the features that execute them
/// (SCR-0008, SCR-0015); this spec owns only the table and its transitions (R13).
public enum CommandName: String, Codable, CaseIterable, Sendable {
    /// Stale: SCR-0008's out-of-family review (Finding 1) moved pause and resume onto
    /// `NSFileProviderManager.disconnect(reason:options:)` / `reconnect()`, which are host → system
    /// and need no running extension. No feature may enqueue these two; SCR-0001's own next edit
    /// removes them.
    case pauseDomain
    case resumeDomain
    case pinRoot
    case unpinRoot
    case retryTransfer
    /// SCR-0008 clause 11 / AC5a. Per-row cancel is a queue mutation plus `Progress.cancel()` for
    /// an in-flight item; there is no framework call to cancel an arbitrary queued transfer.
    case cancelTransfer
}

public enum CommandState: String, Codable, CaseIterable, Sendable {
    case pending
    case acknowledged
    case failed
}

/// The host's durable-intent queue (R13). Commands are records of intent, not RPC — one enqueued
/// while the extension is not running is executed when it next runs.
public struct Command: Codable, FetchableRecord, MutablePersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "commands"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var id: Int64?
    public var domainId: String
    public var name: CommandName
    /// JSON. Never credential material (R16).
    public var payload: String
    public var enqueuedAt: Date
    public var state: CommandState
    public var acknowledgedAt: Date?
    public var acknowledgement: String?

    public init(
        id: Int64? = nil,
        domainId: String,
        name: CommandName,
        payload: String = "{}",
        enqueuedAt: Date = Date(),
        state: CommandState = .pending,
        acknowledgedAt: Date? = nil,
        acknowledgement: String? = nil
    ) {
        self.id = id
        self.domainId = domainId
        self.name = name
        self.payload = payload
        self.enqueuedAt = enqueuedAt
        self.state = state
        self.acknowledgedAt = acknowledgedAt
        self.acknowledgement = acknowledgement
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// One pin root with what it occupies (R17, AC7).
public struct PinOccupancy: Codable, FetchableRecord, Equatable, Sendable {
    public var pinRootId: String
    public var domainId: String
    public var itemCount: Int
    /// Members that are materialized right now — the *counted* numerator behind SCR-0008 clause
    /// 17's "items done over items known". Download does not recurse, so `itemCount` grows as
    /// enumeration proceeds and the denominator is allowed to move; neither figure is predicted.
    public var residentCount: Int
    /// Summed `local_bytes` over resident (materialized) members only. This reads a cache macOS
    /// owns; it is a best-effort figure, not an authoritative disk measurement.
    public var residentBytes: Int64
}
