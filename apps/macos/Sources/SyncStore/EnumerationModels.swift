import Foundation
import GRDB

// The rows SCR-0005 needs and SCR-0001's original table list did not carry. They live in this
// file rather than `Models.swift` so the enumeration additions are legible as one change; the
// schema that creates them is still `Migrations.registerV1`, because nothing has shipped and a
// v2 migration for tables no released build has seen would be ceremony.

/// Why an item is in the working set (SCR-0005 clause 20).
///
/// **The vocabulary is complete from the start and the removal rule is "remove when no reason
/// remains".** SCR-0005 writes and clears exactly one reason — `materialized` — because it is the
/// only one it can produce. The others belong to features that ship later, and a schema that
/// could not represent them would force those features into a migration, or worse, into
/// "remove when not materialized", which would evict a pinned item the moment macOS evicted its
/// bytes.
///
/// No feature in this release writes `favorite` or `recent`; they are here because
/// `openai-gpt56.md` §1.4 lists them among the reasons the working set exists and because adding
/// a case later is a schema change with a `CHECK` constraint behind it.
public enum WorkingSetReason: String, Codable, CaseIterable, Sendable {
    /// The system holds local bytes for this item, so a remote update must reach it. SCR-0005.
    case materialized
    /// The user asked for it offline. SCR-0015 / SCR-0019.
    case pinned
    /// SCR-0007 — a local change is queued for upload and must not fall out of sync range.
    case pendingUpload = "pending_upload"
    /// SCR-0017 — both sides of a conflict stay reachable until the user resolves it.
    case conflict
    case favorite
    case recent
    /// SCR-0009 — the item carries durable, user-actionable failure and must be redrawable.
    ///
    /// Added by SCR-0009 rather than reserved by SCR-0005, and it is the case that proves the
    /// vocabulary was worth designing as extensible. Every input to a Finder decoration is local —
    /// a pin, an `ENOSPC`, a Drive-quota rejection — so none of them moves a Drive field, none
    /// fires `changes.list`, and neither version component may move to carry one. The only channel
    /// left is the working set: *"only call this method with
    /// `NSFileProviderWorkingSetContainerItemIdentifier`. Other container identifiers are ignored"*
    /// (`NSFileProviderManager.h`). An item badged needs-attention that is neither pinned,
    /// uploading nor conflicted therefore has **no other reason to be a member**, and its badge
    /// would be correct and invisible.
    case attention
}

/// One reason one item is in one domain's working set. Membership is the disjunction of these
/// rows: the item is in the set while at least one survives.
public struct WorkingSetMembership: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "working_set_membership"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var domainId: String
    public var fileId: String
    public var reason: WorkingSetReason
    public var addedAt: Date

    public init(domainId: String, fileId: String, reason: WorkingSetReason, addedAt: Date = Date()) {
        self.domainId = domainId
        self.fileId = fileId
        self.reason = reason
        self.addedAt = addedAt
    }
}

/// User-owned sync settings (SCR-0005 clause 22). One row per domain.
public struct SyncSettings: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "sync_settings"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    /// The intervals `design/mocks/html/settings-sync.html` offers, in seconds. A value outside
    /// this set is not rejected — the store is not the place to police a product decision — but
    /// this is the list a surface renders and `defaultPollIntervalSeconds` is what an unset
    /// domain gets.
    public static let offeredPollIntervalsSeconds: [Int] = [15, 30, 120, 600]
    public static let defaultPollIntervalSeconds = 30

    public var domainId: String
    public var pollIntervalSeconds: Int
    public var updatedAt: Date

    public init(
        domainId: String,
        pollIntervalSeconds: Int = SyncSettings.defaultPollIntervalSeconds,
        updatedAt: Date = Date()
    ) {
        self.domainId = domainId
        self.pollIntervalSeconds = pollIntervalSeconds
        self.updatedAt = updatedAt
    }
}

/// The per-domain scalars enumeration publishes: the anchor generation (clause 18), the first-sync
/// counts (clauses 26/27) and the page size actually used (clause 9).
public struct SyncStatus: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "sync_status"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var domainId: String
    /// Monotonic. Advanced once per committed delta batch; the value the sync anchor encodes.
    public var anchorGeneration: Int64
    /// The oldest generation `change_journal` can still answer for.
    public var oldestRetainedGeneration: Int64
    /// Metadata records enumerated so far (clause 26). Not bytes: this feature downloads no
    /// file content, and the first-sync surface says so.
    public var enumeratedCount: Int64
    public var containersKnown: Int64
    public var containersEnumerated: Int64
    /// Derived, never returned by Drive (A6): `enumeratedCount ÷ (containersEnumerated ÷
    /// containersKnown)`. Null until at least one container has been enumerated.
    public var estimatedTotal: Int64?
    public var totalIsEstimate: Bool
    public var lastPageSize: Int?
    public var updatedAt: Date

    public init(
        domainId: String,
        anchorGeneration: Int64 = 0,
        oldestRetainedGeneration: Int64 = 0,
        enumeratedCount: Int64 = 0,
        containersKnown: Int64 = 0,
        containersEnumerated: Int64 = 0,
        estimatedTotal: Int64? = nil,
        totalIsEstimate: Bool = true,
        lastPageSize: Int? = nil,
        updatedAt: Date = Date()
    ) {
        self.domainId = domainId
        self.anchorGeneration = anchorGeneration
        self.oldestRetainedGeneration = oldestRetainedGeneration
        self.enumeratedCount = enumeratedCount
        self.containersKnown = containersKnown
        self.containersEnumerated = containersEnumerated
        self.estimatedTotal = estimatedTotal
        self.totalIsEstimate = totalIsEstimate
        self.lastPageSize = lastPageSize
        self.updatedAt = updatedAt
    }
}

/// What one applied change was, in the two shapes `NSFileProviderChangeObserver` accepts.
///
/// A **trash is not a delete**: `NSFileProviderItem.h` defines trashing as the item's
/// `parentItemIdentifier` becoming `NSFileProviderTrashContainerItemIdentifier`, so it travels as
/// an update carrying that parent. Only a permanent removal — or a loss of access, which is
/// indistinguishable from the client's side and has the same consequence — is a delete.
public enum ChangeKind: String, Codable, CaseIterable, Sendable {
    case update
    case delete
}

/// One applied change, at the generation whose batch committed it.
public struct ChangeJournalEntry: Codable, FetchableRecord, MutablePersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "change_journal"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var id: Int64?
    public var domainId: String
    public var generation: Int64
    public var fileId: String
    public var driveId: String?
    /// The parent the item had **at the moment of the change**, so a folder enumerator can filter
    /// a move-out to its own container as well as a move-in.
    public var parentId: String?
    public var kind: ChangeKind
    /// Whether the item was a working-set member when the change was recorded. A delete needs it:
    /// after the row is gone there is nothing left to ask.
    public var inWorkingSet: Bool
    public var recordedAt: Date

    public init(
        id: Int64? = nil,
        domainId: String,
        generation: Int64,
        fileId: String,
        driveId: String? = nil,
        parentId: String? = nil,
        kind: ChangeKind,
        inWorkingSet: Bool = false,
        recordedAt: Date = Date()
    ) {
        self.id = id
        self.domainId = domainId
        self.generation = generation
        self.fileId = fileId
        self.driveId = driveId
        self.parentId = parentId
        self.kind = kind
        self.inWorkingSet = inWorkingSet
        self.recordedAt = recordedAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// Continuation state for an enumeration page too large to travel inside the 500-byte page
/// (SCR-0005 clause 8).
public struct PageCursorRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "page_cursors"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var domainId: String
    /// Fixed width by construction — a UUID string — so the page that carries it is fixed width.
    public var cursorKey: String
    public var driveCursor: String
    public var createdAt: Date

    public init(domainId: String, cursorKey: String, driveCursor: String, createdAt: Date = Date()) {
        self.domainId = domainId
        self.cursorKey = cursorKey
        self.driveCursor = driveCursor
        self.createdAt = createdAt
    }
}

/// One diagnostics counter (SCR-0013 R21/R25).
///
/// The key is a **closed vocabulary declared in code** — `CounterKey` — rather than free text.
/// That is the structural half of "the user's search query never reaches diagnostics": there is
/// no member on any write path that accepts a caller-supplied string, so a query cannot be
/// recorded even by mistake.
public struct CounterRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "counters"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var domainId: String
    public var key: String
    public var value: Int64
    public var updatedAt: Date

    public init(domainId: String, key: String, value: Int64, updatedAt: Date = Date()) {
        self.domainId = domainId
        self.key = key
        self.value = value
        self.updatedAt = updatedAt
    }
}

/// Every counter this product records, in one enum.
///
/// A counter surface whose keys are strings from the call site drifts into free text the first
/// time someone wants "a bit more detail", and free text on this path is the user's search query.
/// Adding a case here is the only way to add a counter.
public enum CounterKey: String, CaseIterable, Sendable {
    /// SCR-0013 R21 — one per search that reached Drive.
    case searchQueries
    /// SCR-0013 R21 — `files.list` quota units the search path spent.
    case searchQuotaUnits
    /// SCR-0013 R18 — a search page Drive rate-limited, after its one retry.
    case searchRateLimited
    /// SCR-0013 R25 — a search enumeration ended early because the continuation could not be
    /// persisted, so the result set the user saw is truncated and must be attributable.
    case searchPageTruncated
    /// SCR-0013 R5 — Drive set `incompleteSearch` on a page: the corpus was not fully searched.
    case searchIncomplete
    /// SCR-0013 R17 — a search that found the per-domain quota budget empty.
    case searchBudgetExhausted
    /// SCR-0013 — a search page that failed for a reason that is neither auth nor rate limiting.
    case searchFailed
}
