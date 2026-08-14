import Foundation
import SyncStore

/// Clause 13's delivery path: this feature's **one** working-set reason, and the single signal.
///
/// The reason this type exists at all is that every input to a decoration is local and the only
/// channel out is not. A pin, an `ENOSPC` and a Drive-quota rejection move no Drive field, so
/// nothing in `changes.list` fires and `metadataVersion` does not move; `contentVersion` must not
/// move either, because the header treats a changed one as a content change and the system
/// re-downloads the file to redraw a badge. That leaves membership:
///
/// > "When using `NSFileProviderReplicatedExtension`, only call this method with
/// > `NSFileProviderWorkingSetContainerItemIdentifier`. Other container identifiers are ignored.
/// > The system will automatically propagate working set changes to the UI."
/// > — `NSFileProviderManager.h`
///
/// So an item whose decoration changed reaches Finder **only if it is in the working set**, and
/// an item badged needs-attention while being neither pinned, uploading nor conflicted has no
/// other reason to be there. This writes that reason and clears it, in one place, so clause 20's
/// "remove when no reason remains" is honoured rather than reimplemented per call site: only
/// `attention` is ever removed here, and an item that is also materialized or pinned stays a
/// member.
public struct AttentionWorkingSet: @unchecked Sendable {
    /// What one reconciliation did, so the caller and the test can tell the outcomes apart
    /// without re-reading the store.
    public struct Outcome: Equatable, Sendable {
        public var granted: [String] = []
        public var cleared: [String] = []
        /// At most one, always the working set — never a per-folder call, which the system
        /// discards.
        public var didSignal = false

        public var didChange: Bool { !granted.isEmpty || !cleared.isEmpty }
    }

    private let domainId: String
    private let store: ExtensionStoring
    private let source: StoreDecorationSource
    private let signalling: SyncSignalling

    public init(
        domainId: String,
        store: ExtensionStoring,
        signalling: SyncSignalling,
        conflicts: ConflictAttentionReading = ConflictAttentionUnavailable()
    ) {
        self.domainId = domainId
        self.store = store
        self.source = StoreDecorationSource(store: store, conflicts: conflicts)
        self.signalling = signalling
    }

    /// Brings the `attention` reason in line with the items' current causes, then signals once if
    /// anything moved.
    ///
    /// Signalling only on a change is not an optimisation: the system propagates working-set
    /// changes to the UI on its own, and a signal per reconciliation with nothing behind it
    /// would wake the enumerator on every poll of a healthy domain.
    @discardableResult
    public func reconcile(fileIds: some Sequence<String>) async throws -> Outcome {
        var outcome = Outcome()
        let ids = Array(fileIds)
        let causes = try source.attentionCauses(domainId: domainId, fileIds: ids)

        for fileId in ids {
            let needsAttention = !(causes[fileId] ?? []).isEmpty
            let isMember = try store.workingSetReasons(domainId: domainId, fileId: fileId)
                .contains(.attention)

            switch (needsAttention, isMember) {
            case (true, false):
                try store.addWorkingSetReason(domainId: domainId, fileId: fileId, reason: .attention)
                outcome.granted.append(fileId)
            case (false, true):
                try store.removeWorkingSetReason(
                    domainId: domainId,
                    fileId: fileId,
                    reason: .attention
                )
                outcome.cleared.append(fileId)
            case (true, true), (false, false):
                break
            }
        }

        if outcome.didChange {
            try await signalling.signalWorkingSet(domainId: domainId)
            outcome.didSignal = true
        }
        return outcome
    }

    /// The candidate set, for a caller that does not already know which items to look at.
    ///
    /// **A local error moves no Drive field**, so a tick's changed-item list never contains the
    /// item that just failed to write — which is exactly why this cannot be driven off the change
    /// journal. The candidates are instead the two sets that can differ from the membership rows:
    /// items carrying an error row now, and items holding the `attention` reason from before. The
    /// union is what makes both directions work, and the second half is the only thing that ever
    /// clears a badge.
    ///
    /// Both halves are bounded reads: `errors` is one row per condition per item, and the
    /// `attention` set is by construction the items that were badged. A conflict-only item is not
    /// in either set — when SCR-0017 lands, its records join the candidates here.
    public func candidates() throws -> [String] {
        var ids = Set(
            try store.errorPage(domainId: domainId, faultsOnly: false, after: nil, limit: 500)
                .compactMap(\.fileId)
        )
        ids.formUnion(
            try store.workingSetPage(domainId: domainId, reason: .attention, after: nil, limit: 500)
        )
        return ids.sorted()
    }

    /// `candidates()` then `reconcile(fileIds:)`. The call a periodic caller makes.
    @discardableResult
    public func reconcile() async throws -> Outcome {
        try await reconcile(fileIds: try candidates())
    }
}
