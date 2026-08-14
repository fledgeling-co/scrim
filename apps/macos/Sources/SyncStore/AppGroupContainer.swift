import Foundation
import Security

/// Where the shared store's directory lives.
///
/// The database, its `-wal` and its `-shm` all live in one directory inside the App Group
/// container (spec R2). WAL across sandboxed processes needs write access to the *directory*,
/// not just the database file (`claude-local.md` §1.3), which is why this vends a directory
/// rather than a file URL.
public protocol AppGroupLocating: Sendable {
    /// The directory that holds the store. Throws rather than returning nil so a missing
    /// entitlement fails loudly instead of silently degrading to a private container.
    func storeDirectory() throws -> URL
}

public enum AppGroupLocationError: Error, CustomStringConvertible {
    /// `containerURL(forSecurityApplicationGroupIdentifier:)` returned nil.
    case containerUnavailable(groupIdentifier: String)
    /// The process does not carry `com.apple.security.application-groups` containing this
    /// identifier.
    ///
    /// This is the case that must fail loudly. On macOS
    /// `containerURL(forSecurityApplicationGroupIdentifier:)` returns — and creates — a path under
    /// `~/Library/Group Containers/` for an unentitled process too, so trusting a non-nil return
    /// hands back a directory that *looks* shared and is private. Every write would then land
    /// somewhere no other process reads, which is precisely what R2 forbids, and the failure would
    /// surface much later as an empty Finder rather than as an error here.
    case entitlementMissing(groupIdentifier: String, declared: [String])

    public var description: String {
        switch self {
        case let .containerUnavailable(groupIdentifier):
            return """
                App Group container unavailable for \(groupIdentifier). The process must be signed \
                and sandboxed with com.apple.security.application-groups containing this identifier.
                """
        case let .entitlementMissing(groupIdentifier, declared):
            return """
                This process does not declare com.apple.security.application-groups containing \
                \(groupIdentifier) (declared: \(declared.isEmpty ? "none" : declared.joined(separator: ", "))). \
                The container path it would return is private to this process, not shared.
                """
        }
    }
}

/// Reads the running process's own code-signing entitlements.
enum ProcessEntitlements {
    static let applicationGroupsKey = "com.apple.security.application-groups"

    /// The App Group identifiers this process is actually signed for. Empty for an unsigned or
    /// unentitled process — which is every `swift test` process.
    static func applicationGroups() -> [String] {
        guard let task = SecTaskCreateFromSelf(nil) else { return [] }
        guard
            let value = SecTaskCopyValueForEntitlement(
                task,
                applicationGroupsKey as CFString,
                nil
            )
        else { return [] }
        return (value as? [String]) ?? []
    }
}

/// The real locator: the App Group container, per spec R2.
///
/// Unverified in `swift test`: `containerURL(forSecurityApplicationGroupIdentifier:)` returns nil
/// for an unsigned SPM test process, so every SPM test uses `DirectoryAppGroupLocator` instead.
/// The real path is exercised only by the entitled fixtures (spec Assumption 4).
public struct AppGroupLocator: AppGroupLocating {
    public let groupIdentifier: String
    private let subdirectory: String

    public init(groupIdentifier: String, subdirectory: String = StoreLayout.directoryName) {
        self.groupIdentifier = groupIdentifier
        self.subdirectory = subdirectory
    }

    public func storeDirectory() throws -> URL {
        // Entitlement first. `containerURL(forSecurityApplicationGroupIdentifier:)` is not a
        // permission check on macOS — it hands an unentitled process a private path — so a non-nil
        // return is not evidence the directory is shared (R2, and the spec's "harness proves the
        // wrong thing" risk).
        let declared = ProcessEntitlements.applicationGroups()
        guard declared.contains(groupIdentifier) else {
            throw AppGroupLocationError.entitlementMissing(
                groupIdentifier: groupIdentifier,
                declared: declared
            )
        }
        guard
            let container = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier)
        else {
            throw AppGroupLocationError.containerUnavailable(groupIdentifier: groupIdentifier)
        }
        return container.appendingPathComponent(subdirectory, isDirectory: true)
    }
}

/// A locator over a plain directory. Used by `swift test` and by the spike helper.
///
/// This does **not** exercise the sandbox-mediated mechanic the R1 spike exists to settle; a
/// verdict about shared WAL across the App Group boundary cannot be drawn from it.
public struct DirectoryAppGroupLocator: AppGroupLocating {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func storeDirectory() throws -> URL { directory }
}

public enum StoreLayout {
    /// Directory name inside the App Group container.
    public static let directoryName = "SyncStore"
    /// Database file name. Its `-wal` and `-shm` siblings live alongside it.
    public static let databaseFileName = "sync.sqlite"

    public static func databaseURL(in directory: URL) -> URL {
        directory.appendingPathComponent(databaseFileName, isDirectory: false)
    }

    public static func walURL(in directory: URL) -> URL {
        directory.appendingPathComponent(databaseFileName + "-wal", isDirectory: false)
    }

    public static func shmURL(in directory: URL) -> URL {
        directory.appendingPathComponent(databaseFileName + "-shm", isDirectory: false)
    }

    /// Advisory lock file that serialises migrations across processes. It lives in the store
    /// directory for the same reason the `-wal` and `-shm` do: every process that opens the
    /// database must be able to reach it.
    public static func migrationLockURL(in directory: URL) -> URL {
        directory.appendingPathComponent(databaseFileName + ".migrate.lock", isDirectory: false)
    }

    /// The R4 sync-state tables, in the order `purgeDomain(_:)` empties them. `pin_membership`
    /// precedes `pins` so the cascade never has to fire, and `commands` is last because it is the
    /// one host-writable domain-scoped table (R13) rather than sync state.
    ///
    /// Every table here carries a `domain_id`, which is what makes a domain-scoped purge a
    /// `WHERE domain_id = ?` on each of them and nothing else.
    public static let domainScopedTables = [
        "items", "sync_anchors", "transfers", "pin_membership", "pins", "conflicts", "errors",
        "working_set_membership", "change_journal", "page_cursors", "sync_status",
        "sync_settings", "commands", "item_attributes",
        "sync_settings", "counters", "commands",
        "sync_settings", "export_formats", "shortcut_resolutions", "commands",
        // SCR-0016 — the run record and its blockers. Both are domain-scoped sync state and are
        // purged with everything else when a domain is torn down.
        "eviction_blockers", "eviction_runs",
    ]

    /// The tables whose inserts and updates the tombstone rejects (R4a).
    ///
    /// This is the R4 sync-state list plus `pin_membership`, and deliberately **not** `commands`:
    /// the command queue is the host's record of intent (R13), the host is the process running the
    /// purge, and rejecting an enqueue would turn a teardown race into a thrown error on a path
    /// that has nothing to resurrect. `commands` is still purged.
    ///
    /// `sync_settings` is exempt for the same reason — it holds user intent (the poll interval),
    /// not sync state. Everything SCR-0005 writes is guarded, because every one of those rows is
    /// a corpse if it lands after a purge.
    /// The head set. Each migration creates the triggers for the tables **it** adds, against its
    /// own frozen list — this constant is what the head schema guarantees, not what any one
    /// migration iterates.
    /// SCR-0011's two tables are guarded for the same reason SCR-0005's are: an export-format set
    /// or a shortcut resolution landing after a purge is a corpse that survives the teardown, and
    /// a stale shortcut resolution is the one this feature's Risks call load-bearing.
    public static let tombstoneGuardedTables = [
        "items", "sync_anchors", "transfers", "pins", "pin_membership", "conflicts", "errors",
        "working_set_membership", "change_journal", "page_cursors", "sync_status", "counters",
        "eviction_runs", "eviction_blockers",
    ]

    /// The subset that existed at schema v1, which is the list the v1 migration's trigger loop
    /// runs over. It is frozen: a table added later carries its own triggers in the migration that
    /// creates it, because the v1 loop has already run on every database that reaches that point.
    static let tombstoneGuardedTablesV1 = [
        "items", "sync_anchors", "transfers", "pins", "pin_membership", "conflicts", "errors",
        "working_set_membership", "change_journal", "page_cursors", "sync_status",
        "item_attributes",
        "export_formats", "shortcut_resolutions",
    ]

    /// The text the tombstone triggers raise. `SyncStore.performWrite` matches on it to translate
    /// a SQLite constraint failure into `StoreError.domainTombstoned`.
    public static let tombstoneRejectionMessage = "domain tombstoned"

    /// How many rows one purge transaction deletes (R4a, R15).
    ///
    /// One `DELETE FROM items WHERE domain_id = ?` over a 100,000-item account is the "very large
    /// write transaction" WAL growth mode R15 exists to prevent — it would produce the multi-GB
    /// `-wal` this store is built to avoid. Purge is the documented exception to R15 in one
    /// direction only: many short transactions in sequence, never one long one.
    public static let purgeChunkSize = 500
}
