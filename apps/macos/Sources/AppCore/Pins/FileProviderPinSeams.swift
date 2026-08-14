#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// R16/R17 — the shipping `PinDownloadRequesting`.
    ///
    /// `NSFileProviderManager.h` on this call: *"This method cannot be used to download directories
    /// recursively. When invoked on a dataless directory, it will trigger an enumeration of the
    /// directory, causing a materialization of the directory one level down only. All the children
    /// of the directory will remain dataless after the enumeration."* Against `evictItem`, which
    /// *"recursively evicts the directory's content"*, that is `DESIGN.md`'s asymmetry in Apple's
    /// own words — and the reason this feature owns a fill at all.
    ///
    /// The full-file range is `NSMakeRange(NSNotFound, 0)` verbatim from the header. A concrete
    /// range would route the system to `fetchPartialContents`, which is not what a pin means.
    ///
    /// **Its completion reports acknowledgement, not arrival.** Nothing here writes
    /// `materialized`; that comes from the system's own materialized set (R13).
    public struct FileProviderDownloadRequester: PinDownloadRequesting, @unchecked Sendable {
        private let domain: NSFileProviderDomain

        public init(domain: NSFileProviderDomain) {
            self.domain = domain
        }

        public func requestDownload(itemIdentifier: String, kind: PinDownloadKind) async throws {
            guard let manager = NSFileProviderManager(for: domain) else {
                throw NSError(
                    domain: NSFileProviderErrorDomain,
                    code: NSFileProviderError.providerNotFound.rawValue
                )
            }
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                manager.requestDownloadForItem(
                    withIdentifier: NSFileProviderItemIdentifier(itemIdentifier),
                    // The same range for both kinds: a folder has no bytes, and the header
                    // documents the directory behaviour for this call rather than for a separate
                    // one. `kind` exists so the caller's intent is legible in a recorder, not
                    // because the framework takes two different calls.
                    requestedRange: NSRange(location: NSNotFound, length: 0)
                ) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        }
    }

    /// R13 — the shipping `MaterializedSetObserving`.
    ///
    /// `enumeratorForMaterializedItems()` is the authority for what is kept offline.
    /// `isDownloaded` / `isDownloading` are ignored on a replicated extension and would report the
    /// same non-signal whatever this code did.
    public struct FileProviderMaterializedSet: MaterializedSetObserving, @unchecked Sendable {
        private let domain: NSFileProviderDomain
        private let domainIdentifier: String

        public init(domain: NSFileProviderDomain, domainIdentifier: String) {
            self.domain = domain
            self.domainIdentifier = domainIdentifier
        }

        public func observeMaterializedSet(
            scope: Set<String>
        ) async throws -> MaterializedSetObservation {
            guard let manager = NSFileProviderManager(for: domain) else {
                throw NSError(
                    domain: NSFileProviderErrorDomain,
                    code: NSFileProviderError.providerNotFound.rawValue
                )
            }
            let enumerator = manager.enumeratorForMaterializedItems()
            defer { enumerator.invalidate() }
            let collected = try await MaterializedSetCollector.collect(from: enumerator)
            // Back to Drive `fileId`s: the store is keyed by those, and a translation done in two
            // places is a translation that can disagree with itself.
            let fileIds = collected.compactMap {
                DriveItemIdentifier(rawValue: $0.rawValue)?.fileId
            }
            return MaterializedSetObservation(fileIds: Set(fileIds).intersection(scope))
        }
    }

    /// Drains an `NSFileProviderEnumerator` into a set of identifiers.
    ///
    /// Paged rather than accumulated blindly: the materialized set is as large as everything the
    /// user has ever opened, and `didEnumerate` arrives page by page for that reason.
    enum MaterializedSetCollector {
        static func collect(
            from enumerator: NSFileProviderEnumerator
        ) async throws -> [NSFileProviderItemIdentifier] {
            try await withCheckedThrowingContinuation { continuation in
                let observer = Observer(enumerator: enumerator, continuation: continuation)
                enumerator.enumerateItems(for: observer, startingAt: NSFileProviderPage.initialPageSortedByName as NSFileProviderPage)
            }
        }

        private final class Observer: NSObject, NSFileProviderEnumerationObserver {
            private let enumerator: NSFileProviderEnumerator
            private var continuation: CheckedContinuation<[NSFileProviderItemIdentifier], Error>?
            private var identifiers: [NSFileProviderItemIdentifier] = []

            init(
                enumerator: NSFileProviderEnumerator,
                continuation: CheckedContinuation<[NSFileProviderItemIdentifier], Error>
            ) {
                self.enumerator = enumerator
                self.continuation = continuation
                super.init()
            }

            func didEnumerate(_ updatedItems: [NSFileProviderItemProtocol]) {
                identifiers.append(contentsOf: updatedItems.map(\.itemIdentifier))
            }

            func finishEnumerating(upTo nextPage: NSFileProviderPage?) {
                guard let nextPage else {
                    finish(.success(identifiers))
                    return
                }
                enumerator.enumerateItems(for: self, startingAt: nextPage)
            }

            func finishEnumeratingWithError(_ error: Error) {
                finish(.failure(error))
            }

            private func finish(_ result: Result<[NSFileProviderItemIdentifier], Error>) {
                guard let continuation else { return }
                self.continuation = nil
                continuation.resume(with: result)
            }
        }
    }

    /// R30's ordering seam. A7 records that the header declares `waitForStabilization` with no
    /// entitlement note; if a device shows otherwise, the engine's stabilizer is optional and the
    /// fallback is the signal alone plus SCR-0016's re-drive loop.
    public struct FileProviderStabilizer: PinDomainStabilizing, @unchecked Sendable {
        private let domain: NSFileProviderDomain

        public init(domain: NSFileProviderDomain) {
            self.domain = domain
        }

        public func waitForStabilization() async throws {
            guard let manager = NSFileProviderManager(for: domain) else {
                throw NSError(
                    domain: NSFileProviderErrorDomain,
                    code: NSFileProviderError.providerNotFound.rawValue
                )
            }
            try await manager.waitForStabilization()
        }
    }

    /// R21's free-space reading, from the volume the replica lives on rather than from the boot
    /// volume by assumption — the same key `DiskCapacity` uses, and for the same reason:
    /// `volumeAvailableCapacityForImportantUsageKey` is the figure macOS itself decides downloads
    /// by.
    public struct VolumeFreeSpace: FreeSpaceReporting, @unchecked Sendable {
        private let url: URL

        public init(url: URL = FileManager.default.homeDirectoryForCurrentUser) {
            self.url = url
        }

        public func freeBytes() throws -> Int64 {
            guard let capacity = DiskCapacity.measure(at: url) else {
                // Zero blocks the run rather than filling the disk. The failure direction that
                // does nothing is the safe one here.
                return 0
            }
            return capacity.freeBytes
        }
    }
#endif
