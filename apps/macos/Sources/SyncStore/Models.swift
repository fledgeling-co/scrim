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
    /// The shared drive this item lives in, or nil for My Drive. Needed to reconstruct SCR-0005
    /// clause 3's identifier `gdrive:<domainUUID>:<driveId-or-myDrive>:<fileId>` — the column has
    /// existed since SCR-0001's key correction; this is the field that reads it.
    public var driveId: String?
    public var parentId: String?
    public var name: String
    public var mimeType: String
    public var remoteModifiedAt: Date?
    public var remoteSize: Int64?
    /// Drive's own `version` field.
    public var driveVersion: Int64?
    /// Opaque content-version token; what `fetchContents` must return unchanged.
    public var contentVersion: String
    /// The other half of `NSFileProviderItemVersion`, stored for the same reason: it derives from
    /// inputs (`parents`, the Drive capability subset) the row does not otherwise keep.
    public var metadataVersion: String
    public var isTrashed: Bool
    public var isShortcut: Bool
    public var shortcutTargetId: String?
    public var isWorkspaceDoc: Bool

    /// The consolidated Drive field set (spec-SCR-0001, "Everything other specs need from this
    /// schema, in one place"). Captured here because widening a `files.list` field mask costs
    /// nothing and a field nobody requested is indistinguishable, downstream, from a feature with
    /// nothing to show.
    ///
    /// - `resourceKey`: needed to reach a link-shared file at all (SCR-0011 c18/c22).
    /// - `webViewLink`: Copy Drive Link / Open in Drive without a network call (SCR-0010 R9).
    /// - `thumbnailLink` / `thumbnailVersion` / `hasThumbnail`: Finder previews (SCR-0012 R3).
    ///   `hasThumbnail` is stored separately from a null link because Drive documents the link as
    ///   short-lived — an absent link means "expired", `hasThumbnail == false` means "no preview".
    /// - `isShared` / `isOwnedByMe`: the Sharing decoration (SCR-0009 Q1), which is
    ///   shared-*by*-me and needs both fields to distinguish it from shared-*with*-me.
    public var resourceKey: String?
    public var webViewLink: String?
    public var thumbnailLink: String?
    public var thumbnailVersion: String?
    public var hasThumbnail: Bool
    public var isShared: Bool
    public var isOwnedByMe: Bool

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
        driveId: String? = nil,
        parentId: String? = nil,
        name: String,
        mimeType: String,
        remoteModifiedAt: Date? = nil,
        remoteSize: Int64? = nil,
        driveVersion: Int64? = nil,
        contentVersion: String,
        metadataVersion: String = "",
        isTrashed: Bool = false,
        isShortcut: Bool = false,
        shortcutTargetId: String? = nil,
        isWorkspaceDoc: Bool = false,
        resourceKey: String? = nil,
        webViewLink: String? = nil,
        thumbnailLink: String? = nil,
        thumbnailVersion: String? = nil,
        hasThumbnail: Bool = false,
        isShared: Bool = false,
        isOwnedByMe: Bool = false,
        md5Checksum: String? = nil,
        sha256Checksum: String? = nil,
        isMaterialized: Bool = false,
        localBytes: Int64 = 0,
        updatedAt: Date = Date()
    ) {
        self.fileId = fileId
        self.domainId = domainId
        self.driveId = driveId
        self.parentId = parentId
        self.name = name
        self.mimeType = mimeType
        self.remoteModifiedAt = remoteModifiedAt
        self.remoteSize = remoteSize
        self.driveVersion = driveVersion
        self.contentVersion = contentVersion
        self.metadataVersion = metadataVersion
        self.isTrashed = isTrashed
        self.isShortcut = isShortcut
        self.shortcutTargetId = shortcutTargetId
        self.isWorkspaceDoc = isWorkspaceDoc
        self.resourceKey = resourceKey
        self.webViewLink = webViewLink
        self.thumbnailLink = thumbnailLink
        self.thumbnailVersion = thumbnailVersion
        self.hasThumbnail = hasThumbnail
        self.isShared = isShared
        self.isOwnedByMe = isOwnedByMe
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
        driveId = row["drive_id"]
        parentId = row["parent_id"]
        name = row["name"]
        mimeType = row["mime_type"]
        remoteModifiedAt = row["remote_modified_at"]
        remoteSize = row["remote_size"]
        driveVersion = row["drive_version"]
        contentVersion = row["content_version"]
        metadataVersion = row["metadata_version"]
        isTrashed = row["is_trashed"]
        isShortcut = row["is_shortcut"]
        shortcutTargetId = row["shortcut_target_id"]
        isWorkspaceDoc = row["is_workspace_doc"]
        resourceKey = row["resource_key"]
        webViewLink = row["web_view_link"]
        thumbnailLink = row["thumbnail_link"]
        thumbnailVersion = row["thumbnail_version"]
        hasThumbnail = row["has_thumbnail"]
        isShared = row["is_shared"]
        isOwnedByMe = row["is_owned_by_me"]
        md5Checksum = row["md5_checksum"]
        sha256Checksum = row["sha256_checksum"]
        isMaterialized = row["is_materialized"]
        localBytes = row["local_bytes"]
        updatedAt = row["updated_at"]
    }

    public func encode(to container: inout PersistenceContainer) {
        container["file_id"] = fileId
        container["domain_id"] = domainId
        container["drive_id"] = driveId
        container["parent_id"] = parentId
        container["name"] = name
        container["mime_type"] = mimeType
        container["remote_modified_at"] = remoteModifiedAt
        container["remote_size"] = remoteSize
        container["drive_version"] = driveVersion
        container["content_version"] = contentVersion
        container["metadata_version"] = metadataVersion
        container["is_trashed"] = isTrashed
        container["is_shortcut"] = isShortcut
        container["shortcut_target_id"] = shortcutTargetId
        container["is_workspace_doc"] = isWorkspaceDoc
        container["resource_key"] = resourceKey
        container["web_view_link"] = webViewLink
        container["thumbnail_link"] = thumbnailLink
        container["thumbnail_version"] = thumbnailVersion
        container["has_thumbnail"] = hasThumbnail
        container["is_shared"] = isShared
        container["is_owned_by_me"] = isOwnedByMe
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

/// What a queue row is doing to the remote, for an upload row (SCR-0007 clause 21a).
///
/// Null on a download row: a download has a direction and no operation, and inventing a
/// `download` case here would make the column look like a second spelling of `direction`.
public enum TransferOperation: String, Codable, CaseIterable, Sendable {
    case create
    case modifyContent
    case modifyMetadata
    case trash
    case untrash
    case delete

    /// The operations that move file bytes. The rest are one small `PATCH` or one `DELETE`, which
    /// is why a rename never opens an upload session (SCR-0007 R4).
    public var movesContent: Bool {
        self == .create || self == .modifyContent
    }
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
    /// The File Provider item identifier this row belongs to, and **the replay key** for an
    /// upload (SCR-0007 clause 21a).
    ///
    /// A `createItem` has no Drive `fileId` of its own until the create returns, so the partial
    /// unique index on `(file_id, direction, requested_version)` cannot by itself stop a duplicate
    /// in-flight create; the template identifier is "guaranteed to stay the same for a given item
    /// in case the creation is replayed after a crash" (`NSFileProviderReplicatedExtension.h`),
    /// which is what makes it usable as one.
    ///
    /// Empty on a row that has no File Provider identity — the synthetic `Transfer` SCR-0008's
    /// menu bar builds to look up a failure reason, and any download row predating this column.
    /// Upload rows are committed through `TransferJournal`, which refuses an empty one, and the
    /// claim-by-identifier read never matches the empty string.
    public var itemIdentifier: String
    public var direction: TransferDirection
    /// Null on a download row; set on every upload row.
    public var operation: TransferOperation?
    public var requestedVersion: String
    public var bytesTransferred: Int64
    public var totalBytes: Int64?
    /// The bytes Drive has **confirmed** it holds, and the only offset a resume may start from.
    ///
    /// Kept distinct from `bytesTransferred` on purpose: that one is a progress figure and may
    /// count bytes we believe we wrote, while this one advances only from a server-reported
    /// `Range` header. A resume that trusted the optimistic figure would silently skip bytes the
    /// server never received, and Drive would answer `200` over a corrupt file.
    public var confirmedOffset: Int64
    /// Our own copy of the bytes to send. The system unlinks the URL it passes in `contents` once
    /// the completion handler is called, so a transfer that outlives the callback has to have
    /// cloned first — without this column a killed upload cannot resume.
    public var clonePath: String?
    /// The Drive id minted up front by `files.generateIds` and sent as `id` on `files.create`
    /// (SCR-0007 clause 12). A replayed create re-sends it and Drive answers `409 Conflict`, so
    /// there is never a second file to go looking for.
    public var idempotencyKey: String?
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
    /// When this row reached `completed`. What the midnight prune sorts on; null everywhere else.
    public var completedAt: Date?
    /// The raw Drive rejection, kept unclassified. SCR-0018 owns turning a status and a `reason`
    /// into a user-facing class; this row records what arrived so a failure class nobody has seen
    /// yet — the 750 GB/day cap, which no published Drive error describes — can be classified from
    /// a real capture rather than from a guess (SCR-0007 R20).
    public var failureStatus: Int?
    public var failureReason: String?
    public var failureBody: String?

    public init(
        id: Int64? = nil,
        domainId: String,
        fileId: String,
        itemIdentifier: String = "",
        direction: TransferDirection,
        operation: TransferOperation? = nil,
        requestedVersion: String,
        bytesTransferred: Int64 = 0,
        totalBytes: Int64? = nil,
        confirmedOffset: Int64 = 0,
        clonePath: String? = nil,
        idempotencyKey: String? = nil,
        sessionUri: String? = nil,
        sessionUriExpiresAt: Date? = nil,
        attemptCount: Int = 0,
        nextAttemptAt: Date? = nil,
        state: TransferState = .pending,
        leaseOwner: String? = nil,
        leaseHeartbeatAt: Date? = nil,
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        failureStatus: Int? = nil,
        failureReason: String? = nil,
        failureBody: String? = nil
    ) {
        self.id = id
        self.domainId = domainId
        self.fileId = fileId
        self.itemIdentifier = itemIdentifier
        self.direction = direction
        self.operation = operation
        self.requestedVersion = requestedVersion
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
        self.confirmedOffset = confirmedOffset
        self.clonePath = clonePath
        self.idempotencyKey = idempotencyKey
        self.sessionUri = sessionUri
        self.sessionUriExpiresAt = sessionUriExpiresAt
        self.attemptCount = attemptCount
        self.nextAttemptAt = nextAttemptAt
        self.state = state
        self.leaseOwner = leaseOwner
        self.leaseHeartbeatAt = leaseHeartbeatAt
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.failureStatus = failureStatus
        self.failureReason = failureReason
        self.failureBody = failureBody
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
///
/// SCR-0019 R11 added the fill columns. They are on this row rather than in a queue table beside it
/// because two representations of one fact can disagree, and disagreement here means either a
/// pinned file that never downloads or a "Complete" that isn't. Resume is then a query over the
/// non-terminal rows and nothing else.
///
/// The key is composite — `(domain_id, pin_root_id, file_id)` — and overlapping pins are
/// independent: an item covered by two roots holds two rows and leaves the pin set only when both
/// are cleared (R9). Folding a child pin into a covering ancestor would lose the user's separate
/// choice the moment the ancestor was unpinned.
public struct PinMembership: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "pin_membership"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var pinRootId: String
    public var fileId: String
    public var domainId: String
    /// R11 — where this member got to. Defaulted rather than optional: a member with no state is
    /// not representable, and `pendingEnumeration` is what a brand-new row means.
    public var state: PinMembershipState
    /// The item's known byte size, where one is known. **Nil is not zero**: an unknown size that
    /// summed as zero would make a pre-flight floor read as a total (R24).
    public var byteSize: Int64?
    /// When `state` last moved. Nil on a row that predates v6 or has never transitioned.
    public var stateChangedAt: Date?

    public init(
        pinRootId: String,
        fileId: String,
        domainId: String,
        state: PinMembershipState = .pendingEnumeration,
        byteSize: Int64? = nil,
        stateChangedAt: Date? = nil
    ) {
        self.pinRootId = pinRootId
        self.fileId = fileId
        self.domainId = domainId
        self.state = state
        self.byteSize = byteSize
        self.stateChangedAt = stateChangedAt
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
    /// SCR-0017 clause 20 — one of the two files was **permanently deleted** from Drive, so the
    /// record has nothing left to describe and closes with no user action and no error.
    ///
    /// This is not the discard-a-side case the comment above forbids, and that comment stands:
    /// nothing here chose a winner, the user deleted a file in Drive and the record followed. A
    /// **trash** is not a deletion for this purpose — SCR-0005 clause 16 reports a trash as a
    /// re-parent through `didUpdate(_:)` and only a permanent removal through
    /// `didDeleteItems(withIdentifiers:)` — so a trashed side leaves the record open and marked.
    case closedByDeletion
}

/// Which of a conflict record's two files a call means.
///
/// Named rather than boolean because the column names read backwards: `local*` is the **conflict
/// copy** (this Mac's bytes, now a second file in Drive) and `remote*` is the **original**
/// identifier. Both files are visible locally, so `isLocal: true` at a call site would be read
/// wrongly by almost everyone.
public enum ConflictSide: String, CaseIterable, Sendable {
    /// The conflict copy — the `local_*` columns.
    case conflictCopy
    /// The original identifier the user was already working with — the `remote_*` columns.
    case original

    var trashedColumn: String {
        switch self {
        case .conflictCopy: return "is_local_trashed"
        case .original: return "is_remote_trashed"
        }
    }
}

/// SCR-0017 clause 14 — what opened the record.
public enum ConflictCause: String, Codable, CaseIterable, Sendable {
    /// Clauses 1–3: the remote content identity moved and the checksums differ.
    case contentDivergence
    /// Clause 4: a remote change was observed while our own upload was still in flight. The
    /// in-flight transfer is cancelled before the conflict copy is uploaded.
    case uploadRace
}

/// SCR-0017 clause 17a — how far the `Keep mine` rename sequence got.
///
/// Journalled **before the first rename**, so a crash mid-swap leaves a describable state rather
/// than two files whose names nobody can account for. `nil` means no swap has been attempted.
public enum ConflictSwapStep: String, Codable, CaseIterable, Sendable {
    /// The journal row exists; no rename has been sent.
    case planned
    /// The conflict copy now carries the temporary name.
    case copyRenamedToTemporary
    /// The server's file now carries the conflict name. **The original name is vacant here, by
    /// design** — that window is what the temporary name buys.
    case serverRenamedToConflictName
    /// The temporary now carries the original name. The swap is complete.
    case temporaryRenamedToOriginal
}

public struct Conflict: Codable, FetchableRecord, MutablePersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "conflicts"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var id: Int64?
    public var domainId: String
    /// **The naming trap worth reading twice.** `local*` is the side holding *this Mac's* bytes —
    /// the **conflict copy** — and `remote*` is the **original** identifier holding Drive's bytes.
    /// Both files are visible locally, so the natural reading of `localDisplayName` is the wrong
    /// one. SCR-0017 clause 15 badges the *original*, which is `remoteFileId`.
    public var localFileId: String
    public var localDisplayName: String
    public var remoteFileId: String
    public var remoteDisplayName: String
    public var discoveredAt: Date
    public var resolution: ConflictResolution
    /// SCR-0017 clause 14 — the parent both files sit in. A conflict copy is created in the same
    /// parent as the original, so one column serves both.
    public var parentFileId: String
    /// The host machine whose bytes became the conflict copy (A3).
    public var machineName: String
    /// The two modification times at detection, for the menu bar's "Edited on this Mac at … and in
    /// Drive at …" row.
    public var localModifiedAt: Date?
    public var remoteModifiedAt: Date?
    public var cause: ConflictCause
    public var closedAt: Date?
    public var swapStep: ConflictSwapStep?
    /// Clause 20a — stamped when the host first renders a closed row, so a closure that happened
    /// while the host was not running is still seen once. A needs-attention state that vanishes
    /// without the user acting is indistinguishable from a bug.
    public var closureAcknowledgedAt: Date?
    /// Clause 20's other half. A trashed file is still restorable, so trashing marks the record
    /// rather than closing it.
    public var isLocalTrashed: Bool
    public var isRemoteTrashed: Bool

    public init(
        id: Int64? = nil,
        domainId: String,
        localFileId: String,
        localDisplayName: String,
        remoteFileId: String,
        remoteDisplayName: String,
        discoveredAt: Date = Date(),
        resolution: ConflictResolution = .unresolved,
        parentFileId: String = "",
        machineName: String = "",
        localModifiedAt: Date? = nil,
        remoteModifiedAt: Date? = nil,
        cause: ConflictCause = .contentDivergence,
        closedAt: Date? = nil,
        swapStep: ConflictSwapStep? = nil,
        closureAcknowledgedAt: Date? = nil,
        isLocalTrashed: Bool = false,
        isRemoteTrashed: Bool = false
    ) {
        self.id = id
        self.domainId = domainId
        self.localFileId = localFileId
        self.localDisplayName = localDisplayName
        self.remoteFileId = remoteFileId
        self.remoteDisplayName = remoteDisplayName
        self.discoveredAt = discoveredAt
        self.resolution = resolution
        self.parentFileId = parentFileId
        self.machineName = machineName
        self.localModifiedAt = localModifiedAt
        self.remoteModifiedAt = remoteModifiedAt
        self.cause = cause
        self.closedAt = closedAt
        self.swapStep = swapStep
        self.closureAcknowledgedAt = closureAcknowledgedAt
        self.isLocalTrashed = isLocalTrashed
        self.isRemoteTrashed = isRemoteTrashed
    }

    /// Open means "still describes two live files". `unresolved` and `bothPresented` are both open;
    /// the two closed states are the user acting and clause 20's deletion.
    public var isOpen: Bool {
        resolution == .unresolved || resolution == .bothPresented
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
    /// The user's **Google** storage is exhausted (SCR-0018 clause 3). Distinct from `diskFull`,
    /// which is this Mac: the two have opposite fixes, and sending a user with a full Drive to
    /// local disk cleanup wastes their time entirely (`state-drive-full.html`).
    case driveQuotaExceeded
    case remoteRejected
    case transferFailed
    case storeCorrupted
    case unknown

    public var isFault: Bool {
        switch self {
        case .rateLimited, .automaticallyEvicted, .offline, .quotaPaused:
            return false
        case .authenticationFailed, .diskFull, .driveQuotaExceeded, .remoteRejected,
            .transferFailed, .storeCorrupted, .unknown:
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
    /// When the extension will next try (SCR-0005 clause 24). Set for a backing-off
    /// `rateLimited` row so a surface can say "resuming in …" instead of reporting a fault;
    /// null for everything else.
    public var nextAttemptAt: Date?
    public var occurrenceCount: Int

    public init(
        id: Int64? = nil,
        domainId: String,
        errorClass: ErrorClass,
        fileId: String? = nil,
        message: String,
        firstSeenAt: Date = Date(),
        lastSeenAt: Date = Date(),
        nextAttemptAt: Date? = nil,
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
        self.nextAttemptAt = nextAttemptAt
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
    /// SCR-0017 clause 17 — resolve an open conflict by swapping the two Drive names.
    ///
    /// A command rather than a host-side write, and not for convenience: `HostStoring` vends
    /// `enqueue(_:)` and **no sync-state write at all** (R4, AC9), and `ExtensionStoring` is the
    /// sole writer of conflict rows. So the menu bar cannot resolve a conflict itself even in
    /// principle — it records the intent and the extension performs the renames. Payload carries
    /// the conflict row id.
    case keepMine
    /// SCR-0017 clause 17 — close the record, change no names. Same routing, same reason.
    case keepTheirs
    /// SCR-0016 clause 10 — the menu-bar storage panel's "Free up space…".
    ///
    /// The Finder action reaches the engine directly, because `performAction` already runs *in*
    /// the extension. The menu bar cannot: SCR-0008 routes every host-issued intent through
    /// `HostStoring.enqueue`, and SCR-0010 clause 21 records that the host has no other channel
    /// into the extension. So the two entry points meet at the engine rather than at the queue,
    /// and this row is how the second one gets there.
    case freeUpSpace
}

/// SCR-0020 R7 — one pending command row with its name left as text.
///
/// `Command` decodes `name` into `CommandName` and throws on anything it does not know, which is
/// right for a caller that is about to execute one and wrong for a drain that has to decide what
/// to do with a row it cannot execute. Both processes write this table and a newer build's row
/// must survive an older build's drain, so the drain reads this shape and leaves an unrecognised
/// name exactly where it found it.
public struct RawCommand: Equatable, Sendable {
    public let id: Int64
    public let domainId: String
    public let name: String
    public let payload: String

    public init(id: Int64, domainId: String, name: String, payload: String) {
        self.id = id
        self.domainId = domainId
        self.name = name
        self.payload = payload
    }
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

/// SCR-0007 R23 — one extended attribute or Finder tag blob, keyed by Drive `fileId`.
///
/// Local rather than Drive `appProperties`: the cross-device alternative costs a Drive write on
/// every tag change, and Scrim is a single-device client at first release. **No xattr is ever
/// synthesised into Drive's own file-metadata fields** — a tag is a local fact about a file, not a
/// claim about what is on the server.
public struct ItemAttribute: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "item_attributes"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    /// Finder tags arrive as one opaque blob rather than as an xattr, so they get a reserved key
    /// that no xattr name can collide with — an xattr key is stored under `xattr:`.
    public static let tagDataKey = "scrim:tagData"
    public static let extendedAttributePrefix = "xattr:"

    public var domainId: String
    public var fileId: String
    public var attributeKey: String
    public var attributeValue: Data
    public var updatedAt: Date

    public init(
        domainId: String,
        fileId: String,
        attributeKey: String,
        attributeValue: Data,
        updatedAt: Date = Date()
    ) {
        self.domainId = domainId
        self.fileId = fileId
        self.attributeKey = attributeKey
        self.attributeValue = attributeValue
        self.updatedAt = updatedAt
    }
}
