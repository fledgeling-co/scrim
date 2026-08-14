import Foundation

/// Which process receives an invocation (R5).
///
/// **The declaring target *is* the receiver.** There is no hand-off from a `performAction` in the
/// File Provider extension into `prepare(forAction:)` in the UI extension — the header describes
/// two independent mechanisms, not two halves of one — so where an action is declared decides
/// which code can ever run for it. That is why this is a property of the identifier rather than a
/// configuration flag.
public enum ActionReceiver: String, Sendable, CaseIterable {
    /// `performAction(identifier:onItemsWithIdentifiers:completionHandler:)`, no UI.
    case fileProviderExtension
    /// `FPUIActionExtensionViewController.prepare(forAction:itemIdentifiers:)`.
    case fileProviderUIExtension

    /// The `NSExtensionPointIdentifier` of the bundle that declares this receiver's actions.
    public var extensionPointIdentifier: String {
        switch self {
        case .fileProviderExtension: return "com.apple.fileprovider-nonui"
        case .fileProviderUIExtension: return "com.apple.fileprovider-actionsui"
        }
    }
}

/// The seven action identifiers (R1 — reverse-DNS, `app.scrim.action.*`).
///
/// An enum rather than a list of strings because every dispatch site switches over it
/// exhaustively: an action added here and wired nowhere is a compile error, where an action added
/// to a plist and wired nowhere is a menu item that does nothing.
public enum ActionIdentifier: String, CaseIterable, Sendable {
    case keepOffline = "app.scrim.action.keepOffline"
    case freeUpSpace = "app.scrim.action.freeUpSpace"
    case retryFailed = "app.scrim.action.retryFailed"
    case copyDriveLink = "app.scrim.action.copyDriveLink"
    case openInDrive = "app.scrim.action.openInDrive"
    case exportCopy = "app.scrim.action.exportCopy"
    case resolveConflict = "app.scrim.action.resolveConflict"

    /// R5, and R11 for the one that is not obvious.
    ///
    /// **Keep Offline is UI-bearing on every path**, not only the Workspace-doc one: it needs the
    /// explanation sheet on a Doc, the pre-flight on a large selection and the "not enough room"
    /// state when it will not fit. Declaring it in both targets would contradict R5's "exactly
    /// once", so it lives entirely in the UI extension and the fire-and-forget process never
    /// sees it.
    public var receiver: ActionReceiver {
        switch self {
        case .freeUpSpace, .retryFailed, .copyDriveLink:
            return .fileProviderExtension
        case .keepOffline, .openInDrive, .exportCopy, .resolveConflict:
            return .fileProviderUIExtension
        }
    }
}
