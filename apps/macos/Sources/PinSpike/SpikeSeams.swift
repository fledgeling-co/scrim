#if SCRIM_PIN_SPIKE

    import FileProvider
    import Foundation

    // The three framework seams this repo does not have yet, plus the streaming transport Arm B's
    // materialization path needs. Spike-named throughout: SCR-0016 owns the shipping eviction seam
    // and SCR-0019 owns the shipping pin engine, and a shared name here would be a collision at
    // exactly the moment those land.
    //
    // Everything below the protocol line is device work. `swift test` drives the protocols; the
    // `NSFileProviderManager`-backed conformances are compiled by the gate and exercised only by a
    // registered domain (see the plan's "Boundaries stubbed" table).

    // MARK: - Download requesting

    public enum SpikeDownloadRequestError: Error, Equatable {
        case noSuchItem(String)
        case rejected(String)
    }

    /// `requestDownloadForItem(withIdentifier:requestedRange:)`.
    ///
    /// The header is explicit that this "cannot be used to download directories recursively": on a
    /// dataless directory it "will trigger an enumeration of the directory, causing a
    /// materialization of the directory one level down only. All the children of the directory will
    /// remain dataless." Both halves of the spike depend on that sentence — it is how Arm B fills
    /// blobs, and it is how the reset re-establishes the folder skeleton without filling anything.
    public protocol SpikeDownloadRequesting: Sendable {
        /// A full download. `NSRange(location: NSNotFound, length: 0)` per the header; a partial
        /// range would route the system to `fetchPartialContents` instead, which this spike does
        /// not measure.
        func requestDownload(identifier: String) async throws
    }

    // MARK: - Eviction

    public struct SpikeEvictionFailure: Error, Equatable {
        /// The `NSFileProviderError` code, when the failure carried one.
        public var code: Int?
        public var domain: String
        public var message: String
        /// `NSFileProviderErrorNonEvictableChildren` reports which children blocked it in
        /// `underlyingErrors`; a reset that swallows this is the "partially-evicted reset passing as
        /// clean" defect, so it is carried rather than flattened to a bool.
        public var nonEvictableChildren: [String]

        public init(
            code: Int?,
            domain: String,
            message: String,
            nonEvictableChildren: [String] = []
        ) {
            self.code = code
            self.domain = domain
            self.message = message
            self.nonEvictableChildren = nonEvictableChildren
        }
    }

    /// `evictItem(identifier:)`.
    ///
    /// "If a non-evictable child is encountered, eviction will stop immediately … The
    /// materialization state of the remaining items may be either materialized or evicted,
    /// depending on the traversal order." So *any* error here aborts the run: a partial evict is
    /// indistinguishable from a clean one by its return value alone, and starting a measurement on
    /// a half-full tree produces a fast, clean-looking, meaningless number.
    public protocol SpikeEvicting: Sendable {
        func evict(identifier: String) async throws
    }

    // MARK: - The materialized set

    /// One observation of the system's materialized set, scoped by the caller to the corpus.
    public struct SpikeMaterializedObservation: Sendable, Equatable {
        public var identifiers: Set<String>
        public var observedAt: Date

        public init(identifiers: Set<String>, observedAt: Date) {
            self.identifiers = identifiers
            self.observedAt = observedAt
        }
    }

    /// `enumeratorForMaterializedItems` plus `NSNotification.Name.fileProviderMaterializedSetDidChange`.
    ///
    /// **Run host-side.** That is what makes it the right witness rather than merely an available
    /// one: it is owned by the system and observed from a process that survives the `SIGKILL` R12
    /// performs on the extension — which is exactly the moment a store the harness writes cannot be
    /// trusted.
    ///
    /// The notification's Swift spelling is `NSNotification.Name.fileProviderMaterializedSetDidChange`;
    /// the header's `NSFileProviderMaterializedSetDidChange` is `obsoleted: 3` to the compiler and
    /// does not build. It also "starts to be posted only after `getDomains` is called", which the
    /// driver does before observing.
    public protocol SpikeMaterializedSetObserving: Sendable {
        /// A full enumeration of the materialized set, filtered to `scope`.
        func observeMaterializedSet(scope: Set<String>) async throws -> SpikeMaterializedObservation
    }

    // MARK: - Streaming transport (AC12)

    public struct SpikeStreamRequest: Sendable, Equatable {
        public var url: URL
        public var headers: [String: String]
        public init(url: URL, headers: [String: String] = [:]) {
            self.url = url
            self.headers = headers
        }
    }

    public struct SpikeStreamResult: Sendable, Equatable {
        public var status: Int
        public var bytesWritten: Int64
        /// A bounded prefix, read only on a non-success status so the ledger can record Drive's
        /// `reason`. A success body is never read; it is the file.
        public var errorBodyPrefix: Data

        public init(status: Int, bytesWritten: Int64, errorBodyPrefix: Data = Data()) {
            self.status = status
            self.bytesWritten = bytesWritten
            self.errorBodyPrefix = errorBodyPrefix
        }

        public var isSuccess: Bool { (200..<300).contains(status) }
    }

    /// Arm B's byte path. Separate from anything returning `Data` on purpose (R16): a 64 MB file
    /// must cost the same resident memory as a 64 KB one, and the extension has no documented
    /// memory ceiling to discover the difference against.
    public protocol SpikeContentStreaming: Sendable {
        func stream(_ request: SpikeStreamRequest, to destination: URL) async throws
            -> SpikeStreamResult
    }

    // MARK: - Framework-backed conformances (device only)

    /// The real seams over `NSFileProviderManager`. Compiled by the gate; exercised by a registered
    /// domain and nothing else.
    ///
    /// `@unchecked` because `NSFileProviderDomain` is not `Sendable`. It is read-only here and never
    /// mutated after `init`, which is the property the checker cannot see.
    public struct SpikeFileProviderSeams: @unchecked Sendable {
        private let domain: NSFileProviderDomain

        public init(domain: NSFileProviderDomain) {
            self.domain = domain
        }

        private func manager() throws -> NSFileProviderManager {
            guard let manager = NSFileProviderManager(for: domain) else {
                throw SpikeDownloadRequestError.rejected(
                    "no NSFileProviderManager for domain \(domain.identifier.rawValue)"
                )
            }
            return manager
        }
    }

    extension SpikeFileProviderSeams: SpikeDownloadRequesting {
        public func requestDownload(identifier: String) async throws {
            let manager = try manager()
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                manager.requestDownloadForItem(
                    withIdentifier: NSFileProviderItemIdentifier(identifier),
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

    extension SpikeFileProviderSeams: SpikeEvicting {
        public func evict(identifier: String) async throws {
            let manager = try manager()
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                manager.evictItem(identifier: NSFileProviderItemIdentifier(identifier)) { error in
                    guard let error = error as NSError? else {
                        continuation.resume()
                        return
                    }
                    let blockers: [String] =
                        (error.userInfo[NSUnderlyingErrorKey] as? [NSError] ?? [])
                        .compactMap { underlying in
                            (underlying.userInfo[NSFilePathErrorKey] as? String)
                                ?? underlying.localizedDescription
                        }
                    continuation.resume(
                        throwing: SpikeEvictionFailure(
                            code: error.code,
                            domain: error.domain,
                            message: error.localizedDescription,
                            nonEvictableChildren: blockers
                        )
                    )
                }
            }
        }
    }

#endif
