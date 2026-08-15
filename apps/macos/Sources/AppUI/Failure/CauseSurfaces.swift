import AppCore
import SwiftUI
import SyncStore

/// One presented condition, rendered the same way for every cause (clauses 10, 11, 15, 16).
///
/// **Tone follows `isFault`, never a hand-picked list.** That is the whole point of answering it in
/// the classifier: a surface that names its own alarming set is how `signedOut` ends up tinted and
/// `driveFull` — equally a fault, and equally something only the user can clear — reads as calm as
/// rate limiting.
public struct ConditionRow: View {
    private let condition: PresentedCondition
    private let account: String?
    private let now: Date
    private let onPrimary: (CauseAction) -> Void
    private let onSecondary: (CauseSecondaryAction) -> Void

    public init(
        condition: PresentedCondition,
        account: String? = nil,
        now: Date = Date(),
        onPrimary: @escaping (CauseAction) -> Void = { _ in },
        onSecondary: @escaping (CauseSecondaryAction) -> Void = { _ in }
    ) {
        self.condition = condition
        self.account = account
        self.now = now
        self.onPrimary = onPrimary
        self.onSecondary = onSecondary
    }

    public var body: some View {
        MenuBarSection {
            MenuBarNotice(
                // Clause 16 — `--bad` is reserved for a fault. The non-fault causes take the
                // neutral treatment and never the lamp, which belongs to materialization.
                tone: condition.isFault ? .bad : .neutral,
                title: CauseCopy.title(condition.cause, account: account),
                body: CauseCopy.body(condition)
            )
            if condition.cause == .rateLimited {
                // Clause 11 — a next-attempt time and progress so far, and no error styling.
                if let next = CauseCopy.nextAttempt(at: condition.nextAttemptAt, now: now) {
                    MenuBarRow(name: StringCatalog.string("cause.rateLimited.nextAttemptRow"), meta: next)
                }
                if let progress = CauseCopy.progressSoFar(condition) {
                    MenuBarRow(name: StringCatalog.string("cause.rateLimited.progressRow"), meta: progress)
                }
            }
            if condition.cause == .driveFull {
                Text(CauseCopy.driveFullWillNotHelp)
                    .font(.system(size: MenuBarMetrics.smallestType))
                    .foregroundStyle(ScrimColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
    }

    @ViewBuilder
    private var actions: some View {
        // Clause 10 — at most one primary, and only `driveFull` at a count of exactly 1 carries a
        // secondary. A per-file action on an entry that groups forty files points at nothing.
        if condition.primaryAction != nil || condition.secondaryAction != nil {
            HStack(spacing: 8) {
                if let secondary = condition.secondaryAction {
                    Button(CauseCopy.secondaryActionTitle(secondary)) { onSecondary(secondary) }
                        .buttonStyle(MenuBarButtonStyle())
                }
                if let primary = condition.primaryAction {
                    Button(CauseCopy.actionTitle(primary)) { onPrimary(primary) }
                        .buttonStyle(MenuBarPrimaryButtonStyle())
                }
            }
        }
    }
}

/// `state-drive-full.html` — the whole-account surface (clauses 10, 12).
///
/// It routes only to Google account storage. Nothing here offers, links to, or mentions local disk
/// cleanup, and the "will not help" sentence is on the surface rather than in a tooltip, because
/// the wrong instinct is strong: a user told their storage is full will start deleting things on
/// their Mac.
public struct DriveFullSurface: View {
    private let condition: PresentedCondition
    private let quota: DriveQuotaSnapshot?
    private let onManageStorage: () -> Void
    private let onShowFile: () -> Void

    public init(
        condition: PresentedCondition,
        quota: DriveQuotaSnapshot? = nil,
        onManageStorage: @escaping () -> Void = {},
        onShowFile: @escaping () -> Void = {}
    ) {
        self.condition = condition
        self.quota = quota
        self.onManageStorage = onManageStorage
        self.onShowFile = onShowFile
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CauseHeader(
                title: CauseCopy.title(.driveFull),
                subtitle: CauseCopy.driveFullUsage(quota)
            )
            if let fraction = usedFraction {
                MenuBarSection { MenuBarProgressBar(fraction: fraction) }
            }
            ConditionRow(
                condition: condition,
                onPrimary: { _ in onManageStorage() },
                onSecondary: { _ in onShowFile() }
            )
        }
        .frame(width: MenuBarMetrics.popoverWidth, alignment: .leading)
        .background(ScrimColor.panel)
    }

    private var usedFraction: Double? {
        guard let quota, let limit = quota.limitBytes, limit > 0 else { return nil }
        return min(1, Double(quota.usageBytes) / Double(limit))
    }
}

/// `state-rate-limited.html` — normal operation, presented as such (clause 11).
public struct RateLimitedSurface: View {
    private let condition: PresentedCondition
    private let now: Date

    public init(condition: PresentedCondition, now: Date = Date()) {
        self.condition = condition
        self.now = now
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CauseHeader(
                title: CauseCopy.title(.rateLimited),
                subtitle: CauseCopy.nextAttempt(at: condition.nextAttemptAt, now: now)
            )
            ConditionRow(condition: condition, now: now)
        }
        .frame(width: MenuBarMetrics.popoverWidth, alignment: .leading)
        .background(ScrimColor.panel)
    }
}

/// `state-offline.html` — leads with what still works (clause 14).
public struct OfflineSurface: View {
    private let condition: PresentedCondition
    private let bytesOnDisk: Int64?
    private let queued: [String]

    public init(condition: PresentedCondition, bytesOnDisk: Int64?, queued: [String] = []) {
        self.condition = condition
        self.bytesOnDisk = bytesOnDisk
        self.queued = queued
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CauseHeader(title: CauseCopy.title(.offline), subtitle: CauseCopy.body(condition))
            // Clause 14 — the byte total materialized on this Mac comes **first**, before anything
            // queued. Leading with the queue would make an offline Mac read as a broken one.
            MenuBarSection {
                MenuBarNotice(body: CauseCopy.offlineStillWorks(bytesOnDisk: bytesOnDisk))
            }
            if !queued.isEmpty {
                MenuBarSection(title: StringCatalog.string("cause.offline.queuedSection")) {
                    ForEach(queued, id: \.self) { name in
                        MenuBarRow(
                            name: name,
                            state: (
                                MenuBarCopy.transferState(.waiting(percentComplete: nil)),
                                TransferStateTone.tone(for: .waiting(percentComplete: nil))
                            )
                        )
                    }
                    Text(CauseCopy.offlineQueuedFootnote)
                        .font(.system(size: MenuBarMetrics.smallestType))
                        .foregroundStyle(ScrimColor.muted)
                }
            }
        }
        .frame(width: MenuBarMetrics.popoverWidth, alignment: .leading)
        .background(ScrimColor.panel)
    }
}

/// `state-disk-full.html` — the after-the-fact eviction report (clause 13).
///
/// It states the bytes reclaimed, what macOS did, that those files download again on open, and
/// that kept-offline folders were not touched. It is not a fault: macOS reclaiming space it needs
/// is the system working as designed, and dressing it as an error would have us apologising for
/// the operating system.
public struct AutomaticEvictionSurface: View {
    private let report: AutomaticEvictionReport

    public init(report: AutomaticEvictionReport) {
        self.report = report
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CauseHeader(
                title: CauseCopy.evictionReclaimed(report),
                subtitle: CauseCopy.title(.localDiskPressure(.automaticEviction))
            )
            MenuBarSection {
                Text(CauseCopy.evictionWhatMacOSDid)
                    .font(.system(size: MenuBarMetrics.denseType))
                    .foregroundStyle(ScrimColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(CauseCopy.evictionTheyComeBack)
                    .font(.system(size: MenuBarMetrics.denseType))
                    .foregroundStyle(ScrimColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                MenuBarNotice(body: CauseCopy.evictionKeptOfflineUntouched)
            }
        }
        .frame(width: MenuBarMetrics.popoverWidth, alignment: .leading)
        .background(ScrimColor.panel)
    }
}

/// The shared popover head these surfaces all wear.
struct CauseHeader: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: MenuBarMetrics.bodyType, weight: .semibold))
                .foregroundStyle(ScrimColor.ink)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: MenuBarMetrics.smallestType))
                    .foregroundStyle(ScrimColor.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(ScrimColor.line2).frame(height: 1) }
    }
}

/// Unified container rendering the matching surface for any presented condition or checklist.
struct CauseDetailSurface: View {
    private let condition: PresentedCondition
    private let quota: DriveQuotaSnapshot?
    private let bytesOnDisk: Int64?
    private let queued: [String]
    private let evictionReport: AutomaticEvictionReport?
    private let checklistInput: ChecklistInput?
    private let now: Date

    public init(
        condition: PresentedCondition,
        quota: DriveQuotaSnapshot? = nil,
        bytesOnDisk: Int64? = nil,
        queued: [String] = [],
        evictionReport: AutomaticEvictionReport? = nil,
        checklistInput: ChecklistInput? = nil,
        now: Date = Date()
    ) {
        self.condition = condition
        self.quota = quota
        self.bytesOnDisk = bytesOnDisk
        self.queued = queued
        self.evictionReport = evictionReport
        self.checklistInput = checklistInput
        self.now = now
    }

    public var body: some View {
        switch condition.cause {
        case .driveFull:
            DriveFullSurface(condition: condition, quota: quota)
        case .rateLimited:
            RateLimitedSurface(condition: condition, now: now)
        case .offline:
            OfflineSurface(condition: condition, bytesOnDisk: bytesOnDisk, queued: queued)
        case .localDiskPressure(.automaticEviction):
            if let report = evictionReport {
                AutomaticEvictionSurface(report: report)
            } else {
                ConditionRow(condition: condition, now: now)
            }
        default:
            if let input = checklistInput {
                SyncChecklistView(input: input)
            } else {
                ConditionRow(condition: condition, now: now)
            }
        }
    }
}

