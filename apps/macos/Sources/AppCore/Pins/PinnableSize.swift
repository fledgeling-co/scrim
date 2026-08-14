import Foundation
import SyncStore

/// R23 — what Keep Offline **would** download.
///
/// A different quantity from SCR-0001 R17's pinned occupancy, and neither may be substituted for
/// the other: occupancy is resident local bytes and answers 0 for a freshly pinned root, while this
/// answers the 41.8 GB `finder-preflight-alert.html` renders. Conflating them is what made
/// SCR-0010's AC9 unfalsifiable.
public struct PinnableSizeResult: Sendable, Equatable {
    public var byteCount: Int64
    /// Items that would actually be downloaded — folders and Workspace docs excluded.
    public var itemCount: Int
    /// R20 — reported separately, never as failures and never in the denominator.
    public var workspaceDocCount: Int
    /// D5 — false when the walk hit A6's bound. The figures are then a **floor**, presented as
    /// at-least rather than as a total.
    public var isExact: Bool

    public init(
        byteCount: Int64,
        itemCount: Int,
        workspaceDocCount: Int,
        isExact: Bool
    ) {
        self.byteCount = byteCount
        self.itemCount = itemCount
        self.workspaceDocCount = workspaceDocCount
        self.isExact = isExact
    }

    public static let empty = PinnableSizeResult(
        byteCount: 0,
        itemCount: 0,
        workspaceDocCount: 0,
        isExact: false
    )

    /// The shape SCR-0010's pre-flight compares against. `isExact` rides along because it never
    /// softens a block: a floor already over the threshold blocks now, since the true figure can
    /// only be larger (R25).
    public var estimate: PinnableEstimate {
        PinnableEstimate(byteCount: byteCount, itemCount: itemCount, isExact: isExact)
    }
}

/// The seam the engine and the pre-flight both hold, so a test can hand either an exact fixture or
/// a deliberately bounded one.
public protocol PinnableSizing: Sendable {
    func pinnableSize(root: String) async throws -> PinnableSizeResult
}

/// R24 — the store first, then a bounded listing pass, and a **floor** when the bound is hit.
///
/// A note on where exactness comes from. R24 says the query may answer from the store "where the
/// subtree's enumeration coverage is complete", and A3 assumed SCR-0005 would record per-container
/// coverage. It does not: `sync_status` counts containers known and enumerated for the whole
/// domain, which cannot say whether *this* subtree is fully enumerated — and a folder with no child
/// rows is indistinguishable from one nobody has listed. So exactness here is earned by the walk
/// completing rather than claimed from a record that does not exist, which is the stricter of the
/// two readings and the one that cannot report a floor as a total.
///
/// **No figure is predicted, extrapolated or averaged from a sample** (`DESIGN.md`, SCR-0008
/// clause 17). A bounded walk returns what it counted and says the count is partial.
public struct PinnableSize: PinnableSizing, @unchecked Sendable {
    private let domainId: String
    private let store: StoreReading
    private let client: DriveListing
    private let clock: DateProviding
    private let pageLimit: Int
    private let wallClock: TimeInterval

    public init(
        domainId: String,
        store: StoreReading,
        client: DriveListing,
        clock: DateProviding = SystemClock(),
        pageLimit: Int = PinFillBounds.preflightPageLimit,
        wallClock: TimeInterval = PinFillBounds.preflightWallClockSeconds
    ) {
        self.domainId = domainId
        self.store = store
        self.client = client
        self.clock = clock
        self.pageLimit = pageLimit
        self.wallClock = wallClock
    }

    public func pinnableSize(root: String) async throws -> PinnableSizeResult {
        let rootRow = try store.item(domainId: domainId, fileId: root)
        // A blob answers from its own row: there is no subtree to walk and no bound to hit.
        if let rootRow, !FillClassifier.isFolder(rootRow) {
            if FillClassifier.isWorkspaceNative(rootRow) {
                return PinnableSizeResult(
                    byteCount: 0,
                    itemCount: 0,
                    workspaceDocCount: 1,
                    isExact: true
                )
            }
            return PinnableSizeResult(
                byteCount: rootRow.remoteSize ?? 0,
                itemCount: 1,
                workspaceDocCount: 0,
                isExact: rootRow.remoteSize != nil
            )
        }

        var bytes: Int64 = 0
        var items = 0
        var docs = 0
        var pages = 0
        var isExact = true
        var queue = [root]
        // Drive still returns several parents for legacy data, so a subtree is a graph rather than
        // a tree and a walk without this can revisit a folder forever. A6's bounds would stop it,
        // but they would stop it *having spent the whole budget going in circles* and then report
        // the result as a floor — a wrong figure wearing an honest label.
        var seen: Set<String> = [root]
        let deadline = clock.now().addingTimeInterval(wallClock)
        let driveId = rootRow?.driveId

        while let folderId = queue.first {
            queue.removeFirst()
            var pageToken: String?
            repeat {
                if pages >= pageLimit || clock.now() >= deadline {
                    // D5 — the figures gathered so far, marked as a floor. The alternative is
                    // holding a modal open on a Drive walk, which is the one thing that cannot
                    // happen inside a pre-flight.
                    isExact = false
                    return PinnableSizeResult(
                        byteCount: bytes,
                        itemCount: items,
                        workspaceDocCount: docs,
                        isExact: false
                    )
                }
                let page: DriveFileListPage
                do {
                    page = try await client.listFiles(
                        DriveFileListRequest(
                            parentId: folderId,
                            pageSize: DriveLimits.defaultPageSize,
                            pageToken: pageToken,
                            driveId: driveId
                        )
                    )
                } catch {
                    // R22 — Drive rate limiting is normal operation, not a failure. A pre-flight
                    // that threw here would turn a `403 userRateLimitExceeded` into a refused pin,
                    // which is a fault reported for the system working as designed. The walk is
                    // best-effort by construction, so an interrupted one returns what it counted,
                    // marked as the floor it is.
                    return PinnableSizeResult(
                        byteCount: bytes,
                        itemCount: items,
                        workspaceDocCount: docs,
                        isExact: false
                    )
                }
                pages += 1
                // Drive sets this when it could not search every corpus it was asked to; the
                // result is then partial by the server's own admission, whatever our bounds did.
                if page.incompleteSearch { isExact = false }
                for file in page.files where !file.trashed {
                    if file.isFolder {
                        if seen.insert(file.id).inserted { queue.append(file.id) }
                    } else if file.isWorkspaceNative {
                        docs += 1
                    } else {
                        items += 1
                        bytes += file.size ?? 0
                        // A blob Drive reports no size for cannot be added up. Saying so is the
                        // difference between a floor and a wrong total.
                        if file.size == nil { isExact = false }
                    }
                }
                pageToken = page.nextPageToken
            } while pageToken != nil
        }

        return PinnableSizeResult(
            byteCount: bytes,
            itemCount: items,
            workspaceDocCount: docs,
            isExact: isExact
        )
    }
}

/// R26's fallback: the figures the store can answer without touching the network, always a floor.
///
/// Used where the extension's vended service is unreachable. It is a floor by construction — a
/// folder with no child rows is one nobody has enumerated, not an empty one — and it never makes a
/// network call from a second process.
public struct StorePinnableSize: PinnableSizing, @unchecked Sendable {
    private let domainId: String
    private let store: StoreReading

    public init(domainId: String, store: StoreReading) {
        self.domainId = domainId
        self.store = store
    }

    public func pinnableSize(root: String) async throws -> PinnableSizeResult {
        try estimate(root: root)
    }

    /// The synchronous form, because the caller that needs it most is
    /// `prepare(forAction:itemIdentifiers:)` — a synchronous framework entry point that has to put
    /// a screen up before anything can be awaited. Nothing here touches the network, so there is
    /// no I/O to hide behind an `await`.
    public func estimate(root: String) throws -> PinnableSizeResult {
        var bytes: Int64 = 0
        var items = 0
        var docs = 0
        var queue = [root]
        var seen: Set<String> = [root]

        if let rootRow = try store.item(domainId: domainId, fileId: root),
            !FillClassifier.isFolder(rootRow)
        {
            if FillClassifier.isWorkspaceNative(rootRow) { docs += 1 } else {
                items += 1
                bytes += rootRow.remoteSize ?? 0
            }
            queue = []
        }

        while let folderId = queue.first {
            queue.removeFirst()
            var after: String?
            while true {
                let page = try store.itemPage(
                    domainId: domainId,
                    parentId: folderId,
                    after: after,
                    limit: PinFillBounds.membershipPageSize
                )
                guard !page.isEmpty else { break }
                for row in page where !row.isTrashed {
                    if FillClassifier.isFolder(row) {
                        if seen.insert(row.fileId).inserted { queue.append(row.fileId) }
                    } else if FillClassifier.isWorkspaceNative(row) {
                        docs += 1
                    } else {
                        items += 1
                        bytes += row.remoteSize ?? 0
                    }
                }
                guard page.count == PinFillBounds.membershipPageSize else { break }
                after = page.last?.fileId
            }
        }

        return PinnableSizeResult(
            byteCount: bytes,
            itemCount: items,
            workspaceDocCount: docs,
            // Never exact, and that is not pessimism: nothing in the store distinguishes "this
            // folder is empty" from "nobody has listed this folder".
            isExact: false
        )
    }
}
