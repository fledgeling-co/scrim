import Foundation

/// One declared action: what the plist carries and who receives it.
public struct ActionDeclaration: Sendable, Equatable {
    public let identifier: ActionIdentifier
    /// The value of `NSExtensionFileProviderActionName` — a key resolved through the declaring
    /// target's `InfoPlist.strings`, never English in the plist body (R4).
    public let nameKey: String
    public let rule: ActivationRule

    public var receiver: ActionReceiver { identifier.receiver }

    init(_ identifier: ActionIdentifier, nameKey: String, rule: ActivationRule) {
        self.identifier = identifier
        self.nameKey = nameKey
        self.rule = rule
    }
}

/// The seven actions, in one place, in declaration order.
///
/// **This list is the source of truth and the two committed `Info.plist`s are checked against it
/// in both directions.** The menu is decided by strings in bundles the compiler never reads, and
/// every way one of those strings can be wrong is silence: a missing predicate hides the action, a
/// malformed one hides the action, a key nobody published makes the comparison nil and hides the
/// action, and the wrong plist nesting hides all seven at once. Keeping one Swift list and
/// asserting set-equality against the artifacts is the same drift check `packages/design-tokens`
/// already runs, applied to the one file in this feature the gate cannot compile.
///
/// **Declaration order groups Keep Offline away from Free Up Space** (R18). Whether the system
/// honours plist order for grouping is unverified (Q6); if it does not, the separation reduces to
/// naming and copy, which is where `DESIGN.md`'s "never styled as a pair" is really enforced.
public enum ActionCatalog {
    public static let all: [ActionDeclaration] = [
        // Pinning. First, and alone in its group.
        ActionDeclaration(
            .keepOffline,
            nameKey: "app.scrim.action.keepOffline.name",
            // R10 — offered on anything not already covered by a pin, Workspace docs included
            // (R11 shows the action and explains on invoke rather than hiding it, because an
            // absent menu item teaches nothing about why a Doc has no file to download).
            // `resolvedUserInfo` because a descendant of a pinned folder is already covered and
            // the framework, not us, is what knows that.
            rule: .anyItem(.isNotTrue(key: ItemUserInfoKey.isPinned, scope: .resolved))
        ),

        // Reclaiming space. A separate group: eviction is instant and partial, pinning is a
        // tracked commitment — they are not siblings (DESIGN.md).
        ActionDeclaration(
            .freeUpSpace,
            nameKey: "app.scrim.action.freeUpSpace.name",
            // R12 — something to reclaim: bytes on disk now, or a pin that will put them there.
            rule: .anyItem(
                .either(
                    .isTrue(key: ItemUserInfoKey.hasLocalContent),
                    .isTrue(key: ItemUserInfoKey.isPinned, scope: .resolved)
                )
            )
        ),

        // Drive itself. Always available — an item we enumerated always has a Drive page.
        ActionDeclaration(
            .copyDriveLink,
            nameKey: "app.scrim.action.copyDriveLink.name",
            rule: .always
        ),
        ActionDeclaration(
            .openInDrive,
            nameKey: "app.scrim.action.openInDrive.name",
            rule: .always
        ),
        ActionDeclaration(
            .exportCopy,
            nameKey: "app.scrim.action.exportCopy.name",
            // R16 — `canExport`, not `isWorkspaceDoc`. A Workspace type Drive reports no export
            // format for still matches `isWorkspaceDoc`, and offering a conversion that cannot
            // happen is the failure SCR-0011's own criterion could never have caught.
            rule: .anyItem(.isTrue(key: ItemUserInfoKey.canExport))
        ),

        // Repair. Present only when there is something to repair.
        ActionDeclaration(
            .retryFailed,
            nameKey: "app.scrim.action.retryFailed.name",
            rule: .anyItem(.isTrue(key: ItemUserInfoKey.hasFailedItems))
        ),
        ActionDeclaration(
            .resolveConflict,
            nameKey: "app.scrim.action.resolveConflict.name",
            rule: .anyItem(.isTrue(key: ItemUserInfoKey.hasConflict))
        ),
    ]

    public static func declarations(for receiver: ActionReceiver) -> [ActionDeclaration] {
        all.filter { $0.receiver == receiver }
    }

    public static func declaration(for identifier: ActionIdentifier) -> ActionDeclaration {
        // Force-unwrapped deliberately: `all` covering every case is asserted by AC1's catalog
        // completeness check, and a nil here would mean that assertion had been deleted.
        all.first { $0.identifier == identifier }!
    }
}
