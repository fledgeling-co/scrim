#if canImport(FileProvider)
    import Foundation

    /// Clause 18's reporting half.
    ///
    /// `notAuthenticated` and `serverUnreachable` stop the system retrying: it "will present an
    /// appropriate error message and back off until the next time it is signalled" (L383–384).
    /// "Signalled" means the *domain*, through `NSFileProviderManager` — so something must make
    /// that call when auth or reachability recovers, or the file stays cloud-only until a user
    /// re-opens it by hand.
    ///
    /// **Owning and emitting that signal is SCR-0018's.** What this feature owns is the set:
    /// which items stopped, and why. SCR-0005 §25 is not that signal — it resumes SCR-0005's own
    /// poll loop and re-triggers nothing here.
    public struct FetchRecoveryEntry: Sendable, Equatable {
        public let itemIdentifier: String
        public let classification: FetchErrorKind

        public init(itemIdentifier: String, classification: FetchErrorKind) {
            self.itemIdentifier = itemIdentifier
            self.classification = classification
        }
    }

    public protocol FetchRecoveryNotifying: Sendable {
        func recordRecoveryNeeded(_ entry: FetchRecoveryEntry)
    }

    /// The shipped implementation until SCR-0018 supplies a durable one. In-memory is honest
    /// about what it is: the set survives the extension process and nothing more.
    public final class InMemoryFetchRecoveryNotifier: FetchRecoveryNotifying, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [FetchRecoveryEntry] = []

        public init() {}

        public func recordRecoveryNeeded(_ entry: FetchRecoveryEntry) {
            lock.withLock { storage.append(entry) }
        }

        public var entries: [FetchRecoveryEntry] { lock.withLock { storage } }

        public func drain() -> [FetchRecoveryEntry] {
            lock.withLock {
                let current = storage
                storage.removeAll()
                return current
            }
        }
    }
#endif
