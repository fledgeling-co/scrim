import Foundation

/// R9 — the menu bar popover's **Copy diagnostics**.
///
/// A plain-text summary of the six checklist rows and the metadata around them, put on the
/// pasteboard. Deliberately lighter than R1 and **not a substitute for it**: it has no logs, no
/// counts per error code and no manifest, and the copy in the popover says so.
///
/// It is built from the same `DiagnosticsReport` the `.zip` is built from, which is the only
/// reason R5–R7 hold for it too. A second summariser reading the raw inputs would be a second
/// redaction boundary, and the second one is always the one that leaks.
public enum DiagnosticsSummary {
    public static func plainText(for report: DiagnosticsReport) -> String {
        var lines: [String] = []
        lines.append("Scrim diagnostics")
        lines.append(
            "Collected \(ISO8601DateFormatter().string(from: report.collectedAt)) · "
                + "Scrim \(report.environment.appVersion) (\(report.environment.appBuild)) · "
                + "macOS \(report.environment.osVersion)"
        )
        if let expires = report.verboseLogging.expiresAt {
            lines.append(
                "Verbose sync logging is on until "
                    + ISO8601DateFormatter().string(from: expires)
            )
        }
        lines.append("")

        lines.append("Sync status")
        if report.checklist.isEmpty {
            lines.append("  (no rows were available at the time this was copied)")
        }
        for row in report.checklist {
            if let detail = row.detail, !detail.isEmpty {
                lines.append("  \(row.title): \(row.state) — \(detail)")
            } else {
                lines.append("  \(row.title): \(row.state)")
            }
        }
        lines.append("")

        for domain in report.domains {
            lines.append("Location \(domain.displayName)")
            lines.append(
                "  \(domain.itemsEnumerated) items · \(domain.pinnedRoots) kept offline · "
                    + "\(domain.pendingItems) waiting"
            )
            lines.append(
                "  connected: \(domain.isDisconnected ? "no" : "yes") · "
                    + "turned on in System Settings: \(domain.userEnabled ? "yes" : "no") · "
                    + "account signed in: \(domain.hasAccountRow ? "yes" : "no")"
            )
            for error in domain.errors {
                lines.append(
                    "  \(error.errorClass) ×\(error.occurrenceCount)"
                        + (error.isFault ? " (needs attention)" : " (normal operation)")
                )
            }
        }

        if !report.notes.isEmpty {
            lines.append("")
            lines.append("Notes")
            for note in report.notes { lines.append("  \(note)") }
        }

        return lines.joined(separator: "\n")
    }
}
