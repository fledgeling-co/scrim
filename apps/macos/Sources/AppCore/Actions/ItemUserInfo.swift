import Foundation

/// The `userInfo` keys the activation rules read (R6), and the only place any of them is spelled.
///
/// **`app.scrim.isPinned.inherited` is the framework's inheritance mechanism, not ours.** Any key
/// ending in `.inherited` is visible to an item's descendants through `inheritedUserInfo`, and
/// `resolvedUserInfo` merges an item's own `.inherited` keys with its ancestors' — nearest
/// ancestor wins, so a subfolder can override. Publishing a flattened "this item or an ancestor is
/// pinned" bit instead would mean republishing every descendant when a folder is pinned: a
/// 10,000-child folder would become a 10,000-item metadata burst to compute something the system
/// already derives.
///
/// Every value is a `Bool`. `userInfo` rides on every enumerated item, so at 100k items seven keys
/// is already a size cost with no documented ceiling (R-d) — the `webViewLink` the link actions
/// need lives in the store row instead (R9).
public enum ItemUserInfoKey {
    /// Published on pin **roots** only; descendants read it through `resolvedUserInfo`.
    public static let isPinned = "app.scrim.isPinned.inherited"
    public static let isWorkspaceDoc = "app.scrim.isWorkspaceDoc"
    public static let hasLocalContent = "app.scrim.hasLocalContent"
    public static let hasConflict = "app.scrim.hasConflict"
    public static let hasFailedItems = "app.scrim.hasFailedItems"
    public static let needsPinPreflight = "app.scrim.needsPinPreflight"
    public static let canExport = "app.scrim.canExport"

    /// Every key this feature publishes, for the drift check.
    public static let all: [String] = [
        isPinned, isWorkspaceDoc, hasLocalContent, hasConflict, hasFailedItems,
        needsPinPreflight, canExport,
    ]

    /// A5 — the namespace predicates quote. `scrim.fledgeling.app.*` was the other candidate and is
    /// rejected: SCR-0011 clause 16 used it and the two specs could not both be right.
    public static let namespace = "app.scrim."
}

/// The per-item inputs the `userInfo` dictionary is derived from (R7 — from the durable store,
/// never from in-memory extension state, so they survive a relaunch).
public struct ItemActionState: Sendable, Equatable {
    /// This item carries an explicit pin. **Never published as a key of its own** — R6 dropped
    /// `app.scrim.isPinRoot` because no rule reads it — it decides whether the `.inherited` key is
    /// emitted at all, which is what makes the framework's descent do the work.
    public var isPinRoot: Bool
    public var isWorkspaceDoc: Bool
    public var hasLocalContent: Bool
    public var hasConflict: Bool
    /// True on an item with a non-terminal failed transfer, **or** on a folder with at least one
    /// such descendant (R13 — the mock's folder specimen).
    public var hasFailedItems: Bool
    /// R8 — set on a folder whose recursive pinnable size or item count crosses A3's warn
    /// thresholds. A cheap per-folder hint, never the gate: R26's multi-item selection sets it on
    /// nothing and still has to be pre-flighted.
    public var needsPinPreflight: Bool
    /// R16 — `isWorkspaceDoc` **and** the account's cached `exportFormats` reporting at least one
    /// target for that MIME type. Not a synonym for `isWorkspaceDoc`: a Workspace type with an
    /// empty format row still matches that and Drive cannot export it.
    public var canExport: Bool

    public init(
        isPinRoot: Bool = false,
        isWorkspaceDoc: Bool = false,
        hasLocalContent: Bool = false,
        hasConflict: Bool = false,
        hasFailedItems: Bool = false,
        needsPinPreflight: Bool = false,
        canExport: Bool = false
    ) {
        self.isPinRoot = isPinRoot
        self.isWorkspaceDoc = isWorkspaceDoc
        self.hasLocalContent = hasLocalContent
        self.hasConflict = hasConflict
        self.hasFailedItems = hasFailedItems
        self.needsPinPreflight = needsPinPreflight
        self.canExport = canExport
    }
}

public enum ItemUserInfo {
    /// The dictionary an enumerated item publishes.
    ///
    /// The pin key is **omitted** rather than written `false` on an item that is not a pin root,
    /// which is what lets the framework's nearest-ancestor merge answer for descendants. Every
    /// rule reading it is written `!= YES` (`ActivationRule`), so an omitted key and an explicit
    /// `false` mean the same thing to the menu — deliberately, because "not pinned" and "no pin
    /// engine has reached this item yet" are the same answer to "can this be pinned".
    public static func build(_ state: ItemActionState) -> [String: Any] {
        var info: [String: Any] = [
            ItemUserInfoKey.isWorkspaceDoc: state.isWorkspaceDoc,
            ItemUserInfoKey.hasLocalContent: state.hasLocalContent,
            ItemUserInfoKey.hasConflict: state.hasConflict,
            ItemUserInfoKey.hasFailedItems: state.hasFailedItems,
            ItemUserInfoKey.needsPinPreflight: state.needsPinPreflight,
            ItemUserInfoKey.canExport: state.canExport,
        ]
        if state.isPinRoot {
            info[ItemUserInfoKey.isPinned] = true
        }
        return info
    }
}
