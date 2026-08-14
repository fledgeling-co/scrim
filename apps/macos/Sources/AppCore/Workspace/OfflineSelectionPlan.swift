import Foundation
import SyncStore

/// One Workspace-native item a Keep Offline request will not download, and why the user is told.
public struct SkippedWorkspaceItem: Sendable, Equatable {
    public let fileId: String
    /// The Drive name, without the stub extension — what Finder shows and what the report names.
    public let displayName: String
    public let kind: WorkspaceKind

    public init(fileId: String, displayName: String, kind: WorkspaceKind) {
        self.fileId = fileId
        self.displayName = displayName
        self.kind = kind
    }
}

/// Clauses 8, 13 and 15 — what a Keep Offline request actually covers once the Workspace-native
/// members are taken out of it.
///
/// **This is the only part of Keep Offline this feature computes.** SCR-0010 owns the menu and its
/// predicate (`app.scrim.isPinned != YES`, which includes Workspace docs and explicitly overrides
/// this spec's earlier reading), and SCR-0010 R11 owns the explanation sheet. What lands here is
/// the arithmetic: which members download, which are named as skipped, and the byte total the
/// pre-flight is allowed to quote.
///
/// **Keep Offline is offered on a Workspace-only selection and downloads nothing.** An earlier
/// draft had the predicate match nothing so the action vanished. `DESIGN.md` forbids implying a
/// Google Doc is a file you can edit offline — but a menu item that silently disappears teaches
/// the user nothing about why, where naming the reason at the moment they ask for it is the house
/// voice. So a Workspace-only plan is not an empty plan: it is a plan with zero downloads and
/// something to say, and `isExplanationOnly` is what the caller branches on.
public struct OfflineSelectionPlan: Sendable, Equatable {
    /// The members that will actually be fetched, in the order they were offered.
    public let downloadable: [Item]
    /// Clause 13/15 — named, not counted away.
    public let skipped: [SkippedWorkspaceItem]
    /// Clause 8 — the pre-flight total, over the downloadable members **only**. A Workspace stub's
    /// `documentSize` is the byte length of a JSON link; adding it to a download estimate would be
    /// a number about our own file format rather than about the user's Drive.
    public let byteTotal: Int64

    public init(downloadable: [Item], skipped: [SkippedWorkspaceItem], byteTotal: Int64) {
        self.downloadable = downloadable
        self.skipped = skipped
        self.byteTotal = byteTotal
    }

    /// True when there is nothing to download and something to explain — clause 13's
    /// Workspace-only selection. The invocation issues zero `fetchContents` and ends in
    /// `completeRequest()` after SCR-0010 R11's sheet.
    public var isExplanationOnly: Bool {
        downloadable.isEmpty && !skipped.isEmpty
    }

    public var skippedCount: Int { skipped.count }

    /// Clause 13's rule, over a selection or a folder's descendants — the same arithmetic, which
    /// is why clause 15 needs no second function.
    ///
    /// Classification is read from the row's `mimeType` rather than from `isWorkspaceDoc`: the
    /// flag is written by the mapping from exactly this function's input, and a plan that trusted
    /// the flag would silently pass a row whose flag was never set by an older enumeration.
    public static func plan(for items: [Item]) -> OfflineSelectionPlan {
        var downloadable: [Item] = []
        var skipped: [SkippedWorkspaceItem] = []
        var total: Int64 = 0

        for item in items {
            if let kind = WorkspaceKind.kind(forMimeType: item.mimeType) {
                skipped.append(
                    SkippedWorkspaceItem(
                        fileId: item.fileId,
                        displayName: displayName(of: item, kind: kind),
                        kind: kind
                    )
                )
                continue
            }
            downloadable.append(item)
            total += item.remoteSize ?? 0
        }

        return OfflineSelectionPlan(
            downloadable: downloadable,
            skipped: skipped,
            byteTotal: total
        )
    }

    /// The emitted filename carries the stub extension (clause 4) and Finder hides it (clause 7),
    /// so a report that quoted the row's name verbatim would show "Quarterly plan.gdoc" in copy
    /// where Finder shows "Quarterly plan".
    static func displayName(of item: Item, kind: WorkspaceKind) -> String {
        let suffix = ".\(kind.fileExtension)"
        guard item.name.lowercased().hasSuffix(suffix) else { return item.name }
        return String(item.name.dropLast(suffix.count))
    }
}
