import Foundation

/// Everything the resolver is allowed to see.
///
/// A struct rather than an item, so the resolution is a pure function of durable state (clause 6)
/// and a test can vary one field at a time. Three fields decide the answer; the other three are
/// present **only** so AC6 can vary them and prove they change nothing.
public struct DecorationInput: Equatable, Sendable {
    /// The item is in the durable pin set — pinned directly, or inheriting from a pinned ancestor
    /// (clause 10). Never "it happens to be materialized".
    public let isPinned: Bool
    /// Durable, user-actionable failure on this item (clause 8), or nil.
    public let attention: AttentionCause?
    /// Shared **by** the signed-in user (clause 12 / A3): Drive's `shared && ownedByMe`. An item
    /// shared *with* the user does not badge — that would light up most of a corporate Drive and
    /// carry no action.
    public let isSharedByMe: Bool

    /// Live on a replicated extension and returned by the item, and deliberately not inputs to
    /// any decision here: clause 5 keeps the one `Badge` slot for a state the system does not
    /// already draw. AC6 varies them across every combination and requires an empty array.
    public let isUploading: Bool
    public let isUploaded: Bool
    /// The system holds local bytes. **Not** a reason for the kept-offline badge: kept-offline is
    /// a promise the user made, materialization is a cache macOS may drop at any moment.
    public let isMaterialized: Bool

    public init(
        isPinned: Bool = false,
        attention: AttentionCause? = nil,
        isSharedByMe: Bool = false,
        isUploading: Bool = false,
        isUploaded: Bool = false,
        isMaterialized: Bool = false
    ) {
        self.isPinned = isPinned
        self.attention = attention
        self.isSharedByMe = isSharedByMe
        self.isUploading = isUploading
        self.isUploaded = isUploaded
        self.isMaterialized = isMaterialized
    }
}

// `isDownloaded` / `isDownloading` are deliberately absent rather than present-and-ignored.
// Verbatim from `NSFileProviderItem.h`: "When using NSFileProviderReplicatedExtension, downloaded
// and downloading are ignored, as they can be inferred from the result of calls to
// fetchContentsForItemWithIdentifier". A field the system ignores is not an input a resolver can
// be tested against — varying it would prove nothing, in either direction.
