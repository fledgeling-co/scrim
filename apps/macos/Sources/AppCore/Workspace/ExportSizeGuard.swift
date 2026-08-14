import Foundation

/// Clause 18 — the export ceiling, its two detectors, and the outcome type that keeps this case
/// off the generic transfer-error path.
///
/// **The ceiling is 10,000,000 bytes, decided.** Google's wording is "limited to 10 MB" and does
/// not say whether that is 10,000,000 or 10,485,760; in Google's API documentation "MB" is decimal
/// unless they write MiB (Open question 8, decided 2026-08-15). This is also the conservative
/// direction — we abort a handful of exports Drive might have served, rather than open a stream
/// Drive will cut — and Drive's own rejection is authoritative whenever it fires first.
///
/// **The byte guard is the detector; the 403 mapper is the bonus.** Google documents no error
/// reason for the cap: `handle-errors` (2026-07-22) does not list `exportSizeLimitExceeded`, so
/// the reason is field-observed rather than contractual. An implementation that relied on the
/// reason alone would stream an unbounded body waiting for an error that may never arrive.
public enum ExportSizeGuard {
    /// Clause 18's constant. It can move later without rewriting a test: no acceptance criterion
    /// depends on behaviour between the two readings of "10 MB".
    public static let byteCeiling: Int64 = 10_000_000

    /// The reason Drive is field-observed to send at the cap. Matched case-insensitively, like
    /// every other reason on this codebase's Drive paths.
    static let exportSizeLimitReason = "exportsizelimitexceeded"

    /// True once the stream has written more than the ceiling. Strictly greater: a document of
    /// exactly 10,000,000 bytes is inside the cap, and the acceptance criterion is written against
    /// one byte past it.
    public static func exceedsCeiling(bytesWritten: Int64) -> Bool {
        bytesWritten > byteCeiling
    }

    /// Clause 18's second detector — Drive rejecting the export itself.
    ///
    /// Scoped to 403 on purpose. A 403 is also how Drive answers a rate limit and a permission
    /// failure, and both of those belong on the generic path; only the size reason lands here.
    public static func isExportSizeRejection(status: Int, body: Data) -> Bool {
        guard status == 403 else { return false }
        return DriveErrorClassifier.errorFields(from: body).reasons
            .contains { $0.lowercased() == exportSizeLimitReason }
    }
}

/// What an export ended as. **Deliberately not SCR-0006's transfer-error type**, so the generic
/// path cannot be reached for the size case: clause 18 says the 10 MB message must not be the
/// generic transfer error, and a shared enum is how those two quietly become one.
public enum ExportOutcome: Sendable, Equatable {
    /// The file is on disk at `url`, `byteCount` long, and marked read-only (clause 20).
    case completed(url: URL, byteCount: Int64)
    /// Clause 18 — either detector fired. The partial file has already been deleted.
    case exceededExportLimit
    /// The user cancelled. The partial file has already been deleted.
    case cancelled
    /// Everything else, with Drive's own detail carried for the message.
    case failed(status: Int?, detail: String)
}
