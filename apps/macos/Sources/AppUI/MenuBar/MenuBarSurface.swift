import AppCore
import SwiftUI

/// Which panel the popover is showing. The three detail mocks — accounts, storage, kept offline —
/// are the same popover chrome, reached from the rows that name them, so nothing here is a second
/// window and nothing is a mode the user can get stuck in.
public enum MenuBarPanel: String, CaseIterable, Sendable {
    case accounts
    case storage
    case pinnedRoots
}

/// The whole menu-bar surface: the popover, plus the three panels it can show.
public struct MenuBarSurface: View {
    private let state: MenuBarViewState
    private let now: Date
    private let onPause: () -> Void
    private let onResume: () -> Void
    private let onRetryPartial: () -> Void
    private let onCancel: (TransferRow) -> Void
    private let onShowAllTransfers: () -> Void
    private let onOpenInFinder: () -> Void
    private let onSignIn: () -> Void

    @State private var panel: MenuBarPanel?

    public init(
        state: MenuBarViewState,
        now: Date = Date(),
        onPause: @escaping () -> Void = {},
        onResume: @escaping () -> Void = {},
        onRetryPartial: @escaping () -> Void = {},
        onCancel: @escaping (TransferRow) -> Void = { _ in },
        onShowAllTransfers: @escaping () -> Void = {},
        onOpenInFinder: @escaping () -> Void = {},
        onSignIn: @escaping () -> Void = {}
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
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let panel {
                Button(MenuBarCopy.back) { self.panel = nil }
                    .buttonStyle(.plain)
                    .font(.system(size: MenuBarMetrics.denseType))
                    .foregroundStyle(ScrimColor.cool)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                detail(panel)
            } else {
                MenuBarPopover(
                    state: state,
                    now: now,
                    onPause: onPause,
                    onResume: onResume,
                    onRetryPartial: onRetryPartial,
                    onCancel: onCancel,
                    onShowAllTransfers: onShowAllTransfers,
                    onOpenInFinder: onOpenInFinder,
                    onSignIn: onSignIn
                )
                panelLinks
            }
        }
        .frame(width: MenuBarMetrics.popoverWidth, alignment: .leading)
        .background(ScrimColor.panel)
    }

    @ViewBuilder
    private func detail(_ panel: MenuBarPanel) -> some View {
        switch panel {
        case .accounts:
            AccountsSection(rows: state.accounts)
        case .storage:
            if let storage = state.storage {
                StorageSection(
                    model: storage,
                    itemsNotDownloaded: state.itemCountTotal,
                    now: now
                )
            }
        case .pinnedRoots:
            PinnedRootsSection(
                rows: state.pinnedRoots,
                folders: state.keptOfflineFolders,
                bytes: state.keptOfflineBytes
            )
        }
    }

    private var panelLinks: some View {
        MenuBarSection {
            ForEach(MenuBarPanel.allCases, id: \.self) { target in
                Button { panel = target } label: {
                    MenuBarRow(name: MenuBarCopy.panelTitle(target))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
