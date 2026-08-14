import Foundation
import SyncStore

/// What one reconciliation pass did.
public struct MaterializationOutcome: Sendable, Equatable {
    /// Members the system reports it holds. The only path to `materialized`.
    public var materialized: [String] = []
    /// R14 — members the system has evicted while their pin still stands. They go back to
    /// `pendingDownload` and are requested again.
    public var returnedToQueue: [String] = []

    public var didChange: Bool { !materialized.isEmpty || !returnedToQueue.isEmpty }
}

/// R13 and R14 — the half of this feature that decides what "kept offline" means.
///
/// It exists *before* the fill in the build order on purpose. A queue's natural terminal state is
/// "the transfer returned success", and every rule here says that is the wrong authority:
///
/// - **A transfer we believe succeeded is a belief.** `materialized` comes from the system's own
///   materialized set and from nowhere else, which is why `PinTransitionOrigin.fill` has no edge
///   into it.
/// - **The system may evict under us at any time**, silently and correctly, under urgent disk
///   need. So the loop that writes `materialized` must be able to take it away.
///
/// The eviction path writes **no error record and raises no alarm**: `DESIGN.md` says automatic
/// eviction is normal operation, and `ErrorClass` groups it with rate limiting and offline as a
/// non-fault. A badge for a system working as designed is support load for nothing.
public struct MaterializationReconciler: @unchecked Sendable {
    private let domainId: String
    private let store: ExtensionStoring

    public init(domainId: String, store: ExtensionStoring) {
        self.domainId = domainId
        self.store = store
    }

    /// Every member of the domain's pin set, compared against one observation.
    ///
    /// The scope handed to the observer is the pin set itself: asking the system for its whole
    /// materialized set and then filtering would make the cost of a reconciliation a function of
    /// how much of the user's Drive they have opened, rather than of how much they pinned.
    public func reconcile(observing observer: MaterializedSetObserving) async throws
        -> MaterializationOutcome
    {
        let members = try allMembers()
        guard !members.isEmpty else { return MaterializationOutcome() }
        let observation = try await observer.observeMaterializedSet(
            scope: Set(members.map(\.fileId))
        )
        return try apply(observation.fileIds, to: members)
    }

    /// The same pass against an observation the caller already has.
    public func reconcile(observed fileIds: Set<String>) throws -> MaterializationOutcome {
        try apply(fileIds, to: try allMembers())
    }

    private func apply(
        _ observed: Set<String>,
        to members: [PinMembership]
    ) throws -> MaterializationOutcome {
        var outcome = MaterializationOutcome()
        for member in members {
            let isHeld = observed.contains(member.fileId)
            switch (isHeld, member.state) {
            case (true, .materialized), (_, .skippedWorkspaceDoc):
                // Already agreed, or a document there was never a file for.
                continue
            case (true, _):
                if try advance(member, to: .materialized) {
                    outcome.materialized.append(member.fileId)
                }
            case (false, .materialized):
                // R14 — the path that survives macOS evicting under urgent disk need. No error
                // record, no user-facing alarm: this is the system working as designed.
                if try advance(member, to: .pendingDownload) {
                    outcome.returnedToQueue.append(member.fileId)
                }
            case (false, _):
                continue
            }
        }
        return outcome
    }

    private func advance(_ member: PinMembership, to state: PinMembershipState) throws -> Bool {
        try store.advancePinMembership(
            domainId: member.domainId,
            pinRootId: member.pinRootId,
            fileId: member.fileId,
            to: state,
            origin: .reconciliation,
            byteSize: nil
        )
    }

    /// Paged, like every enumeration-facing read (SCR-0001 R19). A 100,000-item pin root is
    /// 100,000 rows and this must not become one unbounded fetch.
    private func allMembers() throws -> [PinMembership] {
        var all: [PinMembership] = []
        var cursor: PinMembershipCursor?
        while true {
            let page = try store.pinMembershipPage(
                domainId: domainId,
                pinRootId: nil,
                states: [],
                after: cursor,
                limit: PinFillBounds.membershipPageSize
            )
            all.append(contentsOf: page)
            guard let last = page.last, page.count == PinFillBounds.membershipPageSize else {
                return all
            }
            cursor = PinMembershipCursor(last)
        }
    }
}
