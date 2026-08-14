import Foundation

/// What to do next with a resumable session, from the server's answer alone (R9, R10, R11).
public enum ResumeDecision: Sendable, Equatable {
    /// Continue this session from `from`. `afterBackoff` is true where the server asked us to
    /// slow down or failed on its own side.
    case resume(from: Int64, afterBackoff: Bool)
    /// Throw the session away and start again from byte 0 with a fresh session URI.
    case restart
    /// The session is old enough to be dead by the clock. Open a fresh one and issue **no** probe
    /// — there is nothing to ask.
    case freshSessionNoProbe

    public var isRestart: Bool { self == .restart }
}

/// The arithmetic and the status table, kept together and kept pure.
public enum ResumeArbiter {
    /// Drive's `Range` on a `308`: *"`bytes=0-42` indicates that the first 43 bytes … were
    /// received"*, so the next byte to send is **43**. Google's own resume walkthrough says 44 and
    /// is wrong; the off-by-one either re-sends a byte or, in the other direction, drops one.
    ///
    /// An absent header means zero bytes were received.
    public static func nextByte(fromRangeHeader header: String?) -> Int64 {
        guard let header else { return 0 }
        // `bytes=0-42`, and tolerate a bare `0-42` or surrounding whitespace.
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        let value = trimmed.hasPrefix("bytes=") ? String(trimmed.dropFirst(6)) : trimmed
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let last = Int64(parts[1].trimmingCharacters(in: .whitespaces))
        else { return 0 }
        return last + 1
    }

    /// R10 — a session URI older than 7 days, or unused for 7 days, is dead without asking.
    public static func isSessionExpired(
        openedAt: Date?,
        lastUsedAt: Date?,
        now: Date,
        lifetime: TimeInterval = DriveUploadLimits.sessionLifetime
    ) -> Bool {
        guard let openedAt else { return false }
        if now.timeIntervalSince(openedAt) >= lifetime { return true }
        let lastUsed = lastUsedAt ?? openedAt
        return now.timeIntervalSince(lastUsed) >= lifetime
    }

    /// The status table.
    ///
    /// `4xx` restarts the whole upload; `5xx` resumes from the confirmed offset with backoff.
    /// **429 and a 403 rate limit are carved out of the 4xx rule** — restarting a multi-gigabyte
    /// upload because the server asked us to slow down is self-evidently wrong. That carve-out is
    /// a deviation from the cited policy, which names only 403-rate-limit; it is flagged in R11
    /// and inverts if a live 429 turns out to invalidate the session.
    public static func decide(
        status: Int?,
        rangeHeader: String?,
        confirmedOffset: Int64,
        isRateLimited: Bool = false
    ) -> ResumeDecision {
        guard let status else {
            // No response at all: the session is untouched, so resume where the server last
            // confirmed. Backing off first, because a dropped connection retried immediately is
            // usually a second dropped connection.
            return .resume(from: confirmedOffset, afterBackoff: true)
        }
        switch status {
        case 200, 201:
            // The upload finished. Nothing left to resume; the caller reads the body.
            return .resume(from: confirmedOffset, afterBackoff: false)
        case 308:
            return .resume(from: nextByte(fromRangeHeader: rangeHeader), afterBackoff: false)
        case 429:
            return .resume(from: confirmedOffset, afterBackoff: true)
        case 403 where isRateLimited:
            return .resume(from: confirmedOffset, afterBackoff: true)
        case 404:
            // The session is gone. Drive says restart.
            return .restart
        case 400..<500:
            return .restart
        default:
            return .resume(from: confirmedOffset, afterBackoff: true)
        }
    }
}
