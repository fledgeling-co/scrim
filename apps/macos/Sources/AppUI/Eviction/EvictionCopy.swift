import AppCore
import Foundation
import SyncStore

/// Clause 18 and clause 19 — every string the eviction surfaces render, resolved from the String
/// Catalog.
///
/// No view inlines a literal, for the reason `MenuBarCopy` and `ActionCopy` do not: `CopyLint`
/// runs over the catalog, so a reword that pairs "free up space" with "keep offline" in one
/// string fails the gate rather than shipping. Clause 25's rule is not stylistic — Free Up Space
/// and Keep Offline are not opposites, and copy that presents them as a pair is wrong about the
/// product.
public enum EvictionCopy {
    /// Clause 5's wording column. The reason carries the key; the words live here, so `AppCore`
    /// holds no user-facing English and a reword cannot be made in the taxonomy by accident.
    public static func reason(_ reason: EvictionReason) -> String {
        StringCatalog.string(reason.wordingKey)
    }

    /// The blocker's name, with R6's unnameable case resolved through the catalog rather than
    /// rendered as whatever the mapper put in the column.
    public static func blockerName(_ blocker: EvictionBlocker) -> String {
        blocker.displayName == EvictionErrorMapper.unnamedOffenderName
            ? StringCatalog.string(EvictionErrorMapper.unnamedOffenderName)
            : blocker.displayName
    }

    /// Clause 10 — the storage panel's own affordance, as `menubar-storage.html` names it.
    ///
    /// A separate key from the Finder menu item's `NSExtensionFileProviderActionName`: the menu
    /// entry is title-cased and terminal ("Free Up Space"), while a panel button that opens work
    /// carries the ellipsis. Sharing one key would force one of the two to be wrong.
    public static let freeUpSpaceAction = StringCatalog.string("eviction.action.freeUpSpace")

    public static let title = StringCatalog.string("eviction.result.title")
    public static let blockersHeading = StringCatalog.string("eviction.result.blockersHeading")
    public static let footnote = StringCatalog.string("eviction.result.footnote")
    public static let nothingToRemove = StringCatalog.string("eviction.result.nothingToRemove")
    /// Clause 11 — stated only when the run actually cleared a pin, which is a fact read from the
    /// record. A sentence shown unconditionally would tell users their folder stopped being kept
    /// offline on every run, including the ones that touched no pin at all.
    public static let unpinned = StringCatalog.string("eviction.result.unpinned")

    /// The headline: bytes freed against bytes considered.
    ///
    /// The "of" form is dropped when the two are equal, because "Freed 1.1 GB of 1.1 GB" reads as
    /// a shortfall that did not happen.
    public static func headline(_ run: EvictionRun) -> String {
        guard run.bytesFreed < run.bytesConsidered else {
            return StringCatalog.string(
                "eviction.result.freedAll",
                ByteFormatting.string(run.bytesFreed)
            )
        }
        return StringCatalog.string(
            "eviction.result.freed",
            ByteFormatting.string(run.bytesFreed),
            ByteFormatting.string(run.bytesConsidered)
        )
    }

    /// The subhead. Nil for a run with no blockers, so a clean run does not render a "0 files were
    /// left alone" line — the mock's subhead exists to name a shortfall, and a run without one has
    /// nothing to say there.
    public static func leftAlone(_ blockers: [EvictionBlocker]) -> String? {
        guard !blockers.isEmpty else { return nil }
        return StringCatalog.string("eviction.result.leftAlone", blockers.count)
    }

    /// Clause 7 — a capped run says it stopped, rather than presenting its partial figure as the
    /// whole answer.
    public static func capped(_ run: EvictionRun) -> String? {
        guard run.terminationReason == .capped else { return nil }
        return StringCatalog.string("eviction.result.capped", run.itemsExamined)
    }

    // MARK: - Clause 17

    public static func pinnedExceedsCeiling(pinnedBytes: Int64, ceiling: Int64) -> String {
        StringCatalog.string(
            "eviction.ceiling.pinnedExceeds",
            ByteFormatting.string(pinnedBytes),
            ByteFormatting.string(ceiling)
        )
    }

    public static let pinnedExceedsCeilingAction = StringCatalog.string(
        "eviction.ceiling.pinnedExceedsAction"
    )

    /// The strings `CopyLint` and the copy tests run over. Held here so a key added without a test
    /// is visible as an omission rather than as an absence.
    public static var auditedStrings: [String: String] {
        var values: [String: String] = [:]
        for reason in EvictionReason.allCases {
            values[reason.wordingKey] = StringCatalog.string(reason.wordingKey)
        }
        values["eviction.blocker.unnamed"] = StringCatalog.string("eviction.blocker.unnamed")
        for key in [
            "eviction.result.title", "eviction.result.blockersHeading",
            "eviction.result.footnote", "eviction.result.nothingToRemove",
            "eviction.result.unpinned", "eviction.result.freed", "eviction.result.freedAll",
            "eviction.result.leftAlone", "eviction.result.capped",
            "eviction.ceiling.pinnedExceeds", "eviction.ceiling.pinnedExceedsAction",
            "eviction.action.freeUpSpace",
        ] {
            values[key] = StringCatalog.string(key)
        }
        return values
    }
}
