import AppCore
import SwiftUI

/// The menu-bar popover (clauses 13, 14, 15).
///
/// One view with three restings — idle, syncing, paused — plus the attention and signed-out
/// surfaces, because they are the same chrome answering the same question: is anything outstanding.
/// **No activity feed when idle**: an idle sync client that performs busyness is lying.
public struct MenuBarPopover: View {
    private let state: MenuBarViewState
    private let now: Date
    private let onPause: () -> Void
    private let onResume: () -> Void
    private let onRetryPartial: () -> Void
    private let onCancel: (TransferRow) -> Void
    private let onShowAllTransfers: () -> Void
    private let onOpenInFinder: () -> Void
    private let onSignIn: () -> Void
    private let onConflictAction: (ConflictRow, ConflictAction) -> Void

    public init(
        state: MenuBarViewState,
        now: Date = Date(),
        onPause: @escaping () -> Void = {},
        onResume: @escaping () -> Void = {},
        onRetryPartial: @escaping () -> Void = {},
        onCancel: @escaping (TransferRow) -> Void = { _ in },
        onShowAllTransfers: @escaping () -> Void = {},
        onOpenInFinder: @escaping () -> Void = {},
        onSignIn: @escaping () -> Void = {},
        onConflictAction: @escaping (ConflictRow, ConflictAction) -> Void = { _, _ in }
    ) {
        self.state = state
        self.now = now
        self.onPause = onPause
        self.onResume = onResume
        self.onRetryPartial = onRetryPartial
        self.onCancel = onCancel
        self.onShowAllTransfers = onShowAllTransfers
        self.onOpenInFinder = onOpenInFinder
        self.onSignIn = onSignIn
        self.onConflictAction = onConflictAction
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let outcome = state.partialOutcome {
                MenuBarSection {
                    // Clause 10 — a mixed outcome is named, and the retry it offers targets only
                    // the domains that failed.
                    MenuBarNotice(
                        tone: .bad,
                        title: MenuBarCopy.partialTitle(outcome.action),
                        body: MenuBarCopy.partialBody(outcome)
                    )
                    Button(MenuBarCopy.partialRetry(outcome), action: onRetryPartial)
                        .buttonStyle(MenuBarButtonStyle())
                }
            }
            if !state.attention.isEmpty {
                AttentionSection(groups: state.attention)
            }
            // SCR-0017 clause 16 — above the transfer body for the same reason the attention
            // groups are: an open conflict is something the user has to decide, and a decision
            // ranks above a progress readout.
            ConflictsSection(rows: state.conflicts, onAction: onConflictAction)
            switch state.status {
            case .signedOut:
                SignedOutSection(
                    bytesOnDisk: state.storage?.localMaterializedBytes,
                    onSignIn: onSignIn
                )
            case .paused:
                pausedBody
            case .syncing:
                syncingBody
            case .idle, .complete, .error:
                idleBody
            }
            footer
        }
        .frame(width: MenuBarMetrics.popoverWidth, alignment: .leading)
        .background(ScrimColor.panel)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 9) {
            StatusItemGlyph(state: state.status)
                .foregroundStyle(ScrimColor.ink)
            VStack(alignment: .leading, spacing: 1) {
                Text(headline)
                    .font(.system(size: MenuBarMetrics.bodyType, weight: .semibold))
                    .foregroundStyle(ScrimColor.ink)
                Text(subhead)
                    .font(.system(size: MenuBarMetrics.smallestType))
                    .foregroundStyle(ScrimColor.muted)
            }
            Spacer(minLength: 8)
            if state.status == .paused {
                Button(MenuBarCopy.resume, action: onResume)
                    .buttonStyle(MenuBarPrimaryButtonStyle())
            } else if state.status != .signedOut {
                Button(MenuBarCopy.pause, action: onPause)
                    .buttonStyle(MenuBarButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(ScrimColor.line2).frame(height: 1) }
    }

    private var headline: String {
        switch state.status {
        case .idle: return MenuBarCopy.idleTitle
        case .complete: return MenuBarCopy.completeTitle
        case .syncing: return MenuBarCopy.syncingTitle(itemCount: syncingItemCount)
        case .paused: return MenuBarCopy.pausedTitle
        case .error: return MenuBarCopy.attentionTitle(count: state.needsAttentionCount)
        case .signedOut: return MenuBarCopy.signedOutTitle
        }
    }

    private var subhead: String {
        switch state.status {
        case .syncing:
            // Idle carries no rate at all; a syncing header without two samples yet shows the
            // last-checked line rather than inventing a zero.
            return MenuBarCopy.throughput(state.throughput) ?? lastChecked
        case .paused:
            return MenuBarCopy.pausedSubtitle(waiting: state.waitingRows.count)
        case .error:
            return MenuBarCopy.attentionSubtitle
        default:
            return lastChecked
        }
    }

    private var lastChecked: String {
        MenuBarCopy.lastChecked(
            secondsAgo: state.lastCheckedAt.map { now.timeIntervalSince($0) }
        )
    }

    private var syncingItemCount: Int {
        max(state.throughput.itemsRemaining, state.activeRows.count + state.waitingRows.count)
    }

    // MARK: - Bodies

    private var idleBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuBarSection {
                MenuBarRow(
                    name: MenuBarCopy.driveRow,
                    meta: MenuBarCopy.itemCount(state.itemCountTotal)
                )
                MenuBarRow(
                    name: MenuBarCopy.keptOfflineRow,
                    meta: MenuBarCopy.pinnedSubtitle(
                        folders: state.keptOfflineFolders,
                        bytes: state.keptOfflineBytes
                    )
                )
                if let storage = state.storage, let used = storage.driveUsedBytes {
                    MenuBarRow(
                        name: MenuBarCopy.driveStorageRow,
                        meta: MenuBarCopy.storageUsedDetail(
                            used: used,
                            limit: storage.driveLimitBytes
                        )
                    )
                    if let fraction = storage.driveFraction {
                        MenuBarProgressBar(fraction: fraction)
                    }
                }
            }
        }
    }

    private var syncingBody: some View {
        MenuBarSection(title: MenuBarCopy.transferringSection) {
            ForEach(state.transfers) { row in
                TransferRowView(row: row, onCancel: { onCancel(row) })
            }
            if state.header.showsTruncationNotice {
                MenuBarNotice(body: MenuBarCopy.truncatedNotice)
            }
            Button(MenuBarCopy.showAllTransfers, action: onShowAllTransfers)
                .buttonStyle(.plain)
                .font(.system(size: MenuBarMetrics.denseType))
                .foregroundStyle(ScrimColor.cool)
        }
    }

    private var pausedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuBarSection {
                MenuBarNotice(
                    title: MenuBarCopy.pauseReasonShown,
                    body: "“\(PauseReason.userInitiated)”"
                )
            }
            MenuBarSection(title: MenuBarCopy.waitingSection) {
                // Clause 15 — rows keep their partial progress. A system pause moves no row to a
                // paused state, because there is no local paused flag to move it with.
                ForEach(state.waitingRows) { row in
                    TransferRowView(row: row, onCancel: nil)
                }
            }
            MenuBarSection {
                Text(MenuBarCopy.pausedFootnote)
                    .font(.system(size: MenuBarMetrics.denseType))
                    .foregroundStyle(ScrimColor.muted)
            }
        }
    }

    private var footer: some View {
        MenuBarSection {
            Button(action: onOpenInFinder) {
                MenuBarRow(name: MenuBarCopy.openInFinder, meta: "⌃⌘S")
            }
            .buttonStyle(.plain)
            SettingsLink {
                MenuBarRow(name: MenuBarCopy.settings, meta: "⌘,")
            }
            .buttonStyle(.plain)
        }
    }
}

/// One transfer row, with its inline bar for an active row and its per-row cancel.
public struct TransferRowView: View {
    private let row: TransferRow
    private let onCancel: (() -> Void)?

    public init(row: TransferRow, onCancel: (() -> Void)?) {
        self.row = row
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            MenuBarRow(
                icon: row.direction == .download ? "↓" : "↑",
                name: row.name,
                state: (MenuBarCopy.transferState(row.state), TransferStateTone.tone(for: row.state))
            ) {
                if let onCancel {
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: MenuBarMetrics.smallestType))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ScrimColor.muted)
                    .accessibilityLabel(cancelLabel)
                }
            }
            if case .active = row.state, let fraction = row.fractionCompleted {
                MenuBarProgressBar(fraction: fraction)
            }
        }
    }

    private var cancelLabel: String {
        if case .waiting = row.state { return MenuBarCopy.removeTransfer }
        return MenuBarCopy.cancelTransfer
    }
}
