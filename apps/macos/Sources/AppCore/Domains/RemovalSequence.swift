import Foundation

/// R16 — the account-removal sequence, as an ordered list rather than as straight-line code.
///
/// It is a list because clause 21c has to be able to resume from where it stopped. A half-
/// completed removal is the worst state in this feature — domain gone, token present, rows
/// present, files orphaned — and the mitigation is entirely in the ordering and in recording how
/// far it got.
public enum RemovalStep: String, Sendable, Equatable, Codable, CaseIterable {
    /// R4a — the durable tombstone, written **before** the domain is deregistered so it covers
    /// the whole teardown window. `purgeDomain(_:)` writes it and deletes whatever is already
    /// there; the second call at `purgeStore` finishes the deletes.
    ///
    /// It is first, and not merged into `purgeStore`, because `removeDomain` returning does not
    /// mean the extension process has exited: Apple calls `invalidate()` "just before terminating
    /// your extension process", so an in-flight `createItem` can still commit afterwards. A purge
    /// that only runs at the end is racing a writer it cannot see.
    case tombstone
    /// Non-temporary: `DisconnectionOptions.temporary` is documented for "e.g. an update", where
    /// a non-temporary disconnection is "used in preparation of a log-out"
    /// (`NSFileProviderManager.h`), which is this case.
    case disconnect
    case removeDomain
    /// The refresh token, from the shared Keychain group.
    case deleteCredential
    /// R4a's batched, domain-scoped deletes.
    case purgeStore
    case deleteAccountRecord
}

public enum RemovalSequence {
    /// Clause 16's order, with R4a's tombstone ahead of it.
    ///
    /// **The domain is removed before the token is cleared, deliberately against
    /// `openai-gpt56.md` §1.3 step 9**, which clears auth first. Between those two steps the
    /// extension is still live, and a token-less extension answers the system's teardown traffic
    /// with authentication failures it cannot recover from. The divergence is a judgement call
    /// against a source marked High Confidence and is recorded so a later reader does not read it
    /// as a transcription error.
    public static let steps: [RemovalStep] = [
        .tombstone, .disconnect, .removeDomain, .deleteCredential, .purgeStore,
        .deleteAccountRecord,
    ]

    /// R21c — the suffix a repair resumes with, given the last step that completed.
    ///
    /// `nil` means nothing completed, so the whole sequence remains. The property that matters:
    /// a failure *after* `removeDomain` yields a suffix containing no `add` and no `removeDomain`,
    /// which is why repair here is never remove-and-re-add.
    public static func remainingSteps(after lastCompleted: RemovalStep?) -> [RemovalStep] {
        guard let lastCompleted else { return steps }
        guard let index = steps.firstIndex(of: lastCompleted) else { return steps }
        return Array(steps[steps.index(after: index)...])
    }

    /// The step before `step`, or `nil` when `step` is the first. Used to record how far a failed
    /// run got: the step that threw did not complete.
    public static func stepPreceding(_ step: RemovalStep) -> RemovalStep? {
        guard let index = steps.firstIndex(of: step), index > steps.startIndex else { return nil }
        return steps[steps.index(before: index)]
    }
}
