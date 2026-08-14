import AppCore
import SwiftUI

/// The conflict list from `menubar-conflicts.html` (clauses 16, 19).
///
/// **The pill is `--bad`, not `--lamp`.** The mock drew `pill-lamp`; `DESIGN.md` reserves the lamp
/// for materialization — "progress, the fill boundary, pinned state, the primary action. Spending
/// it on decoration spends the one thing that means something" — and SCR-0009 clause 4 already pins
/// needs-attention to `--bad`. As drawn, the *same* condition would have badged `--bad` in Finder
/// and pilled `--lamp` here. B2 settled it as one colour across both surfaces; the mock was edited
/// and `DESIGN.md` was not.
///
/// Every string comes from `Localizable.xcstrings` (SCR-0008 clause 27), which is the artefact
/// AC12's lint runs over. A view that inlined a literal would be invisible to the gate.
public struct ConflictsSection: View {
    private let rows: [ConflictRow]
    private let onAction: (ConflictRow, ConflictAction) -> Void

    public init(
        rows: [ConflictRow],
        onAction: @escaping (ConflictRow, ConflictAction) -> Void = { _, _ in }
    ) {
        self.rows = rows
        self.onAction = onAction
    }

    public var body: some View {
        if !rows.isEmpty {
            MenuBarSection {
                VStack(alignment: .leading, spacing: 2) {
                    Text(MenuBarCopy.conflictsTitle(count: rows.count))
                        .font(.system(size: MenuBarMetrics.bodyType, weight: .semibold))
                        .foregroundStyle(ScrimColor.ink)
                    // Not conditional on anything. It is true in every state this list can be in,
                    // and it is the sentence the whole feature exists to be able to write.
                    Text(MenuBarCopy.conflictsSubtitle)
                        .font(.system(size: MenuBarMetrics.denseType))
                        .foregroundStyle(ScrimColor.ink2)
                }
            }
            ForEach(rows) { row in
                MenuBarSection {
                    ConflictRowView(row: row, onAction: onAction)
                }
            }
        }
    }
}

struct ConflictRowView: View {
    let row: ConflictRow
    let onAction: (ConflictRow, ConflictAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(row.originalName)
                    .font(.system(size: MenuBarMetrics.bodyType))
                    .foregroundStyle(ScrimColor.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                ConflictPill()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(MenuBarCopy.conflictCopySaved)
                    .font(.system(size: MenuBarMetrics.denseType))
                    .foregroundStyle(ScrimColor.muted)
                Text(row.conflictCopyName)
                    .font(.scrimMono(MenuBarMetrics.smallestType))
                    .foregroundStyle(ScrimColor.ink2)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            ForEach(detailLines, id: \.self) { line in
                Text(line)
                    .font(.system(size: MenuBarMetrics.denseType))
                    .foregroundStyle(ScrimColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !row.actions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(row.actions, id: \.rawValue) { action in
                        Button(MenuBarCopy.conflictAction(action)) { onAction(row, action) }
                            .buttonStyle(MenuBarButtonStyle())
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// The extra sentences a row carries, in a fixed order so the layout does not jump between
    /// renders of the same record.
    var detailLines: [String] {
        var lines: [String] = []
        if row.kind == .closedByDeletion { lines.append(MenuBarCopy.conflictClosedByDeletion) }
        if row.isEitherSideTrashed { lines.append(MenuBarCopy.conflictTrashed) }
        if row.cause == .uploadRace { lines.append(MenuBarCopy.conflictUploadRace) }
        if let edited = MenuBarCopy.conflictEditedBoth(
            local: row.localModifiedAt,
            remote: row.remoteModifiedAt
        ) {
            lines.append(edited)
        }
        return lines
    }
}

/// The `both kept` pill. Its own type rather than `MenuBarPill`, which is keyed on `AccountPill`
/// and would need a case that means nothing to an account.
struct ConflictPill: View {
    var body: some View {
        Text(MenuBarCopy.conflictPill)
            .font(.scrimMono())
            .kerning(0.5)
            .textCase(.uppercase)
            .foregroundStyle(ScrimColor.bad)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(ScrimColor.bad.opacity(0.12))
            .clipShape(Capsule())
    }
}
