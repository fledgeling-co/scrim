import AppCore
import SwiftUI

/// R11 — Keep Offline invoked where nothing can be downloaded.
///
/// The action is *shown* on a Google Doc and explains itself on invoke, rather than being hidden.
/// An activation rule decides display, not enablement, and there is no documented way to draw a
/// custom action disabled — so the mock's greyed-out entry is not buildable as drawn. Hiding it
/// would destroy the correction `DESIGN.md` asks for: the interface must not imply a Google Doc is
/// a file you can edit offline, and an absent menu item teaches nothing.
///
/// It finishes with `completeRequest()`. Nothing failed — the user asked and we answered — and
/// returning an error would invite Finder to draw its own alert over this sheet.
public struct WorkspaceDocSheet: View {
    private let skippedDocumentNames: [String]
    private let alreadyCoveredCount: Int
    private let dismiss: () -> Void

    public init(
        skippedDocumentNames: [String],
        alreadyCoveredCount: Int,
        dismiss: @escaping () -> Void
    ) {
        self.skippedDocumentNames = skippedDocumentNames
        self.alreadyCoveredCount = alreadyCoveredCount
        self.dismiss = dismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: ScrimSpace.md) {
            Text(ActionCopy.workspaceDocTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ScrimColor.ink)

            Text(ActionCopy.workspaceDocBody)
                .font(.system(size: 13))
                .foregroundStyle(ScrimColor.ink)

            if let skipped = ActionCopy.skippedDocuments(skippedDocumentNames) {
                Text(skipped)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ScrimColor.muted)
            }
            if let covered = ActionCopy.alreadyCovered(alreadyCoveredCount) {
                Text(covered)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ScrimColor.muted)
            }

            HStack {
                Spacer()
                Button(ActionCopy.dismiss, action: dismiss)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(ScrimSpace.lg)
        .frame(minWidth: 420, alignment: .leading)
        .background(ScrimColor.panel)
    }
}
