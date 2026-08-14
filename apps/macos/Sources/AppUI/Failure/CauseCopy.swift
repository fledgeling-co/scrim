import AppCore
import Foundation
import SyncStore

/// Every word each cause carries (clauses 10–16).
///
/// Copy follows `DESIGN.md`: it is about the user's Drive and this Mac rather than about our sync
/// engine, it names the fix rather than blaming the user, and buttons say the outcome. Three of
/// the five causes are normal operation, so their copy leads with what is still working and never
/// with what failed.
public enum CauseCopy {
    // MARK: - Titles and bodies

    public static func title(_ cause: Cause, account: String? = nil) -> String {
        switch cause {
        case .signedOut:
            guard let account else { return StringCatalog.string("cause.signedOut.title") }
            return StringCatalog.string("cause.signedOut.titleWithAccount", account)
        case .driveFull:
            return StringCatalog.string("cause.driveFull.title")
        case .rateLimited:
            return StringCatalog.string("cause.rateLimited.title")
        case .localDiskPressure(.writeFailed):
            return StringCatalog.string("cause.diskPressure.writeFailed.title")
        case .localDiskPressure(.automaticEviction):
            return StringCatalog.string("cause.diskPressure.eviction.title")
        case .offline:
            return StringCatalog.string("cause.offline.title")
        case .other:
            return StringCatalog.string("cause.other.title")
        }
    }

    public static func body(_ condition: PresentedCondition) -> String {
        switch condition.cause {
        case .signedOut:
            return StringCatalog.string("cause.signedOut.body")
        case .driveFull:
            return condition.affectedItemCount == 1
                ? StringCatalog.string("cause.driveFull.body.one")
                : StringCatalog.string("cause.driveFull.body.many", condition.affectedItemCount)
        case .rateLimited:
            return StringCatalog.string("cause.rateLimited.body")
        case .localDiskPressure(.writeFailed):
            return StringCatalog.string("cause.diskPressure.writeFailed.body")
        case .localDiskPressure(.automaticEviction):
            return StringCatalog.string("cause.diskPressure.eviction.body")
        case .offline:
            return StringCatalog.string("cause.offline.body")
        case .other:
            return StringCatalog.string("cause.other.body")
        }
    }

    // MARK: - Actions

    public static func actionTitle(_ action: CauseAction) -> String {
        switch action {
        case .signIn: return StringCatalog.string("cause.action.signIn")
        case .manageDriveStorage: return StringCatalog.string("cause.action.manageDriveStorage")
        }
    }

    public static func secondaryActionTitle(_ action: CauseSecondaryAction) -> String {
        switch action {
        case .showTheFile: return StringCatalog.string("cause.action.showTheFile")
        }
    }

    // MARK: - Drive full (clause 12)

    /// The sentence that stops a user cleaning their Mac to fix their Google account. Clause 12
    /// forbids this surface offering, linking to, or mentioning local disk cleanup, and requires it
    /// to say so out loud — the "will not help" statement AC7 looks for.
    public static let driveFullWillNotHelp = StringCatalog.string("cause.driveFull.willNotHelp")

    public static func driveFullUsage(_ quota: DriveQuotaSnapshot?) -> String? {
        guard let quota, let limit = quota.limitBytes else { return nil }
        let used = ByteCountFormatter.string(fromByteCount: quota.usageBytes, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)
        return StringCatalog.string("cause.driveFull.usage", used, total)
    }

    // MARK: - Rate limiting (clause 11)

    /// Clause 11 / AC8 — a **time**, not a raw interval. The value is the retry scheduler's
    /// (SCR-0007); this spec only renders it, and renders nothing when there is nothing published
    /// rather than counting down from a guess.
    public static func nextAttempt(at date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let seconds = Int(date.timeIntervalSince(now).rounded())
        if seconds <= 0 { return StringCatalog.string("cause.rateLimited.nextAttempt.now") }
        if seconds < 60 { return StringCatalog.string("cause.rateLimited.nextAttempt.seconds", seconds) }
        return StringCatalog.string("cause.rateLimited.nextAttempt.minutes", max(1, seconds / 60))
    }

    public static func progressSoFar(_ condition: PresentedCondition) -> String? {
        guard let done = condition.completedItemCount, let total = condition.totalItemCount
        else { return nil }
        return StringCatalog.string("cause.rateLimited.progress", done, total)
    }

    // MARK: - Offline (clause 14)

    /// Clause 14 — lead with what still works. The byte total materialized on this Mac comes
    /// first, and only then anything queued.
    public static func offlineStillWorks(bytesOnDisk: Int64?) -> String {
        guard let bytesOnDisk else { return StringCatalog.string("cause.offline.stillWorks.unknown") }
        return StringCatalog.string(
            "cause.offline.stillWorks",
            ByteCountFormatter.string(fromByteCount: bytesOnDisk, countStyle: .file)
        )
    }

    public static let offlineQueuedFootnote = StringCatalog.string("cause.offline.queuedFootnote")

    // MARK: - Automatic eviction (clause 13)

    /// Clause 13's four statements, as four strings, so each one is assertable on its own rather
    /// than as a substring of one paragraph.
    public static func evictionReclaimed(_ report: AutomaticEvictionReport) -> String {
        StringCatalog.string(
            "cause.diskPressure.eviction.reclaimed",
            ByteCountFormatter.string(fromByteCount: report.bytesReclaimed, countStyle: .file)
        )
    }

    public static let evictionWhatMacOSDid = StringCatalog.string("cause.diskPressure.eviction.whatHappened")
    public static let evictionTheyComeBack = StringCatalog.string("cause.diskPressure.eviction.theyComeBack")
    public static let evictionKeptOfflineUntouched = StringCatalog.string(
        "cause.diskPressure.eviction.keptOfflineUntouched"
    )

    // MARK: - Checklist (clause 24)

    public static func checklistRow(_ row: ChecklistRow) -> String {
        StringCatalog.string("checklist.row.\(row.rawValue)")
    }

    public static func checklistState(_ state: ChecklistState) -> String {
        StringCatalog.string("checklist.state.\(state.rawValue)")
    }
}

/// The real classification copy, replacing SCR-0008's stand-in.
///
/// `AttentionGrouping` keys on the shared store's `ErrorClass`; this maps each one to the
/// classifier's `Cause` and answers from there, so the menu bar's grouped entries and every
/// dedicated surface say the same thing about the same condition.
public struct CauseAttentionCopy: AttentionCopySupplying {
    private let account: String?
    private let now: @Sendable () -> Date

    public init(account: String? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.account = account
        self.now = now
    }

    public func copy(for errorClass: ErrorClass, records: [ErrorRecord]) -> AttentionCopy {
        let cause = Cause(errorClass: errorClass)
        let condition = PresentedCondition(
            accountID: records.first?.domainId ?? "",
            cause: cause,
            affectedItemCount: max(1, records.count)
        )
        return AttentionCopy(
            title: CauseCopy.title(cause, account: account),
            body: CauseCopy.body(condition),
            actionTitle: cause.primaryAction.map(CauseCopy.actionTitle)
        )
    }
}
