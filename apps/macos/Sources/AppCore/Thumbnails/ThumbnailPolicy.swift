import Foundation
import SyncStore

/// The decision for one identifier, before any network or disk work.
public enum ThumbnailDecision: Equatable, Sendable {
    /// R15 — Drive has no preview for this item. `(nil, nil)`, no substitute, no error.
    case noThumbnail
    /// R3 — *unknown*, not "no thumbnail". One `files.get` decides it.
    case needsMetadata
    /// A link we can try now.
    case fetch(link: String, thumbnailVersion: String?)
}

/// R3 and R4 — the pure decision over one store row.
///
/// **This is the seam where the feature previously read as complete while showing nothing.** The
/// earlier wording fired the `files.get` fallback only where an identifier had "no cached
/// metadata". But after enumeration every identifier Finder can ask about *has* a row, and
/// SCR-0005's field mask did not request the thumbnail fields — so every row had a nil link, the
/// fallback never fired, every item was "treated as having no thumbnail", and the criteria stayed
/// green over a Finder window with no previews in it at all. Deciding from a row rather than from a
/// Drive fake is what makes every later test honest.
public enum ThumbnailPolicy {
    /// The store row's verdict.
    ///
    /// - A **nil row** is `needsMetadata`: the delta may simply not have caught up.
    /// - A **nil link on an existing row** is `needsMetadata`, because Drive documents the link as
    ///   short-lived — absent means "the one we stored expired", not "there is no preview".
    /// - Only `hasThumbnail == false` decides `noThumbnail` from a row.
    public static func decide(row: Item?) -> ThumbnailDecision {
        guard let row else { return .needsMetadata }
        guard row.hasThumbnail else { return .noThumbnail }
        guard let link = row.thumbnailLink, !link.isEmpty else { return .needsMetadata }
        return .fetch(link: link, thumbnailVersion: row.thumbnailVersion)
    }

    /// The `files.get` result's verdict — **R4: presence of `thumbnailLink`, never `hasThumbnail`**.
    ///
    /// An item reporting `hasThumbnail == true` with no link is treated as having no thumbnail:
    /// Drive's own reference says `hasThumbnail` "doesn't indicate whether the requesting app has
    /// access to the thumbnail", and that to test access you "look for the presence of the
    /// thumbnailLink field". There is nothing left to try, so this is terminal rather than another
    /// round of `needsMetadata` — which would be an unbounded loop over the same answer.
    public static func decide(metadata: DriveThumbnailMetadata) -> ThumbnailDecision {
        guard let link = metadata.thumbnailLink, !link.isEmpty else { return .noThumbnail }
        return .fetch(link: link, thumbnailVersion: metadata.thumbnailVersion)
    }
}
