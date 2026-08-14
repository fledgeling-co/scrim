import Foundation
import GRDB

/// SCR-0016 clause 5 — the closed taxonomy a failed eviction is described by.
///
/// It lives here, beside `PinMembershipState` and `WorkingSetReason`, for the reason those do:
/// the value is written to SQLite and read back by both processes, and an enum declared above the
/// store would need a second spelling in a column vocabulary that could then disagree with it.
///
/// **`nonEvictableChildren` is deliberately not a case.** A directory failure names its
/// descendants and is unwrapped into one blocker per offender (clause 4); leaving it out of this
/// enum makes "never reported as a blocker reason" a property of the type rather than a rule a
/// mapper is asked to remember.
public enum EvictionReason: String, Codable, CaseIterable, Sendable {
    /// `NSFileProviderErrorUnsyncedEdits` — content this Mac has that Drive has not accepted.
    case notUploaded
    /// `NSFileWriteNoPermissionError` — the item holds local changes.
    case localChanges
    /// `NSFileProviderErrorNonEvictable`. In our domain that means our own pin policy (A2).
    case keptOffline
    /// `EBUSY` — open file descriptors.
    case openElsewhere
    /// `EMLINK` — too many hardlinks.
    case hardLinked
    /// Anything the table does not recognise (clause 6). Never dropped, never folded into a
    /// neighbour, and the raw domain and code travel with the blocker.
    case unknown

    /// Clause 5's fourth column. `keptOffline` needs an unpin first and `hardLinked` needs the
    /// other links gone, so neither is worth offering a retry for.
    public var isRetryable: Bool {
        switch self {
        case .notUploaded, .localChanges, .openElsewhere, .unknown: return true
        case .keptOffline, .hardLinked: return false
        }
    }

    /// The String Catalog key the user-facing wording is read from. The wording itself lives in
    /// `AppUI`, so this module never holds a UI literal.
    public var wordingKey: String { "eviction.reason.\(rawValue)" }
}

/// Why a run stopped (clause 7).
public enum EvictionTerminationReason: String, Codable, CaseIterable, Sendable {
    /// A pass evicted nothing further and nothing was left to try.
    case completed
    /// Clause 7's bound was reached. **Not** completion: a capped run has left work behind and
    /// says so rather than reporting a clean finish.
    case capped
    /// The caller stopped it.
    case cancelled
}

/// Who asked for the run. Recorded because a diagnostics reader's first question about a byte
/// figure is which surface produced it (clause 20).
public enum EvictionTrigger: String, Codable, CaseIterable, Sendable {
    /// Clause 9 — the Finder custom action.
    case finderAction
    /// Clause 10 — the menu-bar storage panel, arriving as a `freeUpSpace` command row.
    case storagePanel
    /// Clause 16 — the cache-ceiling enforcement pass.
    case cacheCeiling
}

/// Clause 4 — one item the system would not evict, named.
///
/// `displayName` is non-optional on purpose: a blocker with nothing to show cannot be
/// constructed, which forces R6's fallback to be resolved where the URL is translated rather than
/// left to a view to paper over.
public struct EvictionBlocker: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "eviction_blockers"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    public var runId: String
    public var domainId: String
    /// The Drive `fileId` where the URL translated, or the URL itself where it did not (R6).
    public var itemIdentifier: String
    public var displayName: String
    public var reason: EvictionReason
    public var isRetryable: Bool
    /// Clause 6 — preserved for every reason, and the only record of what the system actually
    /// raised when the reason is `unknown`.
    public var rawErrorDomain: String?
    public var rawErrorCode: Int?

    public init(
        runId: String = "",
        domainId: String = "",
        itemIdentifier: String,
        displayName: String,
        reason: EvictionReason,
        rawErrorDomain: String? = nil,
        rawErrorCode: Int? = nil
    ) {
        self.runId = runId
        self.domainId = domainId
        self.itemIdentifier = itemIdentifier
        self.displayName = displayName
        self.reason = reason
        // Derived here rather than passed in, so a caller cannot record a blocker whose
        // retryability disagrees with its reason.
        self.isRetryable = reason.isRetryable
        self.rawErrorDomain = rawErrorDomain
        self.rawErrorCode = rawErrorCode
    }
}

/// Clause 3 — what a run produced. **No API in this feature returns a boolean**; this is the
/// return type of every entry point, and clause 20's diagnostics record is this same row rather
/// than a second write that could disagree with it.
public struct EvictionRun: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "eviction_runs"

    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase

    /// A UUID minted when the run starts, not a rowid: a coalescing caller (clause 2, AC6) is
    /// handed the in-flight run's identity before anything has been written.
    public var runId: String
    public var domainId: String
    /// The `fileId`s the run was asked to free, JSON-encoded. A list rather than a table because
    /// nothing queries by target — it is provenance for a report, and clause 20's record.
    public var targetsJson: String
    public var trigger: EvictionTrigger
    /// The materialized byte total under the targets **at run start** (clause 8).
    public var bytesConsidered: Int64
    /// The summed recorded size of the items the closing enumeration no longer reports (clause
    /// 8). Never a free-disk delta, and never a value the eviction call returned.
    public var bytesFreed: Int64
    public var itemsEvicted: Int
    /// How many items the passes looked at, against clause 7's 50,000 bound.
    public var itemsExamined: Int
    public var passCount: Int
    public var terminationReason: EvictionTerminationReason
    /// Clause 11 — the pin roots this run cleared before evicting. Empty for a run over an
    /// unpinned target, which is what makes "the folder is no longer kept offline" a fact read
    /// from the record rather than a sentence the surface always shows.
    public var clearedPinRootsJson: String
    public var startedAt: Date
    public var completedAt: Date?

    public init(
        runId: String = UUID().uuidString,
        domainId: String,
        targets: [String],
        trigger: EvictionTrigger,
        bytesConsidered: Int64 = 0,
        bytesFreed: Int64 = 0,
        itemsEvicted: Int = 0,
        itemsExamined: Int = 0,
        passCount: Int = 0,
        terminationReason: EvictionTerminationReason = .completed,
        clearedPinRoots: [String] = [],
        startedAt: Date,
        completedAt: Date? = nil
    ) {
        self.runId = runId
        self.domainId = domainId
        self.targetsJson = JSONStringList.encode(targets)
        self.trigger = trigger
        self.bytesConsidered = bytesConsidered
        self.bytesFreed = bytesFreed
        self.itemsEvicted = itemsEvicted
        self.itemsExamined = itemsExamined
        self.passCount = passCount
        self.terminationReason = terminationReason
        self.clearedPinRootsJson = JSONStringList.encode(clearedPinRoots)
        self.startedAt = startedAt
        self.completedAt = completedAt
    }

    public var targets: [String] { JSONStringList.decode(targetsJson) }
    public var clearedPinRoots: [String] { JSONStringList.decode(clearedPinRootsJson) }

    /// The count clause 18's subhead renders. Held apart from `blockers.count` at the call site so
    /// a run read back without its child rows cannot silently render "0 files were left alone".
    public var isPartial: Bool { terminationReason != .completed || bytesFreed < bytesConsidered }
}

/// A run and the blockers belonging to it, which is how every surface and every caller receives
/// one. Clause 4's blockers are not optional context: a run without them is not reportable.
public struct EvictionRunReport: Equatable, Sendable {
    public var run: EvictionRun
    public var blockers: [EvictionBlocker]

    public init(run: EvictionRun, blockers: [EvictionBlocker]) {
        self.run = run
        self.blockers = blockers
    }
}

/// Clause 15 — the cache ceiling, defaulting to letting macOS manage it.
public enum CacheCeiling: Equatable, Sendable {
    /// The default. Scrim performs **no** proactive eviction whatsoever (clause 15, AC8).
    case systemManaged
    case bytes(Int64)

    public var limit: Int64? {
        switch self {
        case .systemManaged: return nil
        case .bytes(let value): return value
        }
    }
}

/// JSON string-array encoding for the two provenance columns above.
///
/// Deliberately not `JSONEncoder` over `[String]`: the encoded form has to be stable enough to
/// diff two run rows in a diagnostics bundle, and a failure to encode must not be able to throw
/// out of a run that has already done the work.
enum JSONStringList {
    static func encode(_ values: [String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values),
            let text = String(data: data, encoding: .utf8)
        else { return "[]" }
        return text
    }

    static func decode(_ text: String) -> [String] {
        guard let data = text.data(using: .utf8),
            let values = try? JSONSerialization.jsonObject(with: data) as? [String]
        else { return [] }
        return values
    }
}
