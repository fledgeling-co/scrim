import AppCore
import SwiftUI

/// The sync-status checklist rows (`menubar-diagnostics.html`, clauses 24–26).
///
/// **Rows only.** The two buttons beneath them — Copy diagnostics and Reset this location — are
/// SCR-0014's, and this view deliberately renders neither.
///
/// The glyphs are shapes before they are colours (`DESIGN.md`, "State is a shape, not a fill"):
/// a tick, a rotating arrow, a hollow circle, a cross and a question mark are five distinct
/// silhouettes in greyscale at 16px, which is the size Finder and this popover both render at.
public struct SyncChecklistView: View {
    private let entries: [ChecklistEntry]
    private let account: String?

    public init(entries: [ChecklistEntry], account: String? = nil) {
        self.entries = entries
        self.account = account
    }

    public init(input: ChecklistInput, account: String? = nil) {
        self.init(entries: SyncChecklist.entries(for: input), account: account)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CauseHeader(title: StringCatalog.string("checklist.title"), subtitle: account)
            MenuBarSection {
                ForEach(entries) { entry in
                    MenuBarRow(
                        icon: Self.glyph(entry.state),
                        name: CauseCopy.checklistRow(entry.row),
                        meta: entry.detail ?? CauseCopy.checklistState(entry.state)
                    )
                    .foregroundStyle(Self.tone(entry.state))
                }
            }
        }
        .frame(width: MenuBarMetrics.popoverWidth, alignment: .leading)
        .background(ScrimColor.panel)
    }

    /// Distinct outlines first; colour only reinforces.
    static func glyph(_ state: ChecklistState) -> String {
        switch state {
        case .ok: return "✓"
        case .inProgress: return "↻"
        case .waiting: return "○"
        case .failed: return "✕"
        case .unknown: return "?"
        }
    }

    static func tone(_ state: ChecklistState) -> Color {
        switch state {
        case .ok: return ScrimColor.good
        case .inProgress: return ScrimColor.lamp
        case .waiting, .unknown: return ScrimColor.muted
        case .failed: return ScrimColor.bad
        }
    }
}
