#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// The shipping adapter over the one framework surface this feature touches on its own behalf.
    ///
    /// Everything above it is written against `DomainManaging` and `GlobalProgressProviding`, so
    /// every acceptance criterion runs under `swift test` with no extension and no signing
    /// (clause 26). This type is the part a unit test cannot stand in for; AC14 is its device check.
    ///
    /// The `DomainManaging` adapter that used to live here is SCR-0004's
    /// (`Domains/FileProviderDomainManager.swift`) — both builds wrote one over the same framework
    /// calls, and that one is canonical because it also carries `add`/`removeDomain` and R20's
    /// testing-mode rule.
    public enum FileProviderBridgeError: Error, Equatable, CustomStringConvertible {
        case noManagerForDomain(String)

        public var description: String {
            switch self {
            case let .noManagerForDomain(identifier):
                return "no NSFileProviderManager for domain \(identifier)"
            }
        }
    }

    /// The retained-progress source (clause 5). One `globalProgress(for:)` per kind per domain.
    public final class FileProviderProgressSource: GlobalProgressProviding {
        private let manager: FileProviderDomainManager

        public init(manager: FileProviderDomainManager) {
            self.manager = manager
        }

        /// The observer keys its readouts by the raw identifier string, so this is where the
        /// string re-enters the domain layer and has to be validated: an identifier carrying a
        /// forbidden character never named a domain we registered, and there is no manager for it.
        public func globalProgress(for kind: GlobalProgressKind, domainID: String) throws -> Progress
        {
            guard let identifier = DomainIdentifier(rawValue: domainID),
                let manager = try manager.manager(for: identifier)
            else {
                throw FileProviderBridgeError.noManagerForDomain(domainID)
            }
            switch kind {
            case .uploading: return manager.globalProgress(for: .uploading)
            case .downloading: return manager.globalProgress(for: .downloading)
            }
        }
    }
#endif
