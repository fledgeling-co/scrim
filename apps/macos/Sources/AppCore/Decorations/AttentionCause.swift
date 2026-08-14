import Foundation
import SyncStore

/// The **Finder-badge** set of failure causes, and nothing else.
///
/// Three causes, not four. Revoked authorization is account-level, so badging it would badge every
/// item in the domain at once — noise rather than information — and the menu bar owns `signedOut`
/// (SCR-0018 clause 15). This is deliberately its own closed type rather than an alias for a
/// classifier's enumeration: keeping it separate is what stops a five- or six-case cause vocabulary
/// widening the badge set by accident when a case is added over there.
///
/// It is also **not** SCR-0001's fault/non-fault `class`. Drive-quota exhaustion is recorded as a
/// non-fault by that classification — sync pauses, nothing is broken — and it badges here anyway,
/// because the user has to act. Reading `isFault` as the gate would badge `transferFailed` and
/// `storeCorrupted` and miss the one cause that matters most.
public enum AttentionCause: String, CaseIterable, Sendable {
    /// The user's Google Drive storage is full. `NSFileProviderError.insufficientQuota`, or a
    /// Drive 403 whose reason denotes storage exhaustion.
    case driveFull
    /// This Mac has no room. A local write failed for want of space (`ENOSPC`).
    case diskExhausted
    /// An open conflict record whose **original** is this item (SCR-0017 clause 15). Both sides
    /// survive; the badge is on the one the user was already working with.
    case openConflictOnOriginal
}

extension AttentionCause {
    /// The durable error vocabulary → the badge set. **Deliberately lossy**, and total over
    /// `ErrorClass` on purpose: the switch is exhaustive with no `default`, so a case added to
    /// `ErrorClass` fails to compile here rather than silently falling into "no badge".
    ///
    /// Everything that maps to nil does so for a stated reason:
    ///
    /// - `rateLimited`, `automaticallyEvicted`, `offline` — normal operation. Presenting them as
    ///   errors generates support load for a system working correctly (`DESIGN.md`, clause 8).
    /// - `authenticationFailed` — account-level. It would badge the whole domain at once; the
    ///   menu bar owns it.
    /// - `remoteRejected`, `transferFailed`, `unknown` — not user-actionable **on that item**.
    ///   Clause 8's set is the conditions a user can do something about by looking at the file.
    /// - `storeCorrupted` — about us, not about the user's Drive, and a badge on one item would
    ///   misdescribe a store-wide condition.
    ///
    /// The two that do map read `diskFull` as *this Mac's* disk and `quotaPaused` as *Drive's*
    /// quota, which is the only reading consistent with `ErrorClass`'s own fault split: local
    /// exhaustion is something wrong on this machine, and Drive quota pauses a system that is
    /// otherwise working. Nothing in the repo documents the two words further, so a test pins the
    /// mapping rather than leaving it to a reader's ear.
    public static func from(errorClass: ErrorClass) -> AttentionCause? {
        switch errorClass {
        case .diskFull: return .diskExhausted
        case .quotaPaused: return .driveFull
        case .rateLimited, .automaticallyEvicted, .offline, .authenticationFailed,
            .remoteRejected, .transferFailed, .storeCorrupted, .unknown:
            return nil
        }
    }

    /// The strongest cause present, or nil. Which one wins does not change the badge — all three
    /// resolve to `needsAttention` — so the order is only about which cause a diagnostic names,
    /// and it is fixed so that answer is stable rather than dependent on row order.
    public static func strongest(among causes: some Sequence<AttentionCause>) -> AttentionCause? {
        let present = Set(causes)
        return AttentionCause.allCases.first { present.contains($0) }
    }
}
