#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// Everything an enumerator needs, assembled once per extension instance.
    ///
    /// It exists so that `enumerator(for:request:)` is a lookup rather than a constructor: the
    /// extension's principal class is the one file `swift test` cannot drive, so the less that
    /// lives in it the more of clause 1 is actually covered.
    public struct EnumerationServices: @unchecked Sendable {
        public let domainId: String
        public let domainIdentifier: String
        public let store: ExtensionStoring
        public let client: DriveListing

        public init(
            domainId: String,
            domainIdentifier: String,
            store: ExtensionStoring,
            client: DriveListing
        ) {
            self.domainId = domainId
            self.domainIdentifier = domainIdentifier
            self.store = store
            self.client = client
        }
    }

    /// Clause 1 — the container identifier to the enumerator that serves it.
    public enum EnumeratorFactory {
        public static func make(
            for containerIdentifier: NSFileProviderItemIdentifier,
            services: EnumerationServices
        ) throws -> NSFileProviderEnumerator {
            guard let container = EnumerationContainer(itemIdentifier: containerIdentifier) else {
                // An identifier this product did not mint. Reporting "no such item" is the honest
                // answer: an empty enumerator would be a claim about the user's data.
                throw NSError(
                    domain: NSFileProviderErrorDomain,
                    code: NSFileProviderError.noSuchItem.rawValue
                )
            }

            switch container {
            case .root:
                return RootEnumerator(
                    container: .root,
                    domainId: services.domainId,
                    domainIdentifier: services.domainIdentifier,
                    store: services.store,
                    client: services.client
                )
            case .workingSet:
                return WorkingSetEnumerator(
                    container: .workingSet,
                    domainId: services.domainId,
                    domainIdentifier: services.domainIdentifier,
                    store: services.store,
                    client: services.client
                )
            case .trash:
                return TrashEnumerator(
                    container: .trash,
                    domainId: services.domainId,
                    domainIdentifier: services.domainIdentifier,
                    store: services.store,
                    client: services.client
                )
            case let .folder(folderId):
                // A shared drive's own container enumerates as a folder whose id *is* the drive
                // id, so the drive scope comes from the stored row rather than from the
                // identifier's shape.
                let row = (try? services.store.item(
                    domainId: services.domainId,
                    fileId: folderId
                )) ?? nil
                return FolderEnumerator(
                    folderId: folderId,
                    domainId: services.domainId,
                    domainIdentifier: services.domainIdentifier,
                    driveId: row?.driveId,
                    store: services.store,
                    client: services.client
                )
            }
        }
    }

    /// The shipping `SyncSignalling`: `NSFileProviderManager.signalEnumerator`, called with the
    /// working set and nothing else.
    ///
    /// There is no per-container member here on purpose. `NSFileProviderManager.h`: *"When using
    /// NSFileProviderReplicatedExtension, only call this method with
    /// NSFileProviderWorkingSetContainerItemIdentifier. Other container identifiers are ignored."*
    /// A method that accepted one would be an API whose calls the system discards.
    public struct FileProviderSignalling: @unchecked Sendable, SyncSignalling {
        private let domain: NSFileProviderDomain

        public init(domain: NSFileProviderDomain) {
            self.domain = domain
        }

        public func signalWorkingSet(domainId: String) async throws {
            guard let manager = NSFileProviderManager(for: domain) else {
                throw NSError(
                    domain: NSFileProviderErrorDomain,
                    code: NSFileProviderError.providerNotFound.rawValue
                )
            }
            try await manager.signalEnumerator(for: .workingSet)
        }
    }
#endif
