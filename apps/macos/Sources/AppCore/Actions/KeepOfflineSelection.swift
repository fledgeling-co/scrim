#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// One selected item, as much of it as Keep Offline needs to decide.
    ///
    /// Filenames are carried because R11's sheet names the docs it skipped — "no download
    /// happened" is a fact about a handler that does nothing at all as much as about one that
    /// correctly declined, and the names are what tell them apart.
    public struct SelectionEntry: Sendable, Equatable {
        public let identifier: NSFileProviderItemIdentifier
        public let filename: String
        public let isWorkspaceDoc: Bool
        /// Covered by a pin — its own, or an ancestor's. The framework's `resolvedUserInfo`
        /// answers this for the menu; the handler reads the same fact from the store.
        public let isPinned: Bool
        /// Known size, where one is known. Nil for a folder, whose subtree total is a recursive
        /// figure this feature does not compute (A4).
        public let byteCount: Int64?

        public init(
            identifier: NSFileProviderItemIdentifier,
            filename: String,
            isWorkspaceDoc: Bool,
            isPinned: Bool,
            byteCount: Int64? = nil
        ) {
            self.identifier = identifier
            self.filename = filename
            self.isWorkspaceDoc = isWorkspaceDoc
            self.isPinned = isPinned
            self.byteCount = byteCount
        }
    }

    /// A Keep Offline selection, split into what can be pinned and what cannot.
    ///
    /// R18 — an action appears when *any* item matches, so a handler always has to tolerate items
    /// in the selection that do not. Three outcomes rather than two, because "already pinned" and
    /// "cannot be pinned" mean different things to the user and only one of them is worth saying.
    public struct KeepOfflineSelection: Sendable, Equatable {
        /// Blob items not already covered by a pin. The only ones anything is scheduled for.
        public let pinnable: [SelectionEntry]
        /// Workspace docs. A Google Doc has no `md5Checksum`, no `headRevisionId` and no file to
        /// download; `files.export` is a capped conversion, not the same object. R11 explains this
        /// rather than hiding the action, because an absent menu item teaches nothing.
        public let skippedWorkspaceDocs: [SelectionEntry]
        /// Already covered. Nothing to do and nothing to explain.
        public let alreadyCovered: [SelectionEntry]

        public var skippedDocumentNames: [String] { skippedWorkspaceDocs.map(\.filename) }

        /// True when there is nothing to schedule — every item was a doc or already pinned.
        public var hasNothingToSchedule: Bool { pinnable.isEmpty }

        public static func split(_ entries: [SelectionEntry]) -> KeepOfflineSelection {
            var pinnable: [SelectionEntry] = []
            var docs: [SelectionEntry] = []
            var covered: [SelectionEntry] = []
            for entry in entries {
                // Pin state is checked first: a Workspace doc inside a pinned folder is still a
                // doc, but a doc the user has *already* been told about should not be explained
                // twice, and the covered bucket says nothing.
                if entry.isWorkspaceDoc {
                    docs.append(entry)
                } else if entry.isPinned {
                    covered.append(entry)
                } else {
                    pinnable.append(entry)
                }
            }
            return KeepOfflineSelection(
                pinnable: pinnable,
                skippedWorkspaceDocs: docs,
                alreadyCovered: covered
            )
        }
    }
#endif
