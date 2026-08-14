import AppCore
import Foundation

/// Every user-facing string the Finder action sheets render, resolved from the String Catalog.
///
/// No view inlines a literal, for the same reason `MenuBarCopy` does not: `CopyLint` runs over the
/// catalog, so a reword that pairs "free up space" with "keep offline" in one string, or claims
/// quitting the app stops sync, fails the gate rather than shipping.
public enum ActionCopy {
    // MARK: - The menu entries (R4 — the plist's name keys resolve here too)

    /// The `NSExtensionFileProviderActionName` values, keyed by identifier. `InfoPlist.strings`
    /// carries the same pairs for the menu itself; this is what any user-visible **echo** of a
    /// name uses, which is R4's fallback if the plist route turns out not to resolve on device.
    public static func actionName(_ identifier: ActionIdentifier) -> String {
        StringCatalog.string(ActionCatalog.declaration(for: identifier).nameKey)
    }

    // MARK: - Keep Offline, when there is nothing to download (R11)

    public static let workspaceDocTitle = StringCatalog.string("action.keepOffline.doc.title")
    public static let workspaceDocBody = StringCatalog.string("action.keepOffline.doc.body")

    /// Names the docs rather than counting them: "we skipped 3 files" tells the user nothing they
    /// can act on, and the name is what lets them find the one they meant.
    public static func skippedDocuments(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        return StringCatalog.string(
            "action.keepOffline.doc.skipped",
            names.map { "“\($0)”" }.joined(separator: ", ")
        )
    }

    public static func alreadyCovered(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return StringCatalog.string("action.keepOffline.alreadyCovered", count)
    }

    // MARK: - The pre-flight (R25, R28)

    /// "Keep “Field recordings” offline?" — or the unnamed form for a multi-item selection.
    public static func preflightTitle(itemName: String?) -> String {
        guard let itemName else {
            return StringCatalog.string("action.preflight.title.selection")
        }
        return StringCatalog.string("action.preflight.title.named", itemName)
    }

    /// "This downloads 2,410 files — 41.8 GB and keeps them on this Mac until you say otherwise."
    ///
    /// `isExact == false` swaps in the "at least" wording. A floor rendered as a total is a false
    /// claim in the one place this product puts a number in front of a decision.
    public static func preflightBody(itemCount: Int, byteCount: Int64, isExact: Bool) -> String {
        StringCatalog.string(
            isExact ? "action.preflight.body" : "action.preflight.body.atLeast",
            itemCount,
            ByteFormatting.string(byteCount)
        )
    }

    public static func freeSpaceAfter(_ after: Int64, of total: Int64) -> String {
        StringCatalog.string(
            "action.preflight.freeAfter",
            ByteFormatting.string(after),
            ByteFormatting.string(total)
        )
    }

    /// Sleep from the mock, restart from `DESIGN.md`'s "durable resume across a restart" — the
    /// mock alone does not support the restart half, and the restart half is the promise that
    /// distinguishes a pin from a download.
    public static let preflightResume = StringCatalog.string("action.preflight.resume")

    /// `DESIGN.md` §Writing — buttons say the outcome, never "OK".
    public static let preflightConfirm = StringCatalog.string("action.preflight.confirm")
    public static let preflightCancel = StringCatalog.string("action.cancel")
    public static let dismiss = StringCatalog.string("action.dismiss")

    // MARK: - Blocked (R28)

    public static let blockedTitle = StringCatalog.string("action.preflight.blocked.title")

    /// "This folder is 41.8 GB and there is 12 GB free. Free up space or pick a smaller folder."
    /// Names the fix rather than blaming the selection.
    public static func blockedBody(byteCount: Int64, freeNow: Int64) -> String {
        StringCatalog.string(
            "action.preflight.blocked.body",
            ByteFormatting.string(byteCount),
            ByteFormatting.string(freeNow)
        )
    }

    // MARK: - Open in Google Drive

    public static func openedInDrive(_ itemName: String) -> String {
        StringCatalog.string("action.openInDrive.opened", itemName)
    }

    // MARK: - Delegated

    /// The callee owns the sheet's contents; this is what shows while it is being handed over.
    public static func delegated(_ identifier: ActionIdentifier) -> String {
        switch identifier {
        case .exportCopy: return StringCatalog.string("action.exportCopy.preparing")
        case .resolveConflict: return StringCatalog.string("action.resolveConflict.preparing")
        default: return StringCatalog.string("action.working")
        }
    }

    public static let failureTitle = StringCatalog.string("action.failure.title")
}
