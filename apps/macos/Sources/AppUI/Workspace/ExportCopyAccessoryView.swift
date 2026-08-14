import AppCore
import SwiftUI

/// Clause 17 and 21 — the format picker used as the `NSSavePanel` accessory, plus the two
/// sentences the panel itself cannot carry.
///
/// **It is an accessory, not a sheet.** Q3 put the export outside the domain, defaulting to
/// Downloads, so the destination is the save panel's job and the only thing left to choose is the
/// format. SCR-0010's `FPUIActionExtensionViewController` hosts this view — the host app is not a
/// possible receiver of a File Provider action, so "the action signals the host app, which
/// presents the sheet" is not a path that exists.
///
/// Clause 17's lossy labels are inline rather than footnoted: a Sheets `.csv` that drops every tab
/// but the first is a fact the user needs at the moment of choosing, not afterwards.
public struct ExportCopyAccessoryView: View {
    /// Everything the accessory renders, as one value.
    public struct State: Equatable {
        public let documentName: String
        public let targets: [ExportTarget]
        public let selected: ExportTarget?
        /// Drive's `size` for the document, already formatted, or nil where Drive gave none.
        /// **Not** the export payload size — clause 18's cap cannot be pre-flighted, and the copy
        /// says which number this is.
        public let driveSize: String?

        public init(
            documentName: String,
            targets: [ExportTarget],
            selected: ExportTarget?,
            driveSize: String? = nil
        ) {
            self.documentName = documentName
            self.targets = targets
            self.selected = selected
            self.driveSize = driveSize
        }
    }

    private let state: State
    private let onSelect: (ExportTarget) -> Void

    public init(state: State, onSelect: @escaping (ExportTarget) -> Void) {
        self.state = state
        self.onSelect = onSelect
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(WorkspaceDocsCopy.exportSheetTitle(state.documentName))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AuthPalette.ink)

            Picker(
                WorkspaceDocsCopy.exportFormatLabel,
                selection: Binding(
                    get: { state.selected?.mimeType ?? state.targets.first?.mimeType ?? "" },
                    set: { mimeType in
                        guard let target = state.targets.first(where: { $0.mimeType == mimeType })
                        else { return }
                        onSelect(target)
                    }
                )
            ) {
                ForEach(state.targets, id: \.mimeType) { target in
                    Text(label(for: target)).tag(target.mimeType)
                }
            }
            .labelsHidden()
            .font(.system(size: 13))

            hint(WorkspaceDocsCopy.exportDestinationHint)
            hint(WorkspaceDocsCopy.exportSnapshotHint)
            hint(WorkspaceDocsCopy.exportCeilingNote)
            if let driveSize = state.driveSize {
                hint(WorkspaceDocsCopy.driveSizeNote(driveSize))
            }
            hint(WorkspaceDocsCopy.exportedCopyIsLocked)
        }
        .padding(18)
        .frame(width: 420, alignment: .leading)
        .background(AuthPalette.panel)
    }

    /// Clause 17 — the lossy note rides on the option itself.
    private func label(for target: ExportTarget) -> String {
        guard let note = target.lossyNote else { return target.label }
        return "\(target.label) — \(note)"
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AuthPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// SCR-0010 R11's explanation, as this feature supplies it (clause 13).
///
/// The action appears on a Workspace-only selection, and invoking it downloads nothing — it opens
/// this and ends. `DESIGN.md` forbids implying a Google Doc is a file you can edit offline; a menu
/// item that silently vanishes says nothing at all, where this names the reason at the moment the
/// user asked for it.
public struct KeepOfflineExplanationView: View {
    private let onDismiss: () -> Void

    public init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(WorkspaceDocsCopy.keepOfflineTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AuthPalette.ink)
            Text(WorkspaceDocsCopy.keepOfflineExplanation)
                .font(.system(size: 13))
                .foregroundStyle(ScrimColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(WorkspaceDocsCopy.exportCancelButton, action: onDismiss)
                    .buttonStyle(QuietButtonStyle())
            }
        }
        .padding(22)
        .frame(width: 420, alignment: .leading)
        .background(AuthPalette.panel)
    }
}
