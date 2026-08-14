import Foundation
import SyncStore

/// R16 — the one place this feature writes into SCR-0005's `items`, and the shape that write takes.
///
/// A search result has to resolve through `item(for:request:)`, and the system may hand back an
/// identifier for a file the local store has never enumerated. So an absent row is inserted. A row
/// that is already there is **read and left alone**.
///
/// **There is no update path on this type**, which is what makes "search never overwrites an
/// enumerated row" structural rather than a discipline. An unconditional upsert would satisfy the
/// resolve-the-identifier half of that criterion while nulling the row's checksums and its derived
/// `contentVersion` — after which SCR-0006 fetches against a version SCR-0005 would never have
/// emitted, and nothing in this feature's tests would notice.
///
/// The row is built by `ItemMapping` rather than by a mapping of this feature's own, so the column
/// set, the identifier form and the version derivation are SCR-0005's by construction.
public struct SearchItemInsert: Sendable {
    private let domainId: String
    private let store: ExtensionStoring

    public init(domainId: String, store: ExtensionStoring) {
        self.domainId = domainId
        self.store = store
    }

    /// Returns true when a row was written. False means the row already existed, or the store
    /// refused — neither of which stops the hit being delivered, because a search that dropped
    /// results whenever a write failed would report "no matches" for a store problem.
    @discardableResult
    public func insertIfAbsent(_ file: DriveFile) -> Bool {
        let existing = (try? store.item(domainId: domainId, fileId: file.id)) ?? nil
        guard existing == nil else { return false }
        // The emitted name is the file's own. Disambiguation (SCR-0005 clause 6) is a property of a
        // folder's sibling set, which a search result set is not — inventing a suffix here would
        // put a name in the row that no enumeration would ever produce.
        let row = ItemMapping.item(
            from: file,
            domainId: domainId,
            emittedName: file.name,
            driveId: file.driveId
        )
        do {
            // `recordsJournalEntries: false` — this is not a change anybody is behind on. The
            // system is being handed the item by the search enumerator in the same breath, and
            // journaling it would hand out a fresh sync anchor for a search.
            try store.applyEnumerationDelta(
                EnumerationDelta(
                    domainId: domainId,
                    upserts: [row],
                    recordsJournalEntries: false
                )
            )
            return true
        } catch {
            return false
        }
    }
}
