#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// The shipping adapters over the two framework surfaces this app touches on its own behalf.
    ///
    /// Everything above them is written against `DomainManaging` and `GlobalProgressProviding`, so
    /// every acceptance criterion runs under `swift test` with no extension and no signing
    /// (clause 26). These types are the part a unit test cannot stand in for; AC7 and AC14 are their
    /// device checks.
    public final class FileProviderDomainManager: DomainManaging, @unchecked Sendable {
        private let lock = NSLock()
        private var cachedDomains: [String: NSFileProviderDomain] = [:]

        public init() {}

        /// `+[NSFileProviderManager getDomainsWithCompletionHandler:]` — the call that exists. It is
        /// also what starts `NSFileProviderDomainDidChange` and the materialized/pending-set
        /// notifications for this process (`NSFileProviderDomain.h` 293–294).
        public func domains() async throws -> [DomainSnapshot] {
            let domains: [NSFileProviderDomain] = try await withCheckedThrowingContinuation {
                continuation in
                NSFileProviderManager.getDomainsWithCompletionHandler { domains, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: domains)
                    }
                }
            }
            cache(domains)
            return domains.map {
                DomainSnapshot(
                    identifier: $0.identifier.rawValue,
                    displayName: $0.displayName,
                    isDisconnected: $0.isDisconnected,
                    userEnabled: $0.userEnabled
                )
            }
        }

        private func cache(_ domains: [NSFileProviderDomain]) {
            lock.lock()
            cachedDomains = Dictionary(
                domains.map { ($0.identifier.rawValue, $0) },
                uniquingKeysWith: { _, last in last }
            )
            lock.unlock()
        }

        public func disconnect(domainID: String, reason: String) async throws {
            let manager = try manager(for: domainID)
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                manager.disconnect(reason: reason, options: []) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        }

        public func reconnect(domainID: String) async throws {
            let manager = try manager(for: domainID)
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                manager.reconnect { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        }

        /// The domain must have been fetched before a manager can be made for it, which is why
        /// `domains()` caches what it saw.
        func manager(for domainID: String) throws -> NSFileProviderManager {
            lock.lock()
            let domain = cachedDomains[domainID]
            lock.unlock()
            guard let domain, let manager = NSFileProviderManager(for: domain) else {
                throw FileProviderBridgeError.noManagerForDomain(domainID)
            }
            return manager
        }
    }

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

        public func globalProgress(for kind: GlobalProgressKind, domainID: String) throws -> Progress {
            let manager = try manager.manager(for: domainID)
            switch kind {
            case .uploading: return manager.globalProgress(for: .uploading)
            case .downloading: return manager.globalProgress(for: .downloading)
            }
        }
    }
#endif
