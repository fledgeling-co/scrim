#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore
    import UniformTypeIdentifiers

    /// A store row as the system sees it.
    ///
    /// The two version components are the interesting part. `contentVersion` derives from
    /// `md5Checksum` or `headRevisionId` and **never** from Drive's `version`, because the system
    /// treats a changed `contentVersion` as "the contents have changed" and redownloads; a rename
    /// must therefore leave it byte-identical. `metadataVersion` derives from `version + name +
    /// parents + trashed` plus the capability subset, so a rename does move it.
    ///
    /// Both are 32-byte digests. `NSFileProviderItemVersion` documents that "components are
    /// limited to 128 bytes in size" and says nothing about what happens past that, so nothing
    /// here is ever a raw field.
    public final class EnumeratedItem: NSObject, NSFileProviderItem {
        private let row: Item
        private let domainIdentifier: String
        /// SCR-0006 clause 8 — on the fetch path `documentSize` must be the byte length of the
        /// **staged file**, not the row's remote size. The two agree on every path that reaches
        /// clause 16's length gate; the override exists so the item the completion handler carries
        /// describes the bytes it is handing over rather than the bytes the catalogue expected.
        private let documentSizeOverride: Int64?

        /// SCR-0009 clause 1 — the resolved decoration identifiers, as strings.
        ///
        /// Resolved by `DecorationResolver` before the item is built and stored, never computed
        /// here: resolution reads the pin set and the item's error rows, and an item that went to
        /// the store on every access would put two SQLite reads behind a property the system calls
        /// while drawing a Finder window. The conformance itself is in `Decorations/`.
        let decorationIdentifiers: [String]

        /// SCR-0011 clause 16 — the stored answer, published onto the item so the static menu
        /// predicate has something to read. False by default, which is the safe direction: Export
        /// Copy is absent rather than offered and then failing.
        private let canExport: Bool

        /// SCR-0011 clauses 23/24 — how a Drive shortcut resolved.
        ///
        /// Nil means "not resolved by this feature", and the item then keeps SCR-0005 clause 7's
        /// shape. It is an input rather than a computation because resolving costs a `files.get`,
        /// and a property the system calls while drawing a Finder window cannot make a network
        /// request.
        private let shortcutPresentation: ShortcutPresentation?

        /// SCR-0011 clause 1, derived once. Read from the row's `mimeType` rather than from
        /// `isWorkspaceDoc`, so an item written by an older enumeration that never set the flag
        /// still gets the right shape.
        private var workspaceKind: WorkspaceKind? {
            WorkspaceKind.kind(forMimeType: row.mimeType)
        }

        /// True for anything this feature represents as a link stub rather than as bytes: a
        /// Workspace-native document, and a shortcut clause 24 could not resolve into the domain.
        ///
        /// The two share a shape for a reason — both are a small JSON link on disk, and both would
        /// be lying if they reported a writable file the size of something in Drive.
        private var presentsAsStub: Bool {
            if workspaceKind != nil { return true }
            if case .linkStub = shortcutPresentation { return true }
            return false
        }

        /// The stub bytes this item stands for, or nil when it stands for real content.
        private var stubBytes: Data? {
            guard presentsAsStub else { return nil }
            if case let .linkStub(url) = shortcutPresentation {
                return WorkspaceStub.bytes(url: url, documentId: row.fileId)
            }
            return WorkspaceStub.bytes(forFileId: row.fileId, webViewLink: row.webViewLink)
        }

        /// SCR-0019 R5 — whether this item is a pin **root**, resolved from the `pins` table
        /// before the item is built.
        ///
        /// Root, not member: the eager content policy belongs to the root alone and every
        /// descendant answers `.inherited`, which the framework resolves nearest-ancestor-wins.
        /// Reading membership here would mark a 10,000-child folder's children eager one at a
        /// time, which is the per-descendant policy R5 exists to forbid.
        private let isPinRoot: Bool

        // Both parameters default, so every existing call site of either feature still compiles.
        // They arrived from two branches that merged here and are independent: the override is
        // about the bytes this item reports, the identifiers about what Finder draws on it.
        public init(
            row: Item,
            domainIdentifier: String,
            documentSizeOverride: Int64? = nil,
            decorations: [String] = [],
            canExport: Bool = false,
            shortcutPresentation: ShortcutPresentation? = nil,
            isPinRoot: Bool = false
        ) {
            self.row = row
            self.domainIdentifier = domainIdentifier
            self.documentSizeOverride = documentSizeOverride
            self.decorationIdentifiers = decorations
            self.canExport = canExport
            self.shortcutPresentation = shortcutPresentation
            self.isPinRoot = isPinRoot
            super.init()
        }

        public var itemIdentifier: NSFileProviderItemIdentifier {
            DriveItemIdentifier(
                domainIdentifier: domainIdentifier,
                driveId: row.driveId,
                fileId: row.fileId
            )
            .map { NSFileProviderItemIdentifier($0.rawValue) } ?? .rootContainer
        }

        public var parentItemIdentifier: NSFileProviderItemIdentifier {
            guard let parentId = row.parentId else { return .rootContainer }
            switch parentId {
            case EnumerationContainer.rootSentinel: return .rootContainer
            // Trashing is a re-parent, not a delete (`NSFileProviderItem.h`).
            case EnumerationContainer.trashSentinel: return .trashContainer
            default:
                return DriveItemIdentifier(
                    domainIdentifier: domainIdentifier,
                    driveId: row.driveId,
                    fileId: parentId
                )
                .map { NSFileProviderItemIdentifier($0.rawValue) } ?? .rootContainer
            }
        }

        public var filename: String { row.name }

        public var contentType: UTType {
            if row.mimeType == DriveMimeType.folder { return .folder }
            // SCR-0011 clause 23 — the symlink content type and `symlinkTargetPath` are one
            // decision. The header scopes the field to `public.symlink`, so a path set on an item
            // of any other type is ignored and produces no symlink at all.
            if case .symbolicLink = shortcutPresentation { return .symbolicLink }
            if let workspaceKind {
                // Clause 5 — an **imported** declaration, conforming to `public.data`. Built
                // through `importedAs:` rather than looked up, because the type belongs to Google
                // and may not be declared on this machine at all; `UTType(_:)` would return nil
                // there and the item would fall back to `public.data` with no Kind string.
                return UTType(importedAs: workspaceKind.typeIdentifier, conformingTo: .data)
            }
            // Clause 24 — an unresolvable shortcut is a `.glink` stub. Its Kind comes from the
            // same imported family, so Finder says "Google Drive Link" rather than "Document",
            // and it is emphatically not a symlink.
            if case .linkStub = shortcutPresentation {
                return UTType(importedAs: WorkspaceKind.other.typeIdentifier, conformingTo: .data)
            }
            if row.isShortcut, shortcutPresentation == nil { return .symbolicLink }
            if let type = UTType(mimeType: row.mimeType) { return type }
            let ext = (row.name as NSString).pathExtension
            if !ext.isEmpty, let type = UTType(filenameExtension: ext) { return type }
            return .data
        }

        /// The target of a shortcut, where the target is in-domain. A Drive shortcut carries a
        /// `targetId` rather than a path, so this is the identifier and not a filesystem path —
        /// which is all a replicated extension can supply without resolving the target's own
        /// ancestry.
        ///
        /// SCR-0011 clause 24 — where the resolution says the target is **not** in domain, this
        /// is nil and the item is a `.glink` stub. A symlink to an item the domain does not
        /// contain is a broken alias in Finder, which is a thing the user has to repair.
        public var symlinkTargetPath: String? {
            if let shortcutPresentation {
                guard case let .symbolicLink(targetFileId) = shortcutPresentation else { return nil }
                return DriveItemIdentifier(
                    domainIdentifier: domainIdentifier,
                    driveId: row.driveId,
                    fileId: targetFileId
                )?.rawValue
            }
            guard row.isShortcut, let target = row.shortcutTargetId else { return nil }
            return DriveItemIdentifier(
                domainIdentifier: domainIdentifier,
                driveId: row.driveId,
                fileId: target
            )?.rawValue
        }

        public var documentSize: NSNumber? {
            if let documentSizeOverride { return NSNumber(value: documentSizeOverride) }
            // SCR-0011 clause 8 — a stub's size is the byte length of the stub, never Drive's
            // `size`. Drive does populate `size` for editor files, but that is the document's size
            // in Drive, and reporting it here would tell Finder a 400 KB Google Doc is sitting on
            // this Mac when what is there is a 120-byte link.
            if let stubBytes { return NSNumber(value: Int64(stubBytes.count)) }
            return row.remoteSize.map { NSNumber(value: $0) }
        }

        public var contentModificationDate: Date? { row.remoteModifiedAt }

        /// Both components come straight from the row, as bytes, with **no second derivation
        /// here**. The mapping that wrote the row is the only place either is computed: recomputing
        /// `metadataVersion` at emit time would have to work from the canonical parent and no
        /// capabilities, which are not the inputs clause 5 names, and the emitted value would
        /// quietly differ from the one the delta wrote. AC18 asserts on exactly these bytes.
        ///
        /// Each component is a 32-byte digest, inside `NSFileProviderItemVersion`'s documented
        /// 128-byte limit.
        public var itemVersion: NSFileProviderItemVersion {
            NSFileProviderItemVersion(
                contentVersion: Data(hex: row.contentVersion) ?? Data(row.contentVersion.utf8),
                metadataVersion: Data(hex: row.metadataVersion) ?? Data(row.metadataVersion.utf8)
            )
        }

        public var capabilities: NSFileProviderItemCapabilities {
            // SCR-0011 clause 12a — a stub omits `.allowsWriting`, and therefore
            // `.allowsAddingSubItems`. Capabilities "control the list of actions that the UI will
            // allow" (`NSFileProviderItem.h`), so this is what actually stops the write; the POSIX
            // bit below is the second gate, not the only one.
            if presentsAsStub { return WorkspaceItemShape.capabilities }
            return row.mimeType == DriveMimeType.folder
                ? [.allowsReading, .allowsContentEnumerating, .allowsRenaming, .allowsReparenting]
                : [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsDeleting]
        }

        /// SCR-0011 clause 12b and clause 7.
        ///
        /// The non-stub answer is the POSIX shape this product has always implied — readable and
        /// writable, never executable. It is written out rather than left to the framework's
        /// default because leaving one branch implicit is how the two would drift.
        public var fileSystemFlags: NSFileProviderFileSystemFlags {
            presentsAsStub
                ? WorkspaceItemShape.fileSystemFlags
                : [.userReadable, .userWritable]
        }

        // SCR-0011 clause 16's `app.scrim.canExport` is NOT a second `userInfo` property. It is
        // the eighth key of SCR-0010's dictionary, and `ItemUserInfo` already declares it and
        // `ItemActionState` already carries the field — SCR-0010's spec named it as the key "the
        // old closed set forbade". Two `userInfo` properties on one item is a redeclaration, and
        // whichever won would have silently dropped the other feature's keys.

        // There is deliberately no `isTrashed` here: `NSFileProviderItem` marks that property
        // unavailable, and the trashed state is carried by `parentItemIdentifier` becoming
        // `.trashContainer` — which is the mechanism the header documents and the reason a trash
        // reports through `didUpdate` rather than `didDeleteItems`.

        /// SCR-0010 R6 — the state the Finder action predicates read.
        ///
        /// **This is what makes the menu appear at all.** An activation rule that names a key
        /// nobody published compares against nil, and every rule in `ActionCatalog` is written so
        /// that nil means "not yet" rather than "hide the action" — but a rule testing
        /// `hasLocalContent == YES` on an item publishing no dictionary really does hide Free Up
        /// Space, correctly, and would hide it just as silently if this property were missing.
        ///
        /// Only the two facts the row itself carries are true today. The other four are owned by
        /// features that have not shipped — conflicts (SCR-0017), failed transfers (SCR-0007),
        /// pin roots and the pre-flight hint (SCR-0019), export formats (SCR-0011) — and each is
        /// published `false`, which is the honest answer: this build has no conflicts to resolve
        /// and no pin set to be covered by. Wiring them is a change to what is passed in here,
        /// not to this file.
        ///
        /// R-d — booleans only, no strings and no nested payloads: this dictionary rides on every
        /// enumerated item, and at 100k items there is no documented size ceiling.
        public var userInfo: [AnyHashable: Any]? {
            ItemUserInfo.build(actionState)
        }

        /// SCR-0019 R5 — the retention half, and the only mechanism there is for it.
        ///
        /// `NSFileProviderItem.h` on the eager policy: *"Download this item eagerly … Prevent
        /// eviction on low disk pressure and other triggers."* The old route,
        /// `NSFileProviderItemCapabilitiesAllowsEvicting`, is
        /// `API_DEPRECATED("use NSFileProviderContentPolicy instead", macos(11.0, 13.0))`, so this
        /// property is what makes a pinned subtree non-evictable at all.
        ///
        /// The property is **read-only** on the protocol — there is no setter anywhere in the
        /// framework — which is why pinning is a store write plus a working-set signal rather than
        /// an API call, and why an item outside the working set has no channel by which its
        /// changed policy reaches the system (R7).
        ///
        /// The resolution is nearest-ancestor-wins in the framework, so a descendant answers
        /// `.inherited` and is never written individually.
        public var contentPolicy: NSFileProviderContentPolicy {
            ContentPolicyResolver.policy(
                isDomainRoot: itemIdentifier == .rootContainer,
                isPinRoot: isPinRoot
            )
        }

        /// Derived from the durable row (R7), so it survives an extension relaunch rather than
        /// depending on in-memory state.
        private var actionState: ItemActionState {
            ItemActionState(
                // SCR-0019 writes the pin set, and this is where SCR-0010's activation predicate
                // reads it: a pin root does not offer Keep Offline again.
                isPinRoot: isPinRoot,
                isWorkspaceDoc: row.isWorkspaceDoc,
                // The system is authoritative about materialization and can evict without telling
                // us, so this cache drifts (SCR-0001 R5). A stale `true` shows Free Up Space on an
                // item with nothing to reclaim, which is R-c's cost and is why every state change
                // that flips a key has to republish the item.
                hasLocalContent: row.isMaterialized || row.localBytes > 0,
                // SCR-0011 clause 16. False for anything that is not a Workspace document, which
                // is what the Export Copy predicate wants: the action is offered only where there
                // is something to export.
                canExport: workspaceKind != nil && canExport
            )
        }
    }

    extension Data {
        /// Parses the hex a `content_version` column stores. Nil for anything that is not an even
        /// run of hex digits, so a value written by an older mapping is caught rather than
        /// silently truncated.
        init?(hex: String) {
            guard hex.count % 2 == 0 else { return nil }
            var bytes = [UInt8]()
            bytes.reserveCapacity(hex.count / 2)
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
                bytes.append(byte)
                index = next
            }
            self = Data(bytes)
        }
    }

    extension EnumerationContainer {
        /// The framework identifier this container is addressed by.
        public init?(itemIdentifier: NSFileProviderItemIdentifier) {
            switch itemIdentifier {
            case .rootContainer: self = .root
            case .workingSet: self = .workingSet
            case .trashContainer: self = .trash
            default:
                guard let parsed = DriveItemIdentifier(rawValue: itemIdentifier.rawValue) else {
                    return nil
                }
                self = .folder(parsed.fileId)
            }
        }
    }
#endif
