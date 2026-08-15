import AppCore
import SwiftUI
import SyncStore

/// The storage panel (`menubar-storage.html`, clause 18).
///
/// Drive quota and local disk are **two figures with two bars** and are never combined: Drive
/// storage is what Google charges for, "On this Mac" is what a full disk cares about, and users
/// conflate them.
///
/// The Drive line renders `usage` of `limit`, then exactly one breakdown — `Drive` and
/// `Other Google services`, by subtraction. Gmail and Photos, as drawn in the mock, are **not
/// obtainable** from `about.get` and are not drawn; there is no third "Trash" line either, because
/// `usageInDriveTrash` stays inside whichever side Drive assigned it to.
///
/// This panel carries exactly one control — clause 10's `Free up space…`, wired to SCR-0016's
/// engine through the `freeUpSpace` command row. **A Keep Offline control must never sit beside
/// it:** eviction is instant and recursive, filling is a tracked commitment, and two buttons of
/// equal weight are wrong about the product (`DESIGN.md`, `CopyLint`'s clause-25 rule).
public struct StorageSection: View {
    private let model: StorageViewModel
    private let itemsNotDownloaded: Int
    private let now: Date
    /// Nil where the panel has nothing to invoke — the affordance is absent rather than present
    /// and inert, because a button that does nothing is worse than no button.
    private let freeUpSpace: (() -> Void)?
    private let evictionReport: EvictionRunReport?
    private let pinnedCeilingWarning: (pinnedBytes: Int64, ceiling: Int64)?

    public init(
        model: StorageViewModel,
        itemsNotDownloaded: Int,
        now: Date = Date(),
        freeUpSpace: (() -> Void)? = nil,
        evictionReport: EvictionRunReport? = nil,
        pinnedCeilingWarning: (pinnedBytes: Int64, ceiling: Int64)? = nil
    ) {
        self.model = model
        self.itemsNotDownloaded = itemsNotDownloaded
        self.now = now
        self.freeUpSpace = freeUpSpace
        self.evictionReport = evictionReport
        self.pinnedCeilingWarning = pinnedCeilingWarning
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let evictionReport {
                EvictionResultView(report: evictionReport)
            }
            if let warning = pinnedCeilingWarning {
                PinnedExceedsCeilingView(pinnedBytes: warning.pinnedBytes, ceiling: warning.ceiling)
            }
            MenuBarSection(title: MenuBarCopy.storageDriveSection) {
                if let used = model.driveUsedBytes {
                    MenuBarRow(
                        name: MenuBarCopy.storageUsed,
                        meta: MenuBarCopy.storageUsedDetail(
                            used: used,
                            limit: model.driveLimitBytes
                        )
                    )
                    if let fraction = model.driveFraction {
                        MenuBarProgressBar(fraction: fraction).frame(height: 8)
                    }
                    Text(
                        model.driveBreakdown
                            .map(MenuBarCopy.storageBreakdown)
                            .joined(separator: " · ")
                    )
                    .font(.system(size: MenuBarMetrics.smallestType))
                    .foregroundStyle(ScrimColor.muted)
                    if model.isQuotaStale, let fetchedAt = model.quotaFetchedAt {
                        Text(MenuBarCopy.storageStale(fetchedAt: fetchedAt, now: now))
                            .font(.system(size: MenuBarMetrics.smallestType))
                            .foregroundStyle(ScrimColor.muted)
                    }
                } else {
                    // Never blocks presentation on a network call, and never renders a zero it did
                    // not read.
                    Text(MenuBarCopy.storageQuotaUnknown)
                        .font(.system(size: MenuBarMetrics.denseType))
                        .foregroundStyle(ScrimColor.muted)
                }
            }

            MenuBarSection(title: MenuBarCopy.storageLocalSection) {
                MenuBarRow(
                    name: MenuBarCopy.storageDownloaded,
                    meta: ByteFormatting.string(model.localMaterializedBytes)
                )
                MenuBarRow(
                    name: MenuBarCopy.storageKeptOffline,
                    meta: ByteFormatting.string(model.keptOfflineBytes)
                )
                MenuBarRow(
                    name: MenuBarCopy.storageCached,
                    meta: ByteFormatting.string(model.cachedBytes)
                )
                if model.localMaterializedBytes > 0 {
                    MenuBarProgressBar(
                        fraction: Double(model.keptOfflineBytes)
                            / Double(model.localMaterializedBytes)
                    )
                    .frame(height: 8)
                }
                Text(MenuBarCopy.storageFootnote(itemsNotDownloaded: itemsNotDownloaded))
                    .font(.system(size: MenuBarMetrics.smallestType))
                    .foregroundStyle(ScrimColor.muted)
                if let freeUpSpace {
                    HStack {
                        Spacer(minLength: 0)
                        Button(EvictionCopy.freeUpSpaceAction, action: freeUpSpace)
                            .buttonStyle(MenuBarButtonStyle())
                    }
                }
            }
        }
    }
}

/// The pinned-roots section (`menubar-pinned-roots.html`, clause 17).
///
/// Every completion figure is **counted from the store's pin set** — items done over items known —
/// and a root whose subtree has not been enumerated renders `Queued` and `—`, never a predicted
/// total. Download does not recurse, so "known" grows as enumeration proceeds.
public struct PinnedRootsSection: View {
    private let rows: [PinnedRootRow]
    private let folders: Int
    private let bytes: Int64

    public init(rows: [PinnedRootRow], folders: Int, bytes: Int64) {
        self.rows = rows
        self.folders = folders
        self.bytes = bytes
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(MenuBarCopy.pinnedTitle)
                        .font(.system(size: MenuBarMetrics.bodyType, weight: .semibold))
                        .foregroundStyle(ScrimColor.ink)
                    Text(MenuBarCopy.pinnedSubtitle(folders: folders, bytes: bytes))
                        .font(.system(size: MenuBarMetrics.smallestType))
                        .foregroundStyle(ScrimColor.muted)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(ScrimColor.line2).frame(height: 1) }

            MenuBarSection {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        MenuBarRow(
                            name: row.name,
                            state: (MenuBarCopy.pinnedState(row.state), tone(for: row.state)),
                            meta: MenuBarCopy.pinnedBytes(row.residentBytes)
                        )
                        if case .filling = row.state, let fraction = row.fractionCompleted {
                            MenuBarProgressBar(fraction: fraction)
                        }
                    }
                }
            }

            MenuBarSection {
                MenuBarNotice(
                    title: MenuBarCopy.pinnedNoticeTitle,
                    body: MenuBarCopy.pinnedNoticeBody
                )
            }
        }
    }

    private func tone(for state: PinnedRootState) -> TransferStateTone {
        switch state {
        case .queued: return .waiting
        case .filling: return .active
        case .complete: return .done
        }
    }
}
