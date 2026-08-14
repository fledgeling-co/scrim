import Foundation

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
    /// `containerURL(forSecurityApplicationGroupIdentifier:)` returned nil. On macOS that means
    /// the calling process is not signed with `com.apple.security.application-groups` carrying
    /// this identifier.
    case containerUnavailable(groupIdentifier: String)

    public var description: String {
        switch self {
        case let .containerUnavailable(groupIdentifier):
            return """
                App Group container unavailable for \(groupIdentifier). The process must be signed \
                and sandboxed with com.apple.security.application-groups containing this identifier.
                """
        }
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
}
