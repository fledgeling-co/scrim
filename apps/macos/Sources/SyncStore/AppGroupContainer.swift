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
}
