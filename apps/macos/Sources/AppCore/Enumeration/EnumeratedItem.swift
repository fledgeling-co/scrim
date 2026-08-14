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

        // Both parameters default, so every existing call site of either feature still compiles.
        // They arrived from two branches that merged here and are independent: the override is
        // about the bytes this item reports, the identifiers about what Finder draws on it.
        public init(
            row: Item,
            domainIdentifier: String,
            documentSizeOverride: Int64? = nil,
            decorations: [String] = []
        ) {
            self.row = row
            self.domainIdentifier = domainIdentifier
            self.documentSizeOverride = documentSizeOverride
            self.decorationIdentifiers = decorations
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
            if row.isShortcut { return .symbolicLink }
            if let type = UTType(mimeType: row.mimeType) { return type }
            let ext = (row.name as NSString).pathExtension
            if !ext.isEmpty, let type = UTType(filenameExtension: ext) { return type }
            return .data
        }

        /// The target of a shortcut, where the target is in-domain. A Drive shortcut carries a
        /// `targetId` rather than a path, so this is the identifier and not a filesystem path —
        /// which is all a replicated extension can supply without resolving the target's own
        /// ancestry, and resolution is SCR-0011's.
        public var symlinkTargetPath: String? {
            guard row.isShortcut, let target = row.shortcutTargetId else { return nil }
            return DriveItemIdentifier(
                domainIdentifier: domainIdentifier,
                driveId: row.driveId,
                fileId: target
            )?.rawValue
        }

        public var documentSize: NSNumber? {
            if let documentSizeOverride { return NSNumber(value: documentSizeOverride) }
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
            if row.mimeType == DriveMimeType.folder {
                return [.allowsReading, .allowsContentEnumerating, .allowsRenaming, .allowsReparenting]
            }
            // A Workspace-native document is a web-shortcut stub with no byte stream, so it is not
            // writable and never gains sub-items. SCR-0007 R24 depends on this being upstream of
            // the write path: the disposition it ships for an edited Doc is the *terminal* edge
            // case, and omitting the capability is what keeps it rare. SCR-0011 owns the rest of
            // stub semantics; if it lands a fuller set, this is the line it changes.
            if row.isWorkspaceDoc {
                return [.allowsReading, .allowsRenaming, .allowsReparenting, .allowsDeleting]
            }
            return [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsDeleting]
        }

        /// R24 — the stub's POSIX flags omit user-writable for the same reason its capabilities
        /// omit `AllowsWriting`.
        public var fileSystemFlags: NSFileProviderFileSystemFlags {
            var flags: NSFileProviderFileSystemFlags = [.userReadable]
            if !row.isWorkspaceDoc { flags.insert(.userWritable) }
            return flags
        }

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

        /// Derived from the durable row (R7), so it survives an extension relaunch rather than
        /// depending on in-memory state.
        private var actionState: ItemActionState {
            ItemActionState(
                // SCR-0019 writes the pin set; until it does, no item is a pin root and Keep
                // Offline is offered everywhere — which is exactly what `!= YES` already means.
                isPinRoot: false,
                isWorkspaceDoc: row.isWorkspaceDoc,
                // The system is authoritative about materialization and can evict without telling
                // us, so this cache drifts (SCR-0001 R5). A stale `true` shows Free Up Space on an
                // item with nothing to reclaim, which is R-c's cost and is why every state change
                // that flips a key has to republish the item.
                hasLocalContent: row.isMaterialized || row.localBytes > 0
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
