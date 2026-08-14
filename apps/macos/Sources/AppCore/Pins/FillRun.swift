import Foundation
import SyncStore

/// What a root, or the domain's whole fill, is doing right now.
///
/// **None of these is a fault** (R33). A paused, rate-limited or reserve-blocked run is a state;
/// `ErrorClass` groups rate limiting, offline and `quotaPaused` under "the system working as
/// designed", and `DESIGN.md` forbids badging a non-fault. Nor does any name here imply that Keep
/// Offline and Free Up Space are opposites.
public enum PinRunState: String, Sendable, Equatable, CaseIterable {
    /// Nothing non-terminal is left. Not the same as "complete": a root with a failed member is
    /// idle too, and its progress figures say so.
    case idle
    case running
    /// R21 — the next request would take free space below the reserve. The pin is **not** cleared
    /// by this, nothing further is issued, and the run resumes on its own when space returns.
    case pausedInsufficientSpace
    /// R31 — cancel stops requesting and leaves the pin, its membership and every already
    /// materialized item in place. Only `unpinRoot` removes the commitment.
    case cancelled
}

/// One pass of the fill, reported so a caller and a test can see what it did without re-reading
/// the store.
public struct FillPassOutcome: Sendable, Equatable {
    /// R16 — folders asked to enumerate, in the order they were asked.
    public var folderRequests: [String] = []
    /// R17 — blobs asked for in full.
    public var fileRequests: [String] = []
    /// Members newly adopted into a root after discovery (R15).
    public var adopted: Int = 0
    /// Rows moved out of `pendingEnumeration` once their item row said what they were.
    public var reclassified: Int = 0
    /// Members skipped because the system does not know their identifier yet (R18).
    public var deferredUnknown: [String] = []
    public var state: PinRunState = .idle

    public var requestCount: Int { folderRequests.count + fileRequests.count }
}

/// R16–R22 — the loop, as a single pass a caller drives.
///
/// It is deliberately **not** a background queue with a progress bar. Its terminal state is owned
/// by the framework (R13), so requests are the pass's side effect and the durable rows are the
/// whole of its state: resume is `pinMembershipPage(states: nonTerminal)` on a fresh engine over
/// the same file, and nothing is carried in memory across a kill.
///
/// Three rules shape every branch below:
///
/// - **We may not ask for what the system does not know** (R18). "The system learns of items
///   through enumerations" (`NSFileProviderReplicatedExtension.h`), so a member with no row in our
///   catalogue is deferred rather than requested — a request for an unknown identifier is an error
///   the engine could swallow, and swallowing it looks exactly like progress.
/// - **Discovery goes through the system** (R16). A folder is asked to enumerate; its children
///   come back through our own enumerator and are adopted here.
/// - **The completion of a request means acknowledgement**, never arrival, so a request moves a row
///   to `requested` and no further.
public struct FillRun: @unchecked Sendable {
    private let domainId: String
    private let domainIdentifier: String
    private let store: ExtensionStoring
    private let requester: PinDownloadRequesting
    private let freeSpace: FreeSpaceReporting
    private let adoption: PinAdoption

    public init(
        domainId: String,
        domainIdentifier: String,
        store: ExtensionStoring,
        requester: PinDownloadRequesting,
        freeSpace: FreeSpaceReporting
    ) {
        self.domainId = domainId
        self.domainIdentifier = domainIdentifier
        self.store = store
        self.requester = requester
        self.freeSpace = freeSpace
        self.adoption = PinAdoption(domainId: domainId, store: store)
    }

    /// One pass. Issues at most the bounds allow, records every transition in the same transaction
    /// as the work that caused it (R12), and returns what it did.
    public func pump(isCancelled: Bool = false) async throws -> FillPassOutcome {
        var outcome = FillPassOutcome()
        guard !isCancelled else {
            outcome.state = .cancelled
            return outcome
        }

        // (1) Discovery follow-up. A folder we asked to enumerate now has children in our
        // catalogue, put there by our own enumerator serving that container — this is where they
        // become members (R16).
        //
        // The candidates are folders in `requested` **or** `materialized`. Only `requested` would
        // be a race with reconciliation: the system reports a folder materialized once its
        // contents are listed, so a reconciliation pass landing before the next fill pass would
        // move the folder out of `requested` and its children would never be adopted at all — a
        // pinned folder that quietly covers nothing.
        let asked = try store.pinMembershipPage(
            domainId: domainId,
            pinRootId: nil,
            states: [.requested, .materialized],
            after: nil,
            limit: PinFillBounds.membershipPageSize
        )
        let requestedFolders = try asked.filter { try isFolder($0.fileId) }.map(\.fileId)
        outcome.adopted = try adoption.adoptChildren(
            ofFolders: Array(Set(requestedFolders)).sorted()
        )

        // (2) Classification. A row lands `pendingEnumeration` before anything knows what it is;
        // once the item row exists it becomes a blob to fetch or a document to skip (R20).
        for member in try nonTerminalMembers() where member.state == .pendingEnumeration {
            let row = try store.item(domainId: domainId, fileId: member.fileId)
            guard let target = FillClassifier.reclassification(of: member.state, row: row) else {
                continue
            }
            if try advance(member, to: target, byteSize: row?.remoteSize) {
                outcome.reclassified += 1
            }
        }

        // (3) Issue, inside both bounds (A4).
        let members = try nonTerminalMembers()
        guard !members.isEmpty else {
            outcome.state = .idle
            return outcome
        }
        var outstanding = members.filter { $0.state == .requested }.count
        var foldersInFlight = try members
            .filter { $0.state == .requested }
            .filter { try isFolder($0.fileId) }
            .count
        outcome.state = .running

        // Folders first, and asserted so: a child cannot be requested before the folder that
        // discovers it, because until that folder enumerates the child is not a member and the
        // system has never heard of it (AC7).
        for member in members.sorted(by: Self.foldersFirst) {
            guard member.state != .requested else { continue }
            guard outstanding < PinFillBounds.outstandingRequests else { break }
            guard let row = try store.item(domainId: domainId, fileId: member.fileId) else {
                // R18 — not in our catalogue, therefore not in the system's. Left where it is;
                // the pass that discovers its parent will find it next time.
                outcome.deferredUnknown.append(member.fileId)
                continue
            }
            let wantsEnumeration = FillClassifier.isFolder(row)
            if wantsEnumeration, foldersInFlight >= PinFillBounds.concurrentFolderDiscoveries {
                continue
            }

            // R21 — the reserve floor, checked against this item's own size where one is known. A
            // run that filled the volume would be a worse outcome than one that waited.
            let free = try freeSpace.freeBytes()
            if free - (row.remoteSize ?? 0) < PinFillBounds.reserveFreeBytes {
                outcome.state = .pausedInsufficientSpace
                break
            }

            guard
                let identifier = DriveItemIdentifier(
                    domainIdentifier: domainIdentifier,
                    driveId: row.driveId,
                    fileId: row.fileId
                )
            else {
                outcome.deferredUnknown.append(member.fileId)
                continue
            }

            do {
                try await requester.requestDownload(
                    itemIdentifier: identifier.rawValue,
                    kind: wantsEnumeration ? .folderEnumeration : .fullFile
                )
            } catch {
                // A rejected request is this member's failure and not the run's: clause 22 keeps
                // rate limiting as normal operation, and one bad identifier must not stop a fill.
                _ = try? advance(member, to: .failed, byteSize: nil)
                continue
            }
            // R12 — the transition is committed with the work that caused it, and **after** it.
            // A kill in the window between the two leaves the row at `pendingDownload`, so the
            // next pass asks again; `requestDownloadForItem` on an item the system is already
            // fetching is idempotent, and the row is durable either way, so nothing is lost or
            // duplicated. Recording first would be worse: a row marked `requested` for a request
            // that was never made strands the item until a reconciliation happens to notice, which
            // is a silent stall rather than a repeated call.
            _ = try advance(member, to: .requested, byteSize: row.remoteSize)
            outstanding += 1
            if wantsEnumeration {
                foldersInFlight += 1
                outcome.folderRequests.append(member.fileId)
            } else {
                outcome.fileRequests.append(member.fileId)
            }
        }
        return outcome
    }

    /// The run's state without issuing anything — what a surface reads (R32).
    public func state(isCancelled: Bool) throws -> PinRunState {
        if isCancelled { return .cancelled }
        guard try !nonTerminalMembers().isEmpty else { return .idle }
        if try freeSpace.freeBytes() < PinFillBounds.reserveFreeBytes {
            return .pausedInsufficientSpace
        }
        return .running
    }

    // MARK: - Reads

    private func nonTerminalMembers() throws -> [PinMembership] {
        try store.pinMembershipPage(
            domainId: domainId,
            pinRootId: nil,
            states: PinMembershipState.nonTerminal,
            after: nil,
            limit: PinFillBounds.membershipPageSize
        )
    }

    private func isFolder(_ fileId: String) throws -> Bool {
        guard let row = try store.item(domainId: domainId, fileId: fileId) else { return false }
        return FillClassifier.isFolder(row)
    }

    private func advance(
        _ member: PinMembership,
        to state: PinMembershipState,
        byteSize: Int64?
    ) throws -> Bool {
        try store.advancePinMembership(
            domainId: member.domainId,
            pinRootId: member.pinRootId,
            fileId: member.fileId,
            to: state,
            origin: .fill,
            byteSize: byteSize
        )
    }

    /// Orders folders ahead of blobs within one pass, so discovery keeps running while blobs are
    /// still arriving rather than stalling behind a full request budget.
    ///
    /// `pendingEnumeration` stands in for "is a folder" here rather than a store read per
    /// comparison: a sort comparator that opened the database on every pair would turn one pass
    /// into O(n log n) queries, and classification has already moved every known blob out of that
    /// state by the time this runs.
    private static func foldersFirst(_ left: PinMembership, _ right: PinMembership) -> Bool {
        let leftFolder = left.state == .pendingEnumeration
        let rightFolder = right.state == .pendingEnumeration
        if leftFolder != rightFolder { return leftFolder }
        if left.pinRootId != right.pinRootId { return left.pinRootId < right.pinRootId }
        return left.fileId < right.fileId
    }
}
