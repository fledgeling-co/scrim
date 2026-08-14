import Foundation
import SyncStore

/// Which state a member starts in, from the item row alone.
///
/// It is a separate type from the fill because the classification is the one part of discovery
/// that is pure: a folder's children are not known, a Workspace-native document has no file to
/// download, and everything else is a blob waiting for a request.
public enum FillClassifier {
    /// The state a newly discovered member takes.
    ///
    /// A nil row means the item is not in our catalogue yet — which is a real state during
    /// discovery, not an error — and `pendingEnumeration` is the honest "we do not know what this
    /// needs yet". The next pass reclassifies it once the row exists.
    public static func initialState(for row: Item?) -> PinMembershipState {
        guard let row else { return .pendingEnumeration }
        if row.mimeType == DriveMimeType.folder { return .pendingEnumeration }
        // R20 — a Google Doc is not a failure and not a download. It leaves **both** sides of the
        // completion fraction; counting it in the denominator would make any folder containing one
        // permanently incomplete, which a user reads as a broken pin.
        if isWorkspaceNative(row) { return .skippedWorkspaceDoc }
        return .pendingDownload
    }

    /// Where a row sitting in `pendingEnumeration` should actually be, now that its item row
    /// exists. Nil means "leave it": a folder belongs in `pendingEnumeration` until it is asked
    /// for.
    public static func reclassification(of state: PinMembershipState, row: Item?)
        -> PinMembershipState?
    {
        guard state == .pendingEnumeration, let row else { return nil }
        let target = initialState(for: row)
        return target == .pendingEnumeration ? nil : target
    }

    /// Read from the row's `mimeType` rather than from `isWorkspaceDoc`, so an item written by an
    /// older enumeration that never set the flag is still recognised — the same reasoning
    /// `EnumeratedItem.workspaceKind` uses.
    public static func isWorkspaceNative(_ row: Item) -> Bool {
        row.mimeType.hasPrefix(DriveMimeType.workspacePrefix)
            && row.mimeType != DriveMimeType.folder
            && !row.isShortcut
    }

    public static func isFolder(_ row: Item) -> Bool { row.mimeType == DriveMimeType.folder }
}
