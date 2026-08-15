import Foundation

/// The decoration categories macOS draws, and where (`NSFileProviderItemDecoration.h`).
///
/// **Only the first decoration in each category is displayed.** That is a framework limit, not a
/// preference, and it is why `DecorationResolver` has to pick a winner before anything is
/// returned rather than handing the system a list and hoping.
public enum DecorationCategory: String, CaseIterable, Sendable {
    /// On top of the icon. An image, looked up from the `BadgeImageType` UTI.
    case badge = "Badge"
    /// Adjacent to the icon. **A string, taken from the `Label` key** — not an image. Apple's
    /// published web page calls this a badge image and contradicts the shipping header in the
    /// same SDK; the compiled header is the contract.
    case sharing = "Sharing"
    /// Embossed on the folder icon, folders only. Not declared this release (spec clause 2,
    /// Q3) — no state needs a third slot.
    case folderBadge = "FolderBadge"
}

/// One declared decoration, as data.
///
/// The three entries share a plist array and share nothing else, so this is deliberately not one
/// shape with a category field and an optional everything: a `Badge` has a badge UTI and a
/// `Sharing` cannot have one. `badgeImageType` is nil exactly when the category takes no image,
/// and AC5 asserts that correspondence against the shipped file rather than against this type.
public struct DecorationDeclaration: Equatable, Sendable {
    /// The value the item returns from `decorations`, and the plist's `Identifier`.
    public let identifier: String
    public let category: DecorationCategory
    /// The plist's `Label` **and** `LocalizedTitle`, which carry the same literal.
    ///
    /// The header's key table names `Label`, and says: *"regardless of the dictionary key used
    /// for the visual decoration, the Label key will be used for mouse over / voice over."*
    /// Apple's own XML example in the same header uses `LocalizedTitle`. Two first-party sources
    /// disagree, one of them is the VoiceOver string, and shipping both costs a line — so both
    /// ship, on every entry. A literal, never `NSStringFormat` over `item.userInfo.*`: the header
    /// does not document what a missing key renders as, and both failure modes (an empty title, a
    /// dropped decoration) are unacceptable (spec Q4).
    public let title: String
    /// The exported UTI whose icon macOS looks up. Nil for `Sharing`, which renders as a string.
    public let badgeImageType: String?

    public init(
        identifier: String,
        category: DecorationCategory,
        title: String,
        badgeImageType: String?
    ) {
        self.identifier = identifier
        self.category = category
        self.title = title
        self.badgeImageType = badgeImageType
    }
}

/// What the extension declares, in one place.
///
/// This is the resolver's alphabet: the identifiers it may emit are read from here, and AC6
/// asserts that set against the identifiers in the **shipped plist** — so the resolver and the
/// declaration cannot drift into agreeing with each other while disagreeing with the bundle.
///
/// Every string visible to the user is about the user's Drive and this Mac, never about our sync
/// engine (`DESIGN.md`, Writing).
public enum ShippedDecorations {
    public static let bundleIdentifier = "scrim.fledgeling.app.fileprovider"

    /// The item is in the durable pin set, so it is held on this Mac and macOS will not evict it.
    public static let keptOffline = DecorationDeclaration(
        identifier: "\(bundleIdentifier).keptOffline",
        category: .badge,
        title: "Kept offline",
        badgeImageType: "\(bundleIdentifier).decoration.keptOffline"
    )

    /// Durable, user-actionable failure on this item. Three causes, never four — see
    /// `AttentionCause`.
    public static let needsAttention = DecorationDeclaration(
        identifier: "\(bundleIdentifier).needsAttention",
        category: .badge,
        title: "Needs attention",
        badgeImageType: "\(bundleIdentifier).decoration.needsAttention"
    )

    /// Shared *by* the signed-in user, not *with* them (spec A3). No badge UTI: `Sharing` is a
    /// string taken from `Label`.
    public static let shared = DecorationDeclaration(
        identifier: "\(bundleIdentifier).shared",
        category: .sharing,
        title: "Shared with others",
        badgeImageType: nil
    )

    public static let all: [DecorationDeclaration] = [keptOffline, needsAttention, shared]

    /// The UTI every badge artwork type must conform to for macOS to look its icon up at all
    /// (`NSFileProviderItemDecoration.h`). A UTI that does not conform, or that is declared in the
    /// host app rather than in the extension, produces no badge and no error (spec R4).
    public static let badgeConformsTo = "com.apple.icon-decoration.badge"

    /// Every identifier that may appear in an item's `decorations` array.
    public static var identifiers: Set<String> { Set(all.map(\.identifier)) }

    public static func declaration(for identifier: String) -> DecorationDeclaration? {
        all.first { $0.identifier == identifier }
    }
}
