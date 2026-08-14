import AppCore
import SwiftUI

/// Every user-facing string this feature ships, held as constants so the screens and their lint
/// read the same text and a reword shows up as a diff rather than as quiet drift from the mocks.
///
/// `settings-workspace-docs.html` is the authority for the Settings pane and
/// `finder-workspace-doc.html` for the export sheet. **Two strings depart from those mocks
/// deliberately, and both are decisions the mocks predate:**
///
/// - **Where the copy lands.** The mock says "Saves a copy beside the original". Q3 decided the
///   export lands *outside* the domain, defaulting to Downloads through an `NSSavePanel` — because
///   the brief's own reason for this feature is that presenting an export as the authoritative
///   document causes "misleading edit semantics and silent data loss", and same-folder placement
///   is exactly that arrangement.
/// - **The size.** The mock says "This one is 1.4 MB" next to the 10 MB cap, which reads as a
///   pre-flight. Drive's `size` *is* populated for editor files, but it is the document's size in
///   Drive and **not** the `files.export` payload size, so it cannot pre-flight the cap. It is
///   shown labelled as Drive's size, and the cap is stated separately.
public enum WorkspaceDocsCopy {
    // MARK: - Clause 25 — Settings → Google Docs

    public static let settingsTitle = "Google Docs"

    public static let representationLabel = "In Finder, show them as"
    /// Clause 25 — a **single** stated behaviour, rendered as explanatory text rather than as a
    /// radio group with one live option. The mock's second radio (a mirrored export refreshed on
    /// change) is out of scope; a one-option radio group is a control that implies a choice
    /// nobody has.
    public static let representationValue = "Links that open in your browser"
    public static let representationHint =
        "What Google's own app does. Always current, never conflicts."

    public static let exportFormatLabel = "Export format"
    public static let exportFormatHint =
        "The format Export Copy starts on. You can pick another one each time."

    public static let ceilingLabel = "Exports stop at 10 MB"
    /// The pane is where clause 14 puts discoverability: the reason is readable without invoking
    /// anything.
    public static let ceilingHint =
        "Google will not convert a document larger than that. Scrim keeps the browser link for "
        + "those and names them in the sync status list. An exported copy is a snapshot — editing "
        + "it does not change the original."

    // MARK: - Clause 13 / SCR-0010 R11 — Keep Offline on a Workspace selection

    /// The action **is** shown on a Workspace-only selection, and this is why. An action that
    /// silently vanishes teaches the user nothing about why; naming the reason at the moment they
    /// ask for it is the house voice.
    public static let keepOfflineTitle = "A Google Doc has no file to download"
    public static let keepOfflineExplanation =
        "Docs, Sheets and Slides live in Drive, not on this Mac — there are no bytes here to keep. "
        + "They open in your browser and are always current. To hold a version on this Mac, use "
        + "Export Copy."

    /// Clause 13/15 — the mixed-selection report. It names what was skipped rather than counting
    /// it away, and it is about the user's Drive rather than about our scheduler.
    public static func mixedSelectionReport(kept: Int, skipped: [SkippedWorkspaceItem]) -> String {
        let names = skipped.prefix(3).map(\.displayName).joined(separator: ", ")
        let remainder = skipped.count - min(3, skipped.count)
        let tail = remainder > 0 ? " and \(remainder) more" : ""
        let noun = skipped.count == 1 ? "item" : "items"
        return
            "Keeping \(kept) \(kept == 1 ? "file" : "files") on this Mac. \(skipped.count) Google "
            + "\(noun) skipped — \(names)\(tail) — because they live in Drive and have no bytes here."
    }

    // MARK: - Clause 17, 19, 21 — the export sheet and its save panel

    public static func exportSheetTitle(_ documentName: String) -> String {
        "Export “\(documentName)”"
    }

    /// Clause 21 and Q3, in one sentence each. The first says where it goes, the second says what
    /// it is — both are things the user cannot infer from a format picker.
    public static let exportDestinationHint =
        "Choose where to put the copy. Downloads is the default."
    public static let exportSnapshotHint =
        "The copy is a snapshot. Editing it does not change the document in Drive."

    public static let exportButton = "Export"
    public static let exportCancelButton = "Cancel"
    /// Clause 16's action, as it appears in the Finder menu. Named here so the `Info.plist` scan
    /// and the lint check the same string the menu shows.
    public static let exportActionName = "Export Copy…"

    /// The cap, stated on the sheet as well as in Settings — the sheet is where a user meets it.
    public static let exportCeilingNote = "Google will not convert a document over 10 MB."

    /// Drive's `size`, labelled as Drive's size. It is **not** the export payload size and the
    /// sentence says so, because the mock's unlabelled "This one is 1.4 MB" reads as a pre-flight
    /// against the cap and no API can supply that number.
    public static func driveSizeNote(_ formattedSize: String) -> String {
        "Drive lists this document as \(formattedSize). The converted copy will differ."
    }

    /// Clause 18's specific failure — never the generic transfer error.
    public static let exportTooLarge =
        "This document is over Google's 10 MB conversion limit, so there is no copy to save. The "
        + "browser link still works."
    public static func exportFailed(_ detail: String) -> String {
        "Google could not convert this document: \(detail). The browser link still works."
    }

    /// Clause 20 — said plainly, because a file that will not open for editing without a
    /// permission change is a surprise otherwise.
    public static let exportedCopyIsLocked =
        "The copy is marked read-only so an edit to it is deliberate rather than accidental."

    // MARK: - The audited set

    /// Every constant above, paired with the name it is declared under.
    ///
    /// It exists so the copy lint has something total to scan: a lint that walked the source for
    /// string literals would have to decide what counts as user-facing, and a lint that scanned a
    /// hand-written subset would silently miss whatever was added last.
    /// `WorkspaceDocsCopyTests` asserts this list names **every** `public static` declaration in
    /// this file, so forgetting to add one fails rather than passing quietly.
    public static let auditedStrings: [(name: String, value: String)] = [
        ("settingsTitle", settingsTitle),
        ("representationLabel", representationLabel),
        ("representationValue", representationValue),
        ("representationHint", representationHint),
        ("exportFormatLabel", exportFormatLabel),
        ("exportFormatHint", exportFormatHint),
        ("ceilingLabel", ceilingLabel),
        ("ceilingHint", ceilingHint),
        ("keepOfflineTitle", keepOfflineTitle),
        ("keepOfflineExplanation", keepOfflineExplanation),
        ("exportDestinationHint", exportDestinationHint),
        ("exportSnapshotHint", exportSnapshotHint),
        ("exportButton", exportButton),
        ("exportCancelButton", exportCancelButton),
        ("exportActionName", exportActionName),
        ("exportCeilingNote", exportCeilingNote),
        ("exportTooLarge", exportTooLarge),
        ("exportedCopyIsLocked", exportedCopyIsLocked),
        // The three formatters, rendered with representative arguments so their fixed text is
        // scanned too. A format string nobody rendered is a string the lint never read.
        ("exportSheetTitle", exportSheetTitle("Quarterly plan")),
        ("driveSizeNote", driveSizeNote("1.4 MB")),
        ("exportFailed", exportFailed("the document is still processing")),
        (
            "mixedSelectionReport",
            mixedSelectionReport(
                kept: 2,
                skipped: [
                    SkippedWorkspaceItem(
                        fileId: "d1",
                        displayName: "Quarterly plan",
                        kind: .document
                    )
                ]
            )
        ),
    ]
}
