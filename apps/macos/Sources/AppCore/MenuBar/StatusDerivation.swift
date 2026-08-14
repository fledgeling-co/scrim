import Foundation

/// Clause 4 — status derivation, as **two** pure functions.
///
/// `activity(for:)` runs per domain; `aggregate(_:)` runs over the results. The split is the whole
/// of the correction: a single precedence chain over merged inputs collapses a multi-account Mac
/// into one account's story, which is the same refusal clause 10 already makes for a partial pause.
public enum StatusDerivation {
    /// How long `complete` holds before it decays to `idle` (clause 4).
    public static let defaultCompleteHoldSeconds: TimeInterval = 5

    /// One domain's activity. Order: signed-out, error, paused, syncing, complete, idle.
    public static func activity(
        for input: DomainInput,
        now: Date,
        completeHoldSeconds: TimeInterval = defaultCompleteHoldSeconds
    ) -> DomainActivityResult {
        let eligible = input.isEligible

        let activity: DomainActivity
        if input.connectionState == .signedOut {
            activity = .signedOut
        } else if !input.domain.userEnabled {
            // Disabled in System Settings. Not this app's state to change and not counted in any
            // aggregate; it renders as paused for its own row.
            activity = .paused
        } else if input.hasFaultRows
            || input.pauseFailed
            || input.connectionState == .needsReauthorization
            || input.connectionState == nil
        {
            activity = .error
        } else if input.domain.isDisconnected {
            activity = .paused
        } else if input.progress.contains(where: { !$0.isFinished }) {
            activity = .syncing
        } else if let completedAt = input.lastCompletedAt,
            now.timeIntervalSince(completedAt) < completeHoldSeconds,
            now >= completedAt
        {
            activity = .complete
        } else {
            activity = .idle
        }

        return DomainActivityResult(
            domainID: input.domain.identifier.rawValue,
            isEligible: eligible,
            activity: activity
        )
    }

    /// Clause 4's aggregate. Every branch counts **eligible** domains only.
    ///
    /// `complete` decays to `idle` on the timer inside `activity(for:)` rather than on a state
    /// change — but only while nothing higher-precedence is true. A transfer starting during the
    /// hold is `syncing`, because `syncing` is tested before `complete` here and the per-domain
    /// function has already reported it.
    public static func aggregate(_ results: [DomainActivityResult]) -> StatusItemState {
        let eligible = results.filter(\.isEligible)

        // No eligible domain at all — first launch included.
        guard !eligible.isEmpty else { return .signedOut }

        if eligible.contains(where: { $0.activity == .error }) { return .error }
        if eligible.allSatisfy({ $0.activity == .paused }) { return .paused }
        if eligible.contains(where: { $0.activity == .syncing }) { return .syncing }
        if eligible.contains(where: { $0.activity == .complete }) { return .complete }
        return .idle
    }

    /// The whole derivation, for callers that hold inputs rather than results.
    public static func status(
        for inputs: [DomainInput],
        now: Date,
        completeHoldSeconds: TimeInterval = defaultCompleteHoldSeconds
    ) -> StatusItemState {
        aggregate(
            inputs.map {
                activity(for: $0, now: now, completeHoldSeconds: completeHoldSeconds)
            }
        )
    }
}
