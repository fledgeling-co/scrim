import Foundation
import SyncStore

/// What a request asks the system for.
public enum PinDownloadKind: String, Sendable, Equatable, CaseIterable {
    /// R16 — a request against a **folder**, whose documented effect is to *"trigger an enumeration
    /// of the directory, causing a materialization of the directory one level down only. All the
    /// children of the directory will remain dataless after the enumeration."* That sentence is
    /// why discovery goes through the system rather than around it.
    case folderEnumeration
    /// R17 — the full-file range, `NSMakeRange(NSNotFound, 0)`. A partial range would route the
    /// system to `fetchPartialContents` instead, which is not what a pin means.
    case fullFile
}

/// `requestDownloadForItem(withIdentifier:requestedRange:)`.
///
/// A protocol because the call needs a registered domain, and because what the acceptance criteria
/// assert is *which identifiers were asked for and in what order* — a recorder answers that and a
/// real manager cannot.
///
/// **The completion of this call reports acknowledgement, never arrival** (R16). Nothing that
/// implements this may report success as though bytes had landed; `materialized` is written from
/// the system's materialized set and from nowhere else.
public protocol PinDownloadRequesting: Sendable {
    func requestDownload(itemIdentifier: String, kind: PinDownloadKind) async throws
}

/// Free space on the volume the domain's replica lives on (R21, A5).
///
/// Injected rather than read inline so "the disk filled up" is a test input rather than a
/// precondition on the machine running the suite.
public protocol FreeSpaceReporting: Sendable {
    func freeBytes() throws -> Int64
}

/// One observation of the system's own materialized set, scoped to the items we asked about.
public struct MaterializedSetObservation: Sendable, Equatable {
    /// Drive `fileId`s, not framework identifiers — the caller unwraps, because the store is keyed
    /// by `fileId` and a translation done twice is a translation that can disagree with itself.
    public var fileIds: Set<String>
    public var observedAt: Date

    public init(fileIds: Set<String>, observedAt: Date = Date()) {
        self.fileIds = fileIds
        self.observedAt = observedAt
    }
}

/// `enumeratorForMaterializedItems()` plus `materializedItemsDidChange` — SCR-0005 clause 21's
/// loop, seen from this feature.
///
/// **This is the authority for what is kept offline** (R13). `isDownloaded` and `isDownloading` are
/// ignored on a replicated extension, and a transfer's own reported success is a belief about a
/// call rather than a fact about the disk.
///
/// R-d: the relationship is a polling one — SCR-0001 R18 warns that notifications may be missed —
/// so a root can sit at 979/980 for a poll interval after it is actually complete. Rendering that
/// as anything other than the counted truth would be a lie in the other direction.
public protocol MaterializedSetObserving: Sendable {
    func observeMaterializedSet(scope: Set<String>) async throws -> MaterializedSetObservation
}

/// `NSFileProviderManager.waitForStabilization()`, as R30 needs it.
///
/// A7: the header declares it with no entitlement note, while the testing-mode entitlement
/// requirement is stated in `NSFileProviderTesting.h` for the APIs declared *there*. If a device
/// test shows otherwise, R30 falls back to signalling plus SCR-0016's re-drive loop absorbing the
/// blocker — which is why nothing here treats stabilization as a guarantee.
public protocol PinDomainStabilizing: Sendable {
    func waitForStabilization() async throws
}
