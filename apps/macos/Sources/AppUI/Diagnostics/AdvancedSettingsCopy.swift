import AppCore
import SwiftUI

/// R24 — every string on the Advanced pane, held as constants so the screen and its test read the
/// same text and a reword shows up as a diff rather than as quiet drift from the mocks.
///
/// `settings-advanced.html` is the authority for the three field labels, the two button titles and
/// the three hints. Two places depart from a mock deliberately and both are recorded:
///
/// - **A3** — the label is "Rebuild this location…" everywhere. `menubar-diagnostics.html` said
///   "Reset this location…"; the mock was the outdated one and has been corrected rather than
///   followed.
/// - **A8** — the stale-location list had no mock. It has one now, added in the same change as
///   this file, because a spec-only surface is a surface nobody has looked at.
public enum AdvancedSettingsCopy {
    public static let title = "Advanced"

    // MARK: - R1 — the bundle

    public static let diagnosticsLabel = "Diagnostics"
    public static let collectReportButton = "Collect a report…"
    public static let collectReportHint =
        "Asks macOS for its own sync logs alongside ours. Nothing is sent anywhere — you get a file to attach."
    /// R1 — what the save panel offers to call the file.
    public static func savePanelPrompt(_ suggestedName: String) -> String {
        "Save \(suggestedName)"
    }

    /// R9 — the menu bar's lighter action, and the sentence that keeps it from reading as a
    /// substitute for the bundle.
    public static let copyDiagnosticsButton = "Copy diagnostics"
    public static let copyDiagnosticsHint =
        "Copies the sync status as text. For anything more than that, collect a report in Settings."

    // MARK: - R10–R12 — the secondary Apple action

    public static let alsoReportToAppleLabel = "Also send a report to Apple"
    /// R11 — three claims, all of them true, and none of them "a report was sent".
    public static let alsoReportToAppleHint =
        "macOS asks your permission first, then sends its own report to Apple — not to Scrim. macOS may decline, and it will not tell us either way."
    public static let appleRequestAccepted = "macOS accepted the request."
    public static let appleRequestNotAccepted =
        "macOS did not take the request this time. Your saved report is unaffected."

    // MARK: - R16, R17, R20, R21 — rebuild

    public static let rebuildLabel = "If Finder looks wrong"
    /// A3 — this exact string, on every surface.
    public static let rebuildButton = "Rebuild this location…"
    public static let rebuildHint =
        "Removes and re-adds the Finder location, keeping downloaded files. Fixes stale entries left behind by a macOS upgrade or an old install."
    /// The sheet says what macOS does and what it means for the user's files (R24).
    public static let rebuildSheetTitle = "Rebuild this location?"
    public static let rebuildSheetBody =
        "Scrim first asks macOS to re-read this location, which changes nothing on this Mac. If that does not fix it, macOS removes the location and adds it back. Files you have downloaded are kept and put back where they were; nothing is deleted."
    public static let rebuildConfirmButton = "Rebuild this location"
    public static let rebuildCancelButton = "Leave it as it is"

    /// R17 — the refusal names the condition and how many items it covers.
    ///
    /// Every one of these describes what is happening to the user's files rather than what our
    /// preflight decided, and every one names what to do next. The spec's Risks say users will
    /// reach for Rebuild for problems it cannot solve; a refusal that reads as a failure of the
    /// button teaches them to press it again.
    public static func refusal(_ refusal: RebuildRefusal) -> String {
        switch refusal {
        case .signedOut:
            return "This account is signed out. Sign in first — rebuilding a signed-out location would leave it empty in Finder."
        case let .transfersInFlight(count):
            return
                "\(count) \(count == 1 ? "file is" : "files are") transferring right now. Rebuilding would interrupt \(count == 1 ? "it" : "them"). Wait for the transfers to finish and try again."
        case let .pendingItems(count):
            return
                "\(count) \(count == 1 ? "item is" : "items are") still waiting to sync. Rebuilding now would lose \(count == 1 ? "that change" : "those changes"). Wait until this location is up to date."
        case let .unsyncedLocalChanges(count):
            return
                "\(count) \(count == 1 ? "file has" : "files have") changes on this Mac that have not reached Drive yet. Rebuilding keeps downloaded files but not those changes. Wait until they have uploaded."
        }
    }

    public static let rebuildResolvedByReimport =
        "macOS re-read this location and it looks right again. Nothing was removed."
    public static let rebuildFinished =
        "This location has been rebuilt. Files you had downloaded are back where they were."

    /// R20 — the preserved directory, named, with the action that opens it.
    public static let revealPreservedButton = "Reveal preserved files"
    public static func importFailed(at path: String) -> String {
        "macOS would not take the downloaded files back into the rebuilt location. They are safe and untouched at \(path) — Scrim has not deleted anything. Move them back yourself, or leave them and let this location download again."
    }

    /// R21, first case — the interrupted rebuild whose preserved location is known.
    public static func interruptedWithLocation(account: String, path: String) -> String {
        "A rebuild of \(account) did not finish. The files that were downloaded are at \(path). You can carry on from where it stopped, or open that folder first."
    }
    /// R21, second case — the crash landed inside the removal, so there is no path to name.
    ///
    /// It says so plainly rather than guessing. A wrong path sends the user looking in the one
    /// place their files are not.
    public static func interruptedWithoutLocation(account: String, location: String) -> String {
        "A rebuild of \(account) did not finish, and it stopped at the moment macOS was moving the downloaded files for \(location). Scrim does not know where they were put — macOS only says once the move is done. Open the folder macOS keeps them in to look."
    }
    public static let resumeRebuildButton = "Carry on rebuilding"
    public static let revealPreservedParentButton = "Open the folder macOS uses"

    // MARK: - R13–R15 — verbose logging

    public static let loggingLabel = "Logging"
    public static let verboseLoggingToggle = "Verbose sync logging"
    public static let verboseLoggingHint =
        "Slows sync noticeably. Turn it on only while reproducing a problem."
    /// R15 — the remaining time, while on. It turns itself off, and the copy says so, because a
    /// setting that quietly stays on is a setting that quietly slows someone's Mac for a month.
    public static func verboseLoggingRemaining(_ remaining: TimeInterval) -> String {
        let hours = Int(remaining) / 3600
        let minutes = (Int(remaining) % 3600) / 60
        if hours > 0 {
            return "Turns itself off in \(hours)h \(minutes)m."
        }
        return "Turns itself off in \(minutes)m."
    }

    // MARK: - R23 — the stale-location list

    public static let staleLocationsLabel = "Locations with no account"
    public static let removeStaleLocationButton = "Remove this location"
    public static let staleLocationHint =
        "This location has no account behind it — usually the leftovers of an account that was removed, or an install that did not finish. Removing it keeps the files already downloaded on this Mac."
}
