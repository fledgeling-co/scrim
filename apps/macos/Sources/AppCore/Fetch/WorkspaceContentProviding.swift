#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// Clause 15 — the seam Workspace-native items are routed to before a byte is requested.
    ///
    /// **SCR-0011 clause 9 is the real implementation.** This file reserves the shape and ships
    /// the default that refuses; it does not export, author a stub, or touch the network.
    /// Changing this protocol is a change to SCR-0011.
    public protocol WorkspaceContentProviding: Sendable {
        /// Returns a `Progress` synchronously, on the same contract as `fetchContents` itself.
        func fetchWorkspaceContents(
            _ request: WorkspaceContentRequest,
            completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
        ) -> Progress
    }

    /// Everything the seam is given. The staging directory is passed rather than derived, for the
    /// same reason `ContentFetcher` takes it injected: `temporaryDirectoryURL()` needs a
    /// registered domain, so a provider that resolved it itself could not be tested here.
    ///
    /// `@unchecked` covers exactly one member: `NSFileProviderItemVersion` is not annotated
    /// `Sendable` by the framework, and is an immutable pair of `NSData` the system hands us and
    /// nobody mutates.
    public struct WorkspaceContentRequest: @unchecked Sendable {
        public let itemIdentifier: NSFileProviderItemIdentifier
        public let domainIdentifier: String
        public let row: Item
        public let stagingDirectory: URL
        public let requestedVersion: NSFileProviderItemVersion?

        public init(
            itemIdentifier: NSFileProviderItemIdentifier,
            domainIdentifier: String,
            row: Item,
            stagingDirectory: URL,
            requestedVersion: NSFileProviderItemVersion? = nil
        ) {
            self.itemIdentifier = itemIdentifier
            self.domainIdentifier = domainIdentifier
            self.row = row
            self.stagingDirectory = stagingDirectory
            self.requestedVersion = requestedVersion
        }
    }

    /// The shipped default, until SCR-0011 lands.
    ///
    /// **It fails permanently, and that is the whole point.** The header's transient class is
    /// retried indefinitely, so a transient default would put every Google Doc in Finder into a
    /// silent, invisible download loop. `NSFileReadNoPermissionError` is one of only four outcomes
    /// the system presents and stops on, and its message names the browser as the way to open the
    /// file rather than blaming the user (`DESIGN.md` L94).
    public struct UnavailableWorkspaceContentProvider: WorkspaceContentProviding {
        public init() {}

        public func fetchWorkspaceContents(
            _ request: WorkspaceContentRequest,
            completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
        ) -> Progress {
            let progress = Progress(parent: nil, userInfo: nil)
            progress.totalUnitCount = 1
            progress.completedUnitCount = 1
            completionHandler(
                nil,
                nil,
                FetchErrorClassifier.classify(.workspaceNative(name: request.row.name)).error
            )
            return progress
        }
    }
#endif
