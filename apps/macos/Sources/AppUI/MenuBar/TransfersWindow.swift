import AppCore
import SwiftUI

/// The expanded transfers list (`menubar-transfers-expanded.html`, clause 16, A4).
///
/// A separate `Window` scene rather than a popover variant: the mock draws a titlebar window, and a
/// popover that can grow to hundreds of rows is the failure this avoids. The compact "last N" list
/// already lives in the syncing popover.
///
/// A failed row **never reads only "Failed"** — the row type carries its reason non-optionally, and
/// every failed row offers `Try again` and `Reveal in Finder`.
public struct TransfersWindow: View {
    private let groups: TransferGroups
    private let header: TransferListHeader
    private let onRetry: (FailedTransferRow) -> Void
    private let onReveal: (FailedTransferRow) -> Void

    public init(
        groups: TransferGroups,
        header: TransferListHeader,
        onRetry: @escaping (FailedTransferRow) -> Void = { _ in },
        onReveal: @escaping (FailedTransferRow) -> Void = { _ in }
    ) {
        self.groups = groups
        self.header = header
        self.onRetry = onRetry
        self.onReveal = onReveal
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if header.showsTruncationNotice {
                    // AC13 — the list is not presented as complete, and the header renders no total.
                    MenuBarSection {
                        MenuBarNotice(body: MenuBarCopy.truncatedNotice)
                    }
                }
                if !groups.downloading.isEmpty {
                    group(MenuBarCopy.downloadingGroup(groups.downloading.count), rows: groups.downloading)
                }
                if !groups.uploading.isEmpty {
                    group(MenuBarCopy.uploadingGroup(groups.uploading.count), rows: groups.uploading)
                }
                if !groups.needsAttention.isEmpty {
                    MenuBarSection(
                        title: MenuBarCopy.needsAttentionGroup(groups.needsAttention.count)
                    ) {
                        ForEach(groups.needsAttention) { failed in
                            failedRow(failed)
                        }
                    }
                }
                if !groups.done.isEmpty {
                    group(MenuBarCopy.doneGroup(groups.done.count), rows: groups.done)
                }
            }
        }
        .frame(minWidth: MenuBarMetrics.windowWidth, minHeight: 360)
        .background(ScrimColor.panel)
    }

    private func group(_ title: String, rows: [TransferRow]) -> some View {
        MenuBarSection(title: title) {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 2) {
                    MenuBarRow(
                        name: row.name,
                        state: (
                            MenuBarCopy.transferState(row.state),
                            TransferStateTone.tone(for: row.state)
                        ),
                        meta: byteText(row)
                    )
                    if case .active = row.state, let fraction = row.fractionCompleted {
                        MenuBarProgressBar(fraction: fraction)
                    }
                }
            }
        }
    }

    /// Clause 16 — a failed row always offers both, and the reason it carries is non-optional. The
    /// two titles are declared here so the view and its test read the same list.
    public static let failedRowActionTitles = [
        MenuBarCopy.tryAgain,
        MenuBarCopy.revealInFinder,
    ]

    private func failedRow(_ failed: FailedTransferRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MenuBarNotice(tone: .bad, title: failed.row.name, body: failed.reason)
            HStack(spacing: 8) {
                Button(Self.failedRowActionTitles[0]) { onRetry(failed) }
                    .buttonStyle(MenuBarButtonStyle())
                Button(Self.failedRowActionTitles[1]) { onReveal(failed) }
                    .buttonStyle(.plain)
                    .font(.system(size: MenuBarMetrics.denseType))
                    .foregroundStyle(ScrimColor.cool)
            }
        }
    }

    private func byteText(_ row: TransferRow) -> String {
        guard let total = row.totalBytes, total > 0 else {
            return ByteFormatting.string(row.bytesTransferred)
        }
        if case .complete = row.state { return ByteFormatting.string(total) }
        return ByteFormatting.pair(row.bytesTransferred, of: total)
    }
}
