#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// Clause 12's two gates, in one place, plus the `userInfo` key clause 16's predicate reads.
    ///
    /// **Two gates, not one.** An earlier draft relied on the POSIX bit alone, which left "a write
    /// nonetheless reaches the extension" as the *common* path rather than the Terminal edge case
    /// clause 12 is written for:
    ///
    /// - (a) `capabilities` omit `.allowsWriting` — and therefore `.allowsAddingSubItems`.
    ///   Capabilities "control the list of actions that the UI will allow"
    ///   (`NSFileProviderItem.h`), so this is what actually stops the write.
    /// - (b) `fileSystemFlags` omit `.userWritable` — the POSIX bit, and on its own only that.
    ///
    /// What survives is everything a link *should* support: reading, renaming, reparenting,
    /// trashing and deleting. Rename and move of a stub are not content writes and go through
    /// SCR-0007 normally; trashing one trashes the Drive document.
    public enum WorkspaceItemShape {
        /// Clause 12a. Reading ∪ Renaming ∪ Reparenting ∪ Trashing ∪ Deleting, and nothing else.
        public static let capabilities: NSFileProviderItemCapabilities = [
            .allowsReading, .allowsRenaming, .allowsReparenting, .allowsTrashing, .allowsDeleting,
        ]

        /// Clause 12b and clause 7. Readable, not writable, and the extension hidden so Finder
        /// shows "Quarterly plan" rather than "Quarterly plan.gdoc".
        public static let fileSystemFlags: NSFileProviderFileSystemFlags = [
            .userReadable, .pathExtensionHidden,
        ]

        /// The eighth `app.scrim.*` `userInfo` key (SCR-0010 R6, reopened to this spec's
        /// dictionary). The namespace matters: SCR-0010's A5 predicate-quoting rule can only quote
        /// `app.scrim.*`, and an earlier draft used `scrim.fledgeling.app.canExport`, which no predicate
        /// there can name.
        public static let canExportKey = "app.scrim.canExport"

        /// Clause 16 — resolved *ahead* of the menu, because a File Provider activation rule is a
        /// static `NSPredicate` in `Info.plist` and cannot call an API at menu time. The value is
        /// published onto the item at enumeration from the account's stored `about.get`
        /// `exportFormats` set.
        public static func userInfo(canExport: Bool) -> [AnyHashable: Any] {
            [canExportKey: NSNumber(value: canExport)]
        }
    }
#endif
