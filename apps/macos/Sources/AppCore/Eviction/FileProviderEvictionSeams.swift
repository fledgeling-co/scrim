#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// Clause 1's shipping implementation, and the only call in this feature that removes bytes.
    ///
    /// `NSFileProviderManager.evictItem(identifier:)` and nothing else. No code path here — or
    /// anywhere in `Sources/AppCore/Eviction/` — unlinks, truncates or otherwise modifies a file
    /// under the domain's storage location; `EvictionSourceScanTests` and
    /// `EvictionFileSystemTests` are the two gates on that, one structural and one behavioural,
    /// because "we would never do that" is not a property a reviewer can check twice.
    public struct FileProviderEvictor: ItemEvicting, @unchecked Sendable {
        private let domain: NSFileProviderDomain

        public init(domain: NSFileProviderDomain) {
            self.domain = domain
        }

        public func evictItem(itemIdentifier: String) async throws {
            guard let manager = NSFileProviderManager(for: domain) else {
                throw NSError(
                    domain: NSFileProviderErrorDomain,
                    code: NSFileProviderError.providerNotFound.rawValue
                )
            }
            // The error is rethrown verbatim. Interpreting it here would decide the taxonomy in
            // the seam, where a test cannot reach it, and clause 5's table is the mapper's.
            try await manager.evictItem(identifier: NSFileProviderItemIdentifier(itemIdentifier))
        }
    }

    /// The URL → identifier translation clause 4's unwrap needs.
    ///
    /// `getIdentifierForUserVisibleFileAtURL:` is a **class** method, not an instance one, and it
    /// answers with the domain identifier alongside the item identifier. Both halves matter: an
    /// offender URL that resolves into a *different* domain is not ours to name, and translating
    /// it anyway would put another account's file in this domain's report.
    public struct FileProviderUserVisibleFiles: UserVisibleFileResolving, @unchecked Sendable {
        private let domainIdentifier: String

        public init(domainIdentifier: String) {
            self.domainIdentifier = domainIdentifier
        }

        public func fileId(forUserVisibleFileAt url: URL) async -> String? {
            guard
                let resolved = try? await NSFileProviderManager.identifierForUserVisibleFile(at: url)
            else { return nil }
            // The tuple is unlabelled in Swift — `(itemIdentifier, domainIdentifier)` — so the
            // positions are read rather than named. Verified against the compiler, not the header.
            guard resolved.1.rawValue == domainIdentifier else { return nil }
            return DriveItemIdentifier(rawValue: resolved.0.rawValue)?.fileId
        }
    }

    /// SCR-0019's `clearPin(root:)`, as this feature's clause 11 seam.
    ///
    /// The adapter exists so the engine depends on the *ordering guarantee* rather than on
    /// `PinEngine` itself: what clause 11 needs is that the commitment has ended and the system
    /// has caught up **before** the first `evictItem`, and SCR-0019's method is the one that
    /// sequences clear → signal → `waitForStabilization`.
    public struct PinEnginePinClearing: PinClearing {
        private let engine: PinEngine

        public init(engine: PinEngine) {
            self.engine = engine
        }

        public func clearPin(root: String) async throws {
            _ = try await engine.clearPin(root: root)
        }
    }
#endif
