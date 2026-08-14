import Foundation

/// One `userInfo` comparison inside an activation rule.
///
/// **There is deliberately no `== NO` case, and that omission is the feature.** A `userInfo` key
/// that was never published reads as nil in the predicate, and `nil == NO` evaluates *false* —
/// verified on this toolchain, 2026-08-15, against `NSPredicate.evaluate(with:)` over a synthetic
/// `fileproviderItems` dictionary. So a rule written `isPinned == NO` hides Keep Offline on every
/// item whose key has not been written, which is every item until the pin engine ships and every
/// item it has not reached afterwards. The failure is silent: a correct predicate, a correct
/// action, an empty menu. `!= YES` treats absent and false alike, which is the intended reading of
/// "not currently pinned".
///
/// Making that unrepresentable rather than documented is why rules are built from this type
/// instead of hand-written strings.
public enum ItemTest: Sendable, Equatable {
    /// The key is present and true.
    case isTrue(key: String, scope: UserInfoScope = .own)
    /// The key is false **or absent**.
    case isNotTrue(key: String, scope: UserInfoScope = .own)
    /// At least one of the tests holds for the same item.
    indirect case either(ItemTest, ItemTest)

    /// Which of the header's three context keys the comparison reads.
    public enum UserInfoScope: String, Sendable, Equatable {
        /// The item's own dictionary.
        case own = "userInfo"
        /// The item's own `.inherited` keys merged with its ancestors', nearest ancestor winning.
        /// The only scope that can answer "is this item covered by a pin on some parent".
        case resolved = "resolvedUserInfo"
    }

    /// The predicate fragment, with the key quoted because it contains dots (A5).
    ///
    /// A quoted dotted key path resolves — including the three-segment `.inherited` form —
    /// verified on this toolchain before anything else in this feature was written, because the
    /// fallback if it had not was renaming every key.
    public var format: String {
        switch self {
        case let .isTrue(key, scope):
            return #"$fileproviderItem.\#(scope.rawValue)."\#(key)" == YES"#
        case let .isNotTrue(key, scope):
            return #"$fileproviderItem.\#(scope.rawValue)."\#(key)" != YES"#
        case let .either(lhs, rhs):
            return "(\(lhs.format) OR \(rhs.format))"
        }
    }
}

/// An `NSExtensionFileProviderActionActivationRule` (R2, R3).
///
/// R2: no action ships without one — an action with no predicate never appears in the menu at all,
/// which is the framework behaviour most likely to be mistaken for a build problem. R3: rules test
/// `userInfo` keys only and never the path or filename, because item identity is the Drive
/// `fileId` and File Provider compares filenames case-insensitively while Drive does not. That
/// second half is a Scrim rule rather than a framework restriction, and it is enforced by this
/// type having no way to express a path.
public enum ActivationRule: Sendable, Equatable {
    /// R2's "always show" spelling. The literal string the framework documents.
    case always
    /// R18 — the action appears when *any* selected item satisfies the test, and its handler
    /// tolerates the ones that do not.
    case anyItem(ItemTest)

    public var format: String {
        switch self {
        case .always:
            return "TRUEPREDICATE"
        case let .anyItem(test):
            return "SUBQUERY(fileproviderItems, $fileproviderItem, \(test.format)).@count > 0"
        }
    }
}
