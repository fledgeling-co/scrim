import AppCore
import SwiftUI

/// Clause 25 — Settings → Google Docs.
///
/// Three fields, in the order `settings-workspace-docs.html` puts them: what these items are in
/// Finder, which format an export starts on, and the 10 MB cap. The pane exists mostly for the
/// third: clause 14 makes it where the reason is discoverable **without invoking anything**, so a
/// user who wonders why Keep Offline said what it said has somewhere to read it.
///
/// **"In Finder, show them as" is static text, not a control.** The mock draws two radios and only
/// one of them ships — the mirrored-export mode is out of scope. A radio group with a single live
/// option is a control that implies a choice nobody has, so the shipped pane states the behaviour
/// and explains it instead.
public struct WorkspaceDocsSettingsView: View {
    private let exportFamily: ExportFamily
    private let onSelectExportFamily: (ExportFamily) -> Void

    public init(
        exportFamily: ExportFamily,
        onSelectExportFamily: @escaping (ExportFamily) -> Void
    ) {
        self.exportFamily = exportFamily
        self.onSelectExportFamily = onSelectExportFamily
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(WorkspaceDocsCopy.settingsTitle)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(AuthPalette.ink)

            field(WorkspaceDocsCopy.representationLabel) {
                Text(WorkspaceDocsCopy.representationValue)
                    .font(.system(size: 13))
                    .foregroundStyle(AuthPalette.ink)
                hint(WorkspaceDocsCopy.representationHint)
            }

            field(WorkspaceDocsCopy.exportFormatLabel) {
                Picker(
                    WorkspaceDocsCopy.exportFormatLabel,
                    selection: Binding(get: { exportFamily }, set: onSelectExportFamily)
                ) {
                    ForEach(ExportFamily.allCases, id: \.self) { family in
                        Text(family.label).tag(family)
                    }
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .font(.system(size: 13))
                hint(WorkspaceDocsCopy.exportFormatHint)
            }

            field(WorkspaceDocsCopy.ceilingLabel) {
                hint(WorkspaceDocsCopy.ceilingHint)
            }

            Divider().padding(.vertical, 4)

            field("Format Preview") {
                VStack(alignment: .leading, spacing: 12) {
                    ExportCopyAccessoryView(
                        state: ExportCopyAccessoryView.State(
                            documentName: "Document Preview",
                            targets: ExportFormatCatalog.knownTargets,
                            selected: ExportFormatCatalog.knownTargets.first
                        ),
                        onSelect: { _ in }
                    )
                    KeepOfflineExplanationView(onDismiss: {})
                }
            }
        }
        .padding(24)
        .frame(width: 560, alignment: .leading)
        .background(AuthPalette.paper)
    }

    @ViewBuilder
    private func field<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(AuthPalette.muted)
                .frame(width: 150, alignment: .trailing)
            VStack(alignment: .leading, spacing: 6) { content() }
            Spacer(minLength: 0)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AuthPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
