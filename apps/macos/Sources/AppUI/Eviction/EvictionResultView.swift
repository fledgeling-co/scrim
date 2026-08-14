import AppCore
import SwiftUI
import SyncStore

/// Clause 18 — the partial-result surface (`state-partial-eviction.html`).
///
/// The mock's four elements, and no fifth: a headline of bytes freed against bytes considered, a
/// subhead counting the items left alone, one row per blocker with its name and its mono-styled
/// state string, and one explanatory line about what would be lost and when to retry.
///
/// **The blockers are described as things the system protected, not as user faults** (clause 19).
/// A file open in another app and a file whose upload Drive has not accepted are both cases of
/// something being looked after; wording them as refusals would be blaming the user for the
/// product working correctly. Nothing here is styled as an error and no decoration is changed —
/// eviction blockers are deliberately not routed to SCR-0018's attention list (out of scope).
public struct EvictionResultView: View {
    private let report: EvictionRunReport

    public init(report: EvictionRunReport) {
        self.report = report
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CauseHeader(
                title: EvictionCopy.headline(report.run),
                subtitle: EvictionCopy.leftAlone(report.blockers)
            )

            if !report.blockers.isEmpty {
                MenuBarSection(title: EvictionCopy.blockersHeading) {
                    ForEach(report.blockers, id: \.itemIdentifier) { blocker in
                        MenuBarRow(
                            name: EvictionCopy.blockerName(blocker),
                            // `.waiting`, never `.error`. The item was kept, not failed.
                            state: (EvictionCopy.reason(blocker.reason), .waiting)
                        )
                    }
                    Text(EvictionCopy.footnote)
                        .font(.system(size: MenuBarMetrics.smallestType))
                        .foregroundStyle(ScrimColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if report.run.bytesConsidered == 0 {
                MenuBarSection {
                    Text(EvictionCopy.nothingToRemove)
                        .font(.system(size: MenuBarMetrics.denseType))
                        .foregroundStyle(ScrimColor.ink2)
                }
            }

            if let capped = EvictionCopy.capped(report.run) {
                MenuBarSection {
                    MenuBarNotice(body: capped)
                }
            }

            // Clause 11 — said only when this run actually ended a commitment.
            if !report.run.clearedPinRoots.isEmpty {
                MenuBarSection {
                    MenuBarNotice(body: EvictionCopy.unpinned)
                }
            }
        }
        .frame(width: MenuBarMetrics.popoverWidth, alignment: .leading)
        .background(ScrimColor.panel)
    }
}

/// Clause 17 — the pin set alone is over the ceiling, so nothing was removed.
///
/// A state rather than a silence: a proactive pass that could not get under the limit and said
/// nothing would read as a ceiling that quietly stopped working. It offers the one action that
/// can change the outcome and no other, because there is nothing else the user can do here.
public struct PinnedExceedsCeilingView: View {
    private let pinnedBytes: Int64
    private let ceiling: Int64

    public init(pinnedBytes: Int64, ceiling: Int64) {
        self.pinnedBytes = pinnedBytes
        self.ceiling = ceiling
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuBarSection {
                Text(
                    EvictionCopy.pinnedExceedsCeiling(pinnedBytes: pinnedBytes, ceiling: ceiling)
                )
                .font(.system(size: MenuBarMetrics.denseType))
                .foregroundStyle(ScrimColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: MenuBarMetrics.popoverWidth, alignment: .leading)
        .background(ScrimColor.panel)
    }
}
