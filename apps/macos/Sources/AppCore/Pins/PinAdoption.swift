import Foundation
import SyncStore

/// R15 — items that enter a pinned subtree **after** the pin joined that root's membership.
///
/// Two callers, one implementation. Discovery (R16) drives the system to enumerate a folder and the
/// children arrive through our own enumerator; SCR-0005's delta loop applies a Drive-side create or
/// move that lands under a pin root. Both end with rows in `items` whose parent is already a
/// member, and both need those rows adopted — a pinned folder that silently stops covering its new
/// contents is not the feature `MARKETING-FEATURES.md` row 3 sells.
///
/// **Adoption is by parent, never by an ancestor walk.** A Drive item carries one hop of parentage,
/// so "is this under a pin root" is answered by asking whether the *parent* is a member. That is
/// also what makes overlapping pins fall out for free: a parent covered by two roots hands its
/// child two membership rows (R9).
public struct PinAdoption: @unchecked Sendable {
    private let domainId: String
    private let store: ExtensionStoring

    public init(domainId: String, store: ExtensionStoring) {
        self.domainId = domainId
        self.store = store
    }

    /// Adopts these items into every pin root that covers their parent. Returns the rows written.
    ///
    /// An item whose parent is not a member is not adopted and is not an error — most of a Drive is
    /// outside every pin, and this is the negative half of AC15.
    @discardableResult
    public func adopt(fileIds: [String]) throws -> Int {
        guard !fileIds.isEmpty else { return 0 }
        var rowsByParent: [String: [Item]] = [:]
        for fileId in fileIds {
            guard let row = try store.item(domainId: domainId, fileId: fileId),
                let parentId = row.parentId
            else { continue }
            rowsByParent[parentId, default: []].append(row)
        }
        guard !rowsByParent.isEmpty else { return 0 }
        let roots = try store.pinRootsCovering(
            domainId: domainId,
            fileIds: Array(rowsByParent.keys)
        )
        var members: [PinMembership] = []
        for (parentId, rows) in rowsByParent {
            guard let covering = roots[parentId], !covering.isEmpty else { continue }
            for row in rows {
                for rootId in covering.sorted() {
                    members.append(
                        PinMembership(
                            pinRootId: rootId,
                            fileId: row.fileId,
                            domainId: domainId,
                            state: FillClassifier.initialState(for: row),
                            byteSize: row.remoteSize
                        )
                    )
                }
            }
        }
        return try store.addPinMembers(members)
    }

    /// Adopts the children our catalogue already holds for these folders — the second half of
    /// discovery (R16), run after the system has enumerated them.
    ///
    /// Paged, because a folder can hold more children than a single read may return
    /// (SCR-0001 R19).
    @discardableResult
    public func adoptChildren(ofFolders folderIds: [String]) throws -> Int {
        guard !folderIds.isEmpty else { return 0 }
        var adopted = 0
        for folderId in folderIds {
            var after: String?
            while true {
                let page = try store.itemPage(
                    domainId: domainId,
                    parentId: folderId,
                    after: after,
                    limit: PinFillBounds.membershipPageSize
                )
                guard !page.isEmpty else { break }
                adopted += try adopt(fileIds: page.map(\.fileId))
                guard page.count == PinFillBounds.membershipPageSize else { break }
                after = page.last?.fileId
            }
        }
        return adopted
    }
}
