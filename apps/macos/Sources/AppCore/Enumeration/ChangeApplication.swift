import Foundation
import SyncStore

/// The pure half of the delta loop: a Drive change page, plus what the store already holds, in
/// and a set of row operations out. No network, no framework type, no database — so clause 16's
/// trash rule, clause 19's signalling rule and clause 6's disambiguation are all table tests.
public enum ChangeApplication {
    /// What the caller has to supply about the current state, because a change page does not
    /// carry it.
    public struct Context: Sendable {
        public let domainId: String
        /// Siblings already known per parent, so a newly arrived file can be disambiguated
        /// against the names its new folder already uses (clause 6).
        public let knownSiblings: [String: [NameDisambiguator.Sibling]]
        /// Items the system currently holds bytes for. The only working-set reason this feature
        /// writes is `materialized`, so this set is what membership follows.
        public let materialized: Set<String>

        public init(
            domainId: String,
            knownSiblings: [String: [NameDisambiguator.Sibling]] = [:],
            materialized: Set<String> = []
        ) {
            self.domainId = domainId
            self.knownSiblings = knownSiblings
            self.materialized = materialized
        }
    }

    /// Applies one `changes.list` page.
    ///
    /// The three outcomes, and why they are three rather than two:
    ///
    /// - `removed == true` (or no `file` at all) is a **delete**. Drive uses it for a permanent
    ///   deletion *and* for a loss of access; both mean the local mirror must stop showing the
    ///   item, and neither can be told from the other client-side.
    /// - `file.trashed == true` is an **update** whose parent becomes the trash container.
    ///   `NSFileProviderItem.h`: "When an item is trashed, its `parentItemIdentifier` becomes
    ///   `NSFileProviderTrashContainerItemIdentifier`." Reporting a trash through
    ///   `didDeleteItems` would make the file vanish from the trash as well as from its folder,
    ///   and an untrash would then arrive as an insert of an item the system believes is gone.
    /// - everything else is an **update**, which the SDK also documents as the insertion path:
    ///   "Send updates to existing items, or insert new items."
    public static func apply(
        page: DriveChangePage,
        scope: ChangeLogScope,
        context: Context
    ) -> EnumerationDelta {
        var delta = EnumerationDelta(domainId: context.domainId)
        // Files arriving in the same page that land in the same parent must be disambiguated
        // against each other as well as against what the store holds.
        var siblings = context.knownSiblings

        for change in page.changes {
            // A `drive` change (a shared drive added, renamed or removed) is handled by the loop's
            // own shared-drive reconciliation, which lists the drives; there is no file row to
            // write for it here.
            if change.changeType == "drive" { continue }

            guard let file = change.file, !change.removed else {
                delta.deletions.append(change.fileId)
                delta.workingSetRemovals.append(change.fileId)
                continue
            }

            let parentKey =
                file.trashed
                ? EnumerationContainer.trashSentinel
                : (CanonicalParent.choose(from: file.parents) ?? EnumerationContainer.rootSentinel)

            var parentSiblings = siblings[parentKey] ?? []
            parentSiblings.removeAll(where: { $0.fileId == file.id })
            parentSiblings.append(NameDisambiguator.Sibling(fileId: file.id, name: file.name))
            siblings[parentKey] = parentSiblings

            let emitted = NameDisambiguator.assign(parentSiblings)[file.id] ?? file.name
            delta.upserts.append(
                ItemMapping.item(
                    from: file,
                    domainId: context.domainId,
                    emittedName: emitted,
                    driveId: file.driveId ?? scope.driveId
                )
            )

            // Clause 20 — the working set contains every materialized item, and this feature
            // writes and clears exactly one reason. A change to a materialized item keeps it in
            // the set; nothing here evicts an item for any other feature's reason.
            if context.materialized.contains(file.id) {
                delta.workingSetAdditions.append(file.id)
            }
        }

        // The token advances only on the final page, where Drive supplies `newStartPageToken`.
        // Persisting `nextPageToken` as the log position instead would leave the loop restarting
        // mid-history after a kill.
        if let newStart = page.newStartPageToken {
            delta.anchorScope = scope.storeScope
            delta.anchorCursor = newStart
        }
        return delta
    }

    /// Clause 19 — what to signal after a delta batch.
    ///
    /// **The answer is always exactly one call, always the working set, and never a folder.**
    /// `NSFileProviderManager.h`: *"When using NSFileProviderReplicatedExtension, only call this
    /// method with NSFileProviderWorkingSetContainerItemIdentifier. Other container identifiers
    /// are ignored. The system will automatically propagate working set changes to the UI,
    /// without explicitly signaling the containers currently being viewed in the UI."* SCR-0004
    /// clause 1 requires a replicated extension, so a per-folder call is not merely redundant —
    /// the system discards it, and an acceptance criterion that asserted those calls were made
    /// would have gone green over calls that did nothing.
    ///
    /// The consequence is that working-set **membership** is the delivery mechanism rather than
    /// bookkeeping: a change reaches the folder on screen because the item is in the working set
    /// and the system propagates from there.
    public static func shouldSignalWorkingSet(after delta: EnumerationDelta) -> Bool {
        // A tick that changed nothing signals nothing. Signalling anyway would make Finder
        // re-enumerate on a timer, which is the over-signalling risk the spec names.
        !delta.isEmpty
    }
}
