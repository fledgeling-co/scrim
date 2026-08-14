import Foundation
import SyncStore

/// What the callback knows on its own: which item, which base version, and where our copy of the
/// bytes landed. Everything else the decision needs is gathered by `ConflictGate`.
public struct ConflictRequest: Sendable {
    public let itemIdentifier: String
    public let fileId: String
    /// The content component of the system's `baseVersion`, hex. Nil where none was supplied.
    public let baseContentComponentHex: String?
    /// Our own copy of the bytes the system handed us (`CloneStore`).
    public let cloneURL: URL?
    public let localModifiedAt: Date?

    public init(
        itemIdentifier: String,
        fileId: String,
        baseContentComponentHex: String?,
        cloneURL: URL?,
        localModifiedAt: Date?
    ) {
        self.itemIdentifier = itemIdentifier
        self.fileId = fileId
        self.baseContentComponentHex = baseContentComponentHex
        self.cloneURL = cloneURL
        self.localModifiedAt = localModifiedAt
    }
}

/// The seam `LocalChangeCoordinator` calls. A protocol so the coordinator's own tests can drive
/// every arm without a Drive, a store or a clone on disk — and so a build with the gate unwired
/// takes byte-for-byte the SCR-0007 path it always took.
public protocol ConflictResolving: Sendable {
    func evaluate(_ request: ConflictRequest) async -> ConflictOutcome
}

/// Assembles a `ConflictContext` and runs the sequencer — the one place clause 1's pre-commit read
/// happens.
///
/// Everything it gathers comes from exactly two places, and which is which matters:
///
/// - **Drive, once**: `files.get` on a field-restricted mask (A7 — 5 quota units, not a
///   `files.list`'s 100). This is what makes clause 1 a comparison against *now* rather than
///   against the last enumeration tick, which is as much as the poll interval old (default 30s).
/// - **The store, for everything else**: the item row and the parent's sibling names, from
///   SCR-0001's `items` table keyed `(domain_id, parent_id)`. Q5 settled this: **no `files.list` on
///   the conflict path**, because a network call there would put a Drive round trip inside a
///   rename.
public struct ConflictGate: ConflictResolving, @unchecked Sendable {
    /// How many sibling pages the name check reads. 5 × 200 = 1,000 names, which is Drive's own
    /// page ceiling and far past any folder a person navigates. Beyond it the candidate may collide
    /// with an unseen sibling, and the framework's own collision handling is what catches that —
    /// stated rather than pretended away.
    public static let maximumSiblingPages = 5

    private let domainId: String
    private let store: ExtensionStoring
    private let reader: DriveFileReading
    private let sequencer: ConflictSequencer
    private let machineName: String
    private let pageSize: Int

    public init(
        domainId: String,
        store: ExtensionStoring,
        reader: DriveFileReading,
        sequencer: ConflictSequencer,
        machineName: String,
        pageSize: Int = 200
    ) {
        self.domainId = domainId
        self.store = store
        self.reader = reader
        self.sequencer = sequencer
        self.machineName = machineName
        self.pageSize = pageSize
    }

    public func evaluate(_ request: ConflictRequest) async -> ConflictOutcome {
        guard
            let stored = (try? store.item(domainId: domainId, fileId: request.fileId)) ?? nil
        else {
            // No row to compare against. SCR-0007 owns what happens to a modification of an item
            // this store has never seen; inventing a conflict for it would be a false positive on
            // the very first save.
            return .proceedNormally
        }

        // Clause 13, and **before the network call**: a Workspace-native item issues zero Drive
        // requests from this path (AC8), so the classification comes from the stored `mimeType`
        // rather than from a `files.get` we would have to send in order to learn it.
        if ConflictDecision.isWorkspaceNative(stored.mimeType) {
            return .workspaceNativeExcluded
        }

        let fresh: DriveFile
        do {
            fresh = try await reader.getFile(
                id: request.fileId,
                resourceKeys: stored.resourceKey.map { [request.fileId: $0] } ?? [:]
            )
        } catch {
            // **The safe arm, chosen deliberately.** A failed pre-commit read means we cannot tell
            // whether the remote moved. Proceeding would let the ordinary `files.update` overwrite
            // a change we merely failed to observe, which is the one outcome this feature exists to
            // prevent; failing here returns no item, the system retains the local copy, and the
            // modification is retried. The cost is a save that defers rather than one that lands.
            return .copyFailed(reason: "the pre-commit read failed: \(error)")
        }

        let context = ConflictContext(
            itemIdentifier: request.itemIdentifier,
            fileId: request.fileId,
            parentFileId: CanonicalParent.choose(from: fresh.parents) ?? stored.parentId ?? "",
            displayName: stored.name,
            mimeType: fresh.mimeType,
            // Read from SCR-0005's canonical derivation over the freshly read record — never a
            // second formula (B1): two orders emit different bytes for the same file, and a base
            // minted by the enumerator would stop being comparable.
            remoteContentVersionHex: ItemMapping.hex(ItemMapping.contentVersion(for: fresh)),
            remoteChecksum: fresh.md5Checksum,
            remoteModifiedAt: fresh.modifiedTime.flatMap(DriveTimestamp.parse),
            baseContentComponentHex: request.baseContentComponentHex,
            cloneURL: request.cloneURL,
            localModifiedAt: request.localModifiedAt,
            siblingNames: siblingNames(parentId: stored.parentId),
            machineName: machineName
        )
        return await sequencer.resolve(context)
    }

    /// Clause 7's taken-name set, read from `items` and never from Drive.
    public func siblingNames(parentId: String?) -> [String] {
        guard let parentId else { return [] }
        var names: [String] = []
        var after: String?
        for _ in 0..<Self.maximumSiblingPages {
            let page =
                (try? store.itemPage(
                    domainId: domainId,
                    parentId: parentId,
                    after: after,
                    limit: pageSize
                )) ?? []
            if page.isEmpty { break }
            names.append(contentsOf: page.map(\.name))
            after = page.last?.fileId
            if page.count < pageSize { break }
        }
        return names
    }
}
