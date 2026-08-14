import Foundation

/// What Keep Offline would download, as the pin engine measures it.
///
/// **`isExact` is load-bearing.** SCR-0019 returns a floor while a subtree is still being
/// enumerated, and a floor presented as "41.8 GB" is a false claim in the one place the product
/// makes a numeric promise (R25). It never softens a block: a floor already over the threshold
/// blocks now, because the true figure can only be larger.
public struct PinnableEstimate: Sendable, Equatable {
    public var byteCount: Int64
    public var itemCount: Int
    /// False when enumeration has not finished and this is a lower bound.
    public var isExact: Bool

    public init(byteCount: Int64, itemCount: Int, isExact: Bool = true) {
        self.byteCount = byteCount
        self.itemCount = itemCount
        self.isExact = isExact
    }

    public static let empty = PinnableEstimate(byteCount: 0, itemCount: 0, isExact: true)
}

public enum PinPreflightDecision: String, Sendable, Equatable, CaseIterable {
    /// Schedule without asking.
    case proceed
    /// Ask first, with real figures.
    case warn
    /// Refuse before scheduling anything.
    case block
}

/// A3's thresholds, in one place, and the decision over them.
///
/// **Computes no figure itself.** The recursive subtree size is SCR-0019's (A4 does not define how
/// it is derived, and this spec does not either); this type only compares. Keeping the constants
/// here rather than in a predicate is what lets them change without touching a plist — R8's whole
/// reason for keeping the size test out of the activation rule.
///
/// **No fraction-of-free-disk rule** (Q1, decided): a fraction makes the same folder warn on one
/// Mac and not another, which is not something a user can reason about.
public enum PinPreflight {
    /// Warn at or above 5 GB…
    public static let warnByteThreshold: Int64 = 5_000_000_000
    /// …or at or above 2,000 items, whichever comes first.
    public static let warnItemThreshold = 2_000
    /// Block when the download would leave less than 10 GB free.
    public static let minimumFreeBytesAfterDownload: Int64 = 10_000_000_000

    /// Decimal units throughout, because that is what Drive charges in and what `about.get`
    /// reports.
    public static func decide(
        pinnable: PinnableEstimate,
        freeSpace: Int64
    ) -> PinPreflightDecision {
        // Block first: a selection that will not fit is not a selection to warn about.
        if freeSpace - pinnable.byteCount < minimumFreeBytesAfterDownload {
            return .block
        }
        // R26 — the aggregate, not any per-item flag. 3,000 individually-small files carry
        // `needsPinPreflight` on none of them and are still 60 GB.
        if pinnable.byteCount >= warnByteThreshold || pinnable.itemCount >= warnItemThreshold {
            return .warn
        }
        return .proceed
    }

    /// Free space after the download completes. Can be negative, and the view says so rather than
    /// clamping to zero — "0 B free" reads as tight, "-30 GB" reads as impossible, and the second
    /// is the true statement.
    public static func freeSpaceAfter(pinnable: PinnableEstimate, freeSpace: Int64) -> Int64 {
        freeSpace - pinnable.byteCount
    }
}
