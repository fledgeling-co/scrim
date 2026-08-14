import Foundation

/// R25 / AC19a — one `purgeDomain` signal, fanned to every store that holds rows for that account.
///
/// **The wiring, not just the capability.** `DiskThumbnailCache` conforming to `DomainPurging` only
/// means it *can* be purged; `DomainCoordinator` takes a single purge, so without this the signal
/// SCR-0004 clause 16 sends reaches the shared store and leaves a directory of legible renderings of
/// the removed account's private documents on disk. A5's privacy argument rests on this composite
/// existing.
///
/// Every member runs even when an earlier one throws, and the **first** error is rethrown — the
/// caller's error handling was written against the store's purge, and a thumbnail directory that
/// resisted deletion must not stop the rows being deleted, nor be skipped because they were not.
public struct CompositeDomainPurge: DomainPurging {
    private let members: [DomainPurging]

    public init(_ members: [DomainPurging]) {
        self.members = members
    }

    public func purgeDomain(_ domainId: String) throws {
        var first: Error?
        for member in members {
            do {
                try member.purgeDomain(domainId)
            } catch {
                if first == nil { first = error }
            }
        }
        if let first { throw first }
    }
}
