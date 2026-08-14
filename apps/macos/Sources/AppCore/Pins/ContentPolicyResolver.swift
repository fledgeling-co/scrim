#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// Which of R5's three cases an item is. The whole of the retention half's decision surface.
    public enum PinPolicyRole: String, Sendable, Equatable, CaseIterable {
        /// The domain's own root container.
        case domainRoot
        /// An item the user pinned. The only case that answers eagerly.
        case pinRoot
        /// Everything else — a descendant of a pin root included.
        case other
    }

    /// R5 — the content policy an item answers, as one pure function over three cases.
    ///
    /// **This is the entire retention mechanism.** `NSFileProviderItem.h` on the eager policy:
    /// *"Download this item eagerly … Keep downloading remote updates eagerly. Prevent eviction on
    /// low disk pressure and other triggers."* The old route is gone —
    /// `NSFileProviderItemCapabilitiesAllowsEvicting` is `API_DEPRECATED("use
    /// NSFileProviderContentPolicy instead", macos(11.0, 13.0))` — so nothing else makes a subtree
    /// non-evictable.
    ///
    /// `contentPolicy` is a **read-only** property on the item protocol; there is no setter
    /// anywhere in the framework. A pin is therefore expressed by what our item objects *answer*,
    /// which makes pinning a store write plus a republication rather than an API call.
    ///
    /// **A descendant is never written individually.** `.inherited` is documented as "the default
    /// policy on every item other than the root", and the resolution is nearest-ancestor-wins in
    /// the framework — `NSFileProviderItem.h` gives `inheritedUserInfo` and `resolvedUserInfo` the
    /// same shape. Marking descendants would make pinning a 10,000-child folder a 10,000-item
    /// metadata burst for a decision the system already makes, which is why this function takes a
    /// role and not a subtree.
    public enum ContentPolicyResolver {
        public static func policy(for role: PinPolicyRole) -> NSFileProviderContentPolicy {
            switch role {
            // The domain root is lazy: eager at the root would mean "download this Google Drive",
            // which is the opposite of the product.
            case .domainRoot: return .downloadLazily
            case .pinRoot: return .downloadEagerlyAndKeepDownloaded
            case .other: return .inherited
            }
        }

        /// The role of one item, from the two facts that decide it.
        public static func role(isDomainRoot: Bool, isPinRoot: Bool) -> PinPolicyRole {
            if isDomainRoot { return .domainRoot }
            return isPinRoot ? .pinRoot : .other
        }

        public static func policy(
            isDomainRoot: Bool,
            isPinRoot: Bool
        ) -> NSFileProviderContentPolicy {
            policy(for: role(isDomainRoot: isDomainRoot, isPinRoot: isPinRoot))
        }
    }
#endif
