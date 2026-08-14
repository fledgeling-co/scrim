import Foundation
import SyncStore

/// All three page bounds, in one place, because they collide on one call and only one of them is
/// fatal.
///
/// - Drive's `pageSize` — at most 1,000 (`files.list` discovery), and what the request asks for.
/// - The observer's `maximumNumberOfResultsPerPage` — **the crash**. `NSFileProviderSearch.h`:
///   *"If the extension returns more than this number of results in a single page enumeration, the
///   system will crash the extension process."*
/// - `NSFileProviderPage`'s 500 bytes — *"Setting a larger nextPage interrupts the enumeration"*,
///   silently.
///
/// The slice to the observer's bound is a **backstop applied at delivery**, deliberately separate
/// from the `pageSize` computation: `maximumNumberOfResultsPerPage` is read per enumeration and may
/// be smaller than the page Drive already returned, and Drive is free to return more rows than were
/// asked for. Computing a correct `pageSize` is an optimisation; slicing is what keeps the process
/// alive.
public enum SearchPage {
    /// `files.list`'s documented maximum. Values above it are coerced by Drive rather than
    /// rejected, which is why sending one is a silent waste rather than an error.
    public static let driveMaxPageSize = DriveLimits.maximumPageSize

    /// R24, in the form the review's OQ6 decision settled.
    ///
    /// `max(1, min(maximumNumberOfResultsPerPage, driveMaxPageSize, desiredNumberOfResults where
    /// it is positive))`. A `desiredNumberOfResults` of zero or less is **dropped from the `min`**,
    /// not floored into it: the header documents it as a hint and says "the extension may return
    /// more", so a non-positive value means *no hint given*. Flooring it to 1 turns "no preference"
    /// into a one-row page and spends 100 quota units per row for the whole of every search.
    ///
    /// The outer `max(1, …)` applies to the result rather than to the hint, because Drive rejects
    /// a non-positive `pageSize` outright.
    public static func drivePageSize(
        maximumResultsPerPage: Int,
        desiredNumberOfResults: Int
    ) -> Int {
        var bounds = [maximumResultsPerPage, driveMaxPageSize]
        if desiredNumberOfResults > 0 { bounds.append(desiredNumberOfResults) }
        return max(1, bounds.min() ?? 1)
    }

    /// Splits a page of results into batches no larger than the observer will accept.
    ///
    /// A `maximumResultsPerPage` of zero or less yields **no batches at all**. That is not a
    /// defensive nicety: any non-empty delivery to an observer advertising a bound of zero is the
    /// documented crash, and an empty page is the only answer that is not one.
    public static func deliveryBatches<T>(
        _ results: [T],
        maximumResultsPerPage: Int
    ) -> [[T]] {
        guard maximumResultsPerPage > 0 else { return [] }
        guard !results.isEmpty else { return [] }
        return stride(from: 0, to: results.count, by: maximumResultsPerPage).map { start in
            Array(results[start..<min(start + maximumResultsPerPage, results.count)])
        }
    }
}

/// R11 — the continuation, encoded to fit `NSFileProviderPage`'s 500 bytes.
///
/// This is SCR-0005 clause 8's `PageCursor`, reused rather than reimplemented: a Drive
/// `nextPageToken` has no documented upper bound, so a long one is written to `page_cursors` and
/// the page carries a fixed-width key. **A long token must not end a healthy search** — that was an
/// earlier reading of this clause, and it makes search stop after page one for a reason the user
/// cannot see or influence.
///
/// The one path that does end an enumeration is a store write that failed, and it is the path R25's
/// counter records.
public enum SearchPageCursor {
    public enum Encoded: Equatable {
        /// The page to hand `finishEnumerating(upTo:)`.
        case page(Data)
        /// The spill could not be persisted, so there is no honest way to resume. The enumeration
        /// ends with `nil` and the truncation counter moves — the result set the user sees is
        /// short, and that has to be attributable.
        case couldNotPersist
    }

    public static func encode(
        driveToken: String,
        domainId: String,
        store: ExtensionStoring
    ) -> Encoded {
        let (page, spillKey) = PageCursor.encode(driveToken: driveToken)
        guard let spillKey else { return .page(page) }
        do {
            try store.upsertPageCursor(
                PageCursorRecord(domainId: domainId, cursorKey: spillKey, driveCursor: driveToken)
            )
        } catch {
            return .couldNotPersist
        }
        return .page(page)
    }

    /// The Drive token a page stands for, or nil to start from the beginning.
    ///
    /// The system's own first page carries its sort constants rather than our encoding, and so does
    /// a `nil` page; both mean "from the start".
    public static func driveToken(
        from page: Data?,
        domainId: String,
        store: ExtensionStoring
    ) -> String? {
        guard let page, !PageCursor.isInitialPage(page), let decoded = PageCursor.decode(page)
        else { return nil }
        switch decoded {
        case let .inline(token):
            return token
        case let .spilled(key):
            return ((try? store.pageCursor(domainId: domainId, cursorKey: key)) ?? nil)?.driveCursor
        }
    }
}
