import AppCore
import Foundation

/// Every user-facing string this feature renders, resolved from the String Catalog (clause 27).
///
/// No view inlines a literal. That is the artefact clause 25 is checked against: `CopyLint` runs
/// over the catalog, and a reword that reintroduces "quit Scrim to stop syncing" fails the gate
/// rather than shipping.
public enum MenuBarCopy {
    // MARK: - Status item

    public static func statusItemLabel(_ state: StatusItemState) -> String {
        StringCatalog.string(state.accessibilityLabelKey)
    }

    // MARK: - Popover header

    public static let idleTitle = StringCatalog.string("popover.idle.title")
    public static let completeTitle = StringCatalog.string("popover.complete.title")
    public static let pausedTitle = StringCatalog.string("popover.paused.title")
    public static let signedOutTitle = StringCatalog.string("signedOut.title")
    public static let pause = StringCatalog.string("popover.pause")
    public static let resume = StringCatalog.string("popover.resume")

    public static func syncingTitle(itemCount: Int) -> String {
        StringCatalog.string("popover.syncing.title", itemCount)
    }

    public static func attentionTitle(count: Int) -> String {
        StringCatalog.string("attention.title", count)
    }

    public static let attentionSubtitle = StringCatalog.string("attention.subtitle")

    public static func pausedSubtitle(waiting: Int) -> String {
        StringCatalog.string("popover.paused.subtitle", waiting)
    }

    public static let pausedFootnote = StringCatalog.string("popover.pausedFootnote")
    public static let pauseReasonShown = StringCatalog.string("pause.reason.shown")

    /// "Last checked 40 seconds ago". `nil` elapsed is first launch, which says so rather than
    /// claiming a check that never happened.
    public static func lastChecked(secondsAgo: TimeInterval?) -> String {
        guard let secondsAgo, secondsAgo >= 0 else {
            return StringCatalog.string("popover.lastChecked.never")
        }
        if secondsAgo < 60 {
            return StringCatalog.string("popover.lastChecked.seconds", Int(secondsAgo))
        }
        if secondsAgo < 3600 {
            return StringCatalog.string("popover.lastChecked.minutes", Int(secondsAgo / 60))
        }
        return StringCatalog.string("popover.lastChecked.hours", Int(secondsAgo / 3600))
    }

    // MARK: - Throughput (clause 6)

    /// "12.4 MB/s · about 2 minutes left". **Idle carries no rate at all** — not "0 B/s".
    public static func throughput(_ readout: ThroughputReadout) -> String? {
        guard !readout.isIdle, let rate = readout.bytesPerSecond else { return nil }
        let rateText = ByteFormatting.rate(rate)
        guard let eta = readout.eta else { return rateText }
        return StringCatalog.string("popover.throughput", rateText, self.eta(seconds: eta))
    }

    public static func eta(seconds: TimeInterval) -> String {
        switch ETADescription(seconds: seconds) {
        case .lessThanAMinute: return StringCatalog.string("eta.lessThanAMinute")
        case let .minutes(value): return StringCatalog.string("eta.minutes", value)
        case let .hours(value): return StringCatalog.string("eta.hours", value)
        }
    }

    // MARK: - Transfer rows (clause 14, AC4)

    /// The mono state vocabulary. A queued row that has moved no bytes reads exactly `Waiting`.
    public static func transferState(_ state: TransferRowState) -> String {
        switch state {
        case let .waiting(percent):
            guard let percent else { return StringCatalog.string("transfer.state.waiting") }
            return StringCatalog.string("transfer.state.waitingWithProgress", percent)
        case let .active(percent):
            guard let percent else { return StringCatalog.string("transfer.state.active") }
            return StringCatalog.string("transfer.state.activePercent", percent)
        case .complete:
            return StringCatalog.string("transfer.state.complete")
        case .failed:
            // Never a bare "Failed": the row carries its reason, and the state word points at the
            // person who has to act rather than at the file (clause 16).
            return StringCatalog.string("transfer.state.needsAttention")
        case .cancelled:
            return StringCatalog.string("transfer.state.cancelled")
        }
    }

    public static let cancelTransfer = StringCatalog.string("transfer.cancel")
    public static let removeTransfer = StringCatalog.string("transfer.remove")
    public static let showAllTransfers = StringCatalog.string("popover.showAllTransfers")
    public static let transferringSection = StringCatalog.string("popover.section.transferring")
    public static let waitingSection = StringCatalog.string("popover.section.waiting")
    public static let openInFinder = StringCatalog.string("popover.openInFinder")
    public static let settings = StringCatalog.string("popover.settings")

    // MARK: - Transfers window (clause 16, AC13, AC15)

    public static let transfersWindowTitle = StringCatalog.string("transfers.window.title")
    public static let tryAgain = StringCatalog.string("transfers.tryAgain")
    public static let revealInFinder = StringCatalog.string("transfers.revealInFinder")
    public static let truncatedNotice = StringCatalog.string("transfers.truncated")
    /// What a failed row says when no error row joins it. SCR-0018 owns the real text; the type
    /// makes an empty reason unrepresentable, so this is the seam where a missing one is decided.
    public static let unknownFailureReason = StringCatalog.string("transfers.failure.unknownReason")

    public static func downloadingGroup(_ count: Int) -> String {
        StringCatalog.string("transfers.group.downloading", count)
    }
    public static func uploadingGroup(_ count: Int) -> String {
        StringCatalog.string("transfers.group.uploading", count)
    }
    public static func needsAttentionGroup(_ count: Int) -> String {
        StringCatalog.string("transfers.group.needsAttention", count)
    }
    public static func doneGroup(_ count: Int) -> String {
        StringCatalog.string("transfers.group.done", count)
    }

    // MARK: - Pinned roots (clause 17)

    public static let pinnedTitle = StringCatalog.string("pinned.title")
    public static let pinnedNoticeTitle = StringCatalog.string("pinned.notice.title")
    public static let pinnedNoticeBody = StringCatalog.string("pinned.notice.body")
    /// The em dash a root with nothing enumerated renders instead of a guessed byte total.
    public static let unknownBytes = StringCatalog.string("pinned.unknownBytes")

    public static func pinnedSubtitle(folders: Int, bytes: Int64) -> String {
        StringCatalog.string("pinned.subtitle", folders, ByteFormatting.string(bytes))
    }

    public static func pinnedState(_ state: PinnedRootState) -> String {
        switch state {
        case .queued: return StringCatalog.string("pinned.state.queued")
        case let .filling(done, known): return StringCatalog.string("pinned.state.filling", done, known)
        case .complete: return StringCatalog.string("pinned.state.complete")
        }
    }

    /// `—` for an unenumerated root; a counted figure otherwise.
    public static func pinnedBytes(_ bytes: Int64?) -> String {
        guard let bytes else { return unknownBytes }
        return ByteFormatting.string(bytes)
    }

    // MARK: - Storage (clause 18, AC9)

    public static let storageTitle = StringCatalog.string("storage.title")
    public static let storageDriveSection = StringCatalog.string("storage.section.drive")
    public static let storageLocalSection = StringCatalog.string("storage.section.local")
    public static let storageUsed = StringCatalog.string("storage.used")
    public static let storageDownloaded = StringCatalog.string("storage.local.downloaded")
    public static let storageKeptOffline = StringCatalog.string("storage.local.keptOffline")
    public static let storageCached = StringCatalog.string("storage.local.cached")
    public static let storageQuotaUnknown = StringCatalog.string("storage.quota.unknown")

    public static func storageUsedDetail(used: Int64, limit: Int64?) -> String {
        guard let limit else { return ByteFormatting.string(used) }
        return StringCatalog.string(
            "storage.usedDetail",
            ByteFormatting.string(used),
            ByteFormatting.string(limit)
        )
    }

    /// The only two entries the breakdown may ever carry. Gmail and Photos are not obtainable from
    /// `about.get` and are not drawn.
    public static func storageBreakdown(_ entry: StorageBreakdownEntry) -> String {
        switch entry.kind {
        case .drive:
            return StringCatalog.string("storage.breakdown.drive", ByteFormatting.string(entry.bytes))
        case .otherGoogleServices:
            return StringCatalog.string("storage.breakdown.other", ByteFormatting.string(entry.bytes))
        }
    }

    public static func storageStale(fetchedAt: Date, now: Date) -> String {
        StringCatalog.string(
            "storage.quota.stale",
            lastChecked(secondsAgo: now.timeIntervalSince(fetchedAt))
        )
    }

    public static func storageFootnote(itemsNotDownloaded: Int) -> String {
        StringCatalog.string("storage.local.footnote", itemsNotDownloaded)
    }

    // MARK: - Accounts (clause 20)

    public static let accountsTitle = StringCatalog.string("accounts.title")
    public static let accountsSubtitle = StringCatalog.string("accounts.subtitle")
    public static let accountsAdd = StringCatalog.string("accounts.add")
    public static let accountsNotice = StringCatalog.string("accounts.notice")
    public static let driveRow = StringCatalog.string("popover.account.drive")
    public static let keptOfflineRow = StringCatalog.string("popover.account.keptOffline")
    public static let driveStorageRow = StringCatalog.string("popover.account.driveStorage")

    public static func itemCount(_ count: Int) -> String {
        StringCatalog.string("popover.account.items", count)
    }

    public static func accountPill(_ pill: AccountPill) -> String {
        switch pill {
        case .syncing: return StringCatalog.string("accounts.pill.syncing")
        case .paused: return StringCatalog.string("accounts.pill.paused")
        case .needsAction: return StringCatalog.string("accounts.pill.needsAction")
        case .signedOut: return StringCatalog.string("accounts.pill.signedOut")
        case .complete: return StringCatalog.string("accounts.pill.complete")
        case .idle: return StringCatalog.string("accounts.pill.idle")
        }
    }

    /// Usage is **omitted, never zeroed**, whenever the quota cache is empty — for any reason.
    public static func accountDetail(_ row: MenuBarAccountRow) -> String {
        if row.isOrphanDomain { return StringCatalog.string("accounts.detail.orphan") }
        if row.isUnregisteredAccount { return StringCatalog.string("accounts.detail.unregistered") }
        if row.pill == .signedOut { return StringCatalog.string("accounts.detail.signedOut") }
        let items = row.itemCount ?? 0
        guard let usage = row.usageBytes else {
            return StringCatalog.string("accounts.detail.itemsOnly", items)
        }
        return StringCatalog.string("accounts.detail.items", items, ByteFormatting.string(usage))
    }

    // MARK: - Signed out (clause 21)

    public static let signedOutNoticeTitle = StringCatalog.string("signedOut.notice.title")
    public static let signedOutNoticeBody = StringCatalog.string("signedOut.notice.body")
    public static let signInAgain = StringCatalog.string("signedOut.signIn")

    public static func signedOutPreserved(bytesOnDisk: Int64?) -> String {
        guard let bytesOnDisk, bytesOnDisk > 0 else {
            return StringCatalog.string("signedOut.preserved.unknownBytes")
        }
        return StringCatalog.string("signedOut.preserved", ByteFormatting.string(bytesOnDisk))
    }

    // MARK: - Partial pause (clause 10, AC6)

    public static func partialTitle(_ action: PauseAction) -> String {
        StringCatalog.string(action == .pause ? "pause.partial.title" : "resume.partial.title")
    }

    public static func partialBody(_ outcome: PauseOutcome) -> String {
        StringCatalog.string(
            outcome.action == .pause ? "pause.partial.body" : "resume.partial.body",
            list(outcome.affectedDomainNames)
        )
    }

    public static func partialRetry(_ outcome: PauseOutcome) -> String {
        StringCatalog.string("pause.partial.retry", list(outcome.affectedDomainNames))
    }

    public static let extensionUnreachable = StringCatalog.string("extension.unreachable")
    public static let back = StringCatalog.string("nav.back")

    public static func panelTitle(_ panel: MenuBarPanel) -> String {
        switch panel {
        case .accounts: return accountsTitle
        case .storage: return storageTitle
        case .pinnedRoots: return pinnedTitle
        }
    }

    // MARK: - Conflicts (SCR-0017 clauses 16, 19)

    /// "2 conflicts / Nothing was overwritten". The subheading is the whole promise and it is not
    /// conditional: nothing was overwritten, in every state this list can be in.
    public static func conflictsTitle(count: Int) -> String {
        count == 1
            ? StringCatalog.string("conflicts.title.one")
            : StringCatalog.string("conflicts.title", count)
    }

    public static let conflictsSubtitle = StringCatalog.string("conflicts.subtitle")
    public static let conflictPill = StringCatalog.string("conflicts.pill")
    public static let conflictCopySaved = StringCatalog.string("conflicts.copySaved")
    public static let conflictUploadRace = StringCatalog.string("conflicts.uploadRace")
    public static let conflictTrashed = StringCatalog.string("conflicts.trashed")
    public static let conflictClosedByDeletion = StringCatalog.string("conflicts.closedByDeletion")

    /// "Edited on this Mac at 23:14 and in Drive at 23:15." Nil when either time is missing —
    /// a half-known sentence would have to invent the other half.
    public static func conflictEditedBoth(local: Date?, remote: Date?) -> String? {
        guard let local, let remote else { return nil }
        return StringCatalog.string(
            "conflicts.editedBoth",
            conflictTime(local),
            conflictTime(remote)
        )
    }

    static func conflictTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    public static func conflictAction(_ action: ConflictAction) -> String {
        switch action {
        case .compare: return StringCatalog.string("conflicts.action.compare")
        case .keepMine: return StringCatalog.string("conflicts.action.keepMine")
        case .keepTheirs: return StringCatalog.string("conflicts.action.keepTheirs")
        }
    }

    private static func list(_ names: [String]) -> String {
        names.joined(separator: ", ")
    }
}
