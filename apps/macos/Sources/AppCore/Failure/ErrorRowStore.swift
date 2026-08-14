import Foundation
import SyncStore

/// Reads SCR-0001's `errors` rows and turns them into causes, deduplicated to **one condition per
/// cause per domain** (clause 9, clause 20).
///
/// The store already coalesces repeats of one condition into a single row with an occurrence
/// count, and scopes rows by `(domain_id, error_class, file_id)`. That leaves one row per *file*,
/// which is exactly what clause 9 forbids presenting — so the collapse from files to causes happens
/// here, on the way out, with the affected-item count carried rather than discarded.
///
/// Everything here is a **host-role read**: the cause state is readable without the extension
/// running, which is clause 20's requirement and the reason the popover can answer at all when
/// `fileproviderd` has not launched the extension.
public struct ErrorRowStore: Sendable {
    /// One page of error rows for a domain. Injected rather than taken as a `HostStore` so the
    /// dedupe is assertable without a database.
    public typealias RowReader = @Sendable (_ domainID: String) throws -> [ErrorRecord]

    private let read: RowReader

    public init(read: @escaping RowReader) {
        self.read = read
    }

    /// SCR-0001's host-role read API.
    public init(store: HostStoring, pageSize: Int = 200) {
        self.read = { domainID in
            try store.errorPage(
                domainId: domainID,
                faultsOnly: false,
                after: nil,
                limit: pageSize
            )
        }
    }

    /// The classified failures for one domain, one per (cause, file) row, ready for grouping.
    public func failures(domainID: String) -> [ClassifiedFailure] {
        let rows = (try? read(domainID)) ?? []
        return rows.map {
            ClassifiedFailure(
                accountID: domainID,
                cause: Cause(errorClass: $0.errorClass),
                // One row is one condition, whether it names a file or the whole domain.
                // `occurrenceCount` counts *retries* of that one condition, not items — summing it
                // would report "40 files couldn't upload" for one file that failed forty times.
                itemCount: 1
            )
        }
    }

    /// The presented conditions for a set of domains: one entry per cause per domain (clause 9).
    public func conditions(
        domainIDs: [String],
        retry: [String: RetryProgress] = [:]
    ) -> [PresentedCondition] {
        ConditionPresenter.conditions(
            from: domainIDs.flatMap { failures(domainID: $0) },
            retry: retry
        )
    }

    /// The causes a domain is currently in — what `RecoveryCoordinator` and `SyncChecklist` both
    /// read, so a cleared cause, a cleared checklist row and a cleared condition all move together.
    public func causes(domainID: String) -> Set<Cause> {
        Set(failures(domainID: domainID).map(\.cause))
    }
}
