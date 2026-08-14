#if SCRIM_PIN_SPIKE

    import FileProvider
    import Foundation

    /// The host-side witness's framework half: `enumeratorForMaterializedItems`, driven to
    /// exhaustion and filtered to the corpus.
    ///
    /// Device work. `swift build` compiles it; only a registered domain exercises it. Two things
    /// about it are worth stating where the code is rather than in a doc:
    ///
    /// 1. **The notification's Swift name is not the header's.**
    ///    `NSFileProviderMaterializedSetDidChange` reads fine in `NSFileProviderManager.h` and is
    ///    `obsoleted: 3` to the compiler; the name that builds is
    ///    `NSNotification.Name.fileProviderMaterializedSetDidChange`. Verified by type-checking,
    ///    not by reading.
    /// 2. **It is only posted after `getDomains` is called** (same header). `startObserving` makes
    ///    that call first, so a driver that skips it does not silently get a notification that
    ///    never arrives.
    ///
    /// If the notification turns out not to be posted in the host process at all, this degrades to
    /// periodic full enumeration and A8's ≥1 Hz sampling becomes roughly one sample per ten
    /// seconds on a 10,000-item set. A lossy notification undercounts, so a run reads *incomplete*
    /// rather than falsely complete — that direction is deliberate.
    public final class SpikeMaterializedSetEnumerator: NSObject, SpikeMaterializedSetObserving,
        @unchecked Sendable
    {
        private let domain: NSFileProviderDomain

        public init(domain: NSFileProviderDomain) {
            self.domain = domain
            super.init()
        }

        public func observeMaterializedSet(
            scope: Set<String>
        ) async throws -> SpikeMaterializedObservation {
            guard let manager = NSFileProviderManager(for: domain) else {
                throw SpikeDownloadRequestError.rejected(
                    "no NSFileProviderManager for domain \(domain.identifier.rawValue)"
                )
            }
            let enumerator = manager.enumeratorForMaterializedItems()
            let collector = Collector(scope: scope)
            try await collector.drain(enumerator)
            return SpikeMaterializedObservation(
                identifiers: collector.matched,
                observedAt: Date()
            )
        }

        /// Begins posting `fileProviderMaterializedSetDidChange` and hands each post to `onChange`.
        /// The `getDomains` call is what makes the notification start being posted at all.
        public static func startObserving(
            onChange: @escaping @Sendable () -> Void
        ) async throws -> NSObjectProtocol {
            _ = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<[NSFileProviderDomain], Error>) in
                NSFileProviderManager.getDomainsWithCompletionHandler { domains, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: domains)
                    }
                }
            }
            return NotificationCenter.default.addObserver(
                forName: .fileProviderMaterializedSetDidChange,
                object: nil,
                queue: nil
            ) { _ in onChange() }
        }

        /// Pages through the enumerator, keeping only identifiers, and only the ones in scope.
        ///
        /// Membership is resolved against the manifest's identifier set — passed in as `scope` —
        /// so nothing the extension writes can move the count. Only the identifier is retained
        /// from each item: holding 10,000 `NSFileProviderItem`s to count them would make the
        /// witness the memory problem it exists to measure.
        private final class Collector: NSObject, NSFileProviderEnumerationObserver, @unchecked
            Sendable
        {
            let scope: Set<String>
            private(set) var matched: Set<String> = []
            private var continuation: CheckedContinuation<Void, Error>?
            private var enumerator: (any NSFileProviderEnumerator)?
            private let lock = NSLock()

            init(scope: Set<String>) {
                self.scope = scope
                super.init()
            }

            func drain(_ enumerator: any NSFileProviderEnumerator) async throws {
                self.enumerator = enumerator
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, Error>) in
                    lock.withLock { self.continuation = continuation }
                    // The header is explicit for this enumerator: pass `NSData new` as the starting
                    // page, and the sorting page constants do not influence its order.
                    enumerator.enumerateItems(for: self, startingAt: NSFileProviderPage(Data()))
                }
            }

            func didEnumerate(_ updatedItems: [any NSFileProviderItemProtocol]) {
                lock.withLock {
                    for item in updatedItems where scope.contains(item.itemIdentifier.rawValue) {
                        matched.insert(item.itemIdentifier.rawValue)
                    }
                }
            }

            func finishEnumerating(upTo nextPage: NSFileProviderPage?) {
                if let nextPage {
                    enumerator?.enumerateItems(for: self, startingAt: nextPage)
                    return
                }
                resume(with: nil)
            }

            func finishEnumeratingWithError(_ error: any Error) {
                resume(with: error)
            }

            private func resume(with error: (any Error)?) {
                let pending = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                    let existing = continuation
                    continuation = nil
                    return existing
                }
                guard let pending else { return }
                if let error {
                    pending.resume(throwing: error)
                } else {
                    pending.resume()
                }
            }
        }
    }

#endif
