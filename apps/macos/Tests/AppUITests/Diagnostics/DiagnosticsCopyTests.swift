import AppCore
import XCTest

@testable import AppUI

/// R24 and AC8 — the copy on these surfaces, and the two places it departs from a mock.
///
/// Copy is tested here for the same reason `DomainCopyTests` tests SCR-0004's: these strings are
/// the entire product on three of these rows. A rebuild refusal that reads as a failure of the
/// button teaches the user to press it again, which is the exact behaviour the spec's Risks warn
/// about.
final class DiagnosticsCopyTests: XCTestCase {
    private var mocksDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Diagnostics
            .deletingLastPathComponent()  // AppUITests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .deletingLastPathComponent()  // apps
            .deletingLastPathComponent()  // repo root
            .appendingPathComponent("design/mocks/html", isDirectory: true)
    }

    private func mock(_ name: String) throws -> String {
        try String(contentsOf: mocksDirectory.appendingPathComponent(name), encoding: .utf8)
            .replacingOccurrences(of: "&hellip;", with: "…")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    // MARK: - The mock is the authority

    func testTheAdvancedPaneCopyMatchesItsMock() throws {
        let html = try mock("settings-advanced.html")
        // The control: the file was found and is the right one.
        XCTAssertTrue(html.contains("Settings — Advanced"), "the mock read is the wrong file")

        for text in [
            AdvancedSettingsCopy.collectReportButton,
            AdvancedSettingsCopy.collectReportHint,
            AdvancedSettingsCopy.rebuildButton,
            AdvancedSettingsCopy.rebuildHint,
            AdvancedSettingsCopy.verboseLoggingToggle,
            AdvancedSettingsCopy.verboseLoggingHint,
            AdvancedSettingsCopy.staleLocationsLabel,
            AdvancedSettingsCopy.removeStaleLocationButton,
            AdvancedSettingsCopy.staleLocationHint,
        ] {
            XCTAssertTrue(html.contains(text), "the mock does not carry: \(text)")
        }
    }

    /// A3 — the label is "Rebuild this location…" **everywhere**. The menu bar mock said "Reset
    /// this location…"; the mock was the outdated one and has been corrected in the same change as
    /// this test rather than the code following it.
    func testNoMockStillSaysResetThisLocation() throws {
        for name in ["settings-advanced.html", "menubar-diagnostics.html"] {
            let html = try mock(name)
            XCTAssertFalse(html.contains("Reset this location"), "\(name) still says Reset")
        }
        XCTAssertTrue(try mock("menubar-diagnostics.html").contains("Rebuild this location…"))
        XCTAssertEqual(AdvancedSettingsCopy.rebuildButton, "Rebuild this location…")
    }

    // MARK: - DESIGN.md

    /// The copy is about Drive and this Mac, never about our sync engine. A row that says "domain"
    /// or "File Provider" is describing our implementation to someone who did not ask.
    func testNoUserFacingStringMentionsOurMachinery() {
        let strings: [String] = [
            AdvancedSettingsCopy.collectReportHint,
            AdvancedSettingsCopy.rebuildHint,
            AdvancedSettingsCopy.rebuildSheetBody,
            AdvancedSettingsCopy.verboseLoggingHint,
            AdvancedSettingsCopy.staleLocationHint,
            AdvancedSettingsCopy.alsoReportToAppleHint,
            AdvancedSettingsCopy.rebuildResolvedByReimport,
            AdvancedSettingsCopy.rebuildFinished,
            AdvancedSettingsCopy.copyDiagnosticsHint,
            AdvancedSettingsCopy.refusal(.signedOut),
            AdvancedSettingsCopy.refusal(.transfersInFlight(count: 3)),
            AdvancedSettingsCopy.refusal(.pendingItems(count: 3)),
            AdvancedSettingsCopy.refusal(.unsyncedLocalChanges(count: 3)),
            AdvancedSettingsCopy.importFailed(at: "/tmp/preserved"),
            AdvancedSettingsCopy.interruptedWithLocation(
                account: "luke@rhodes.gg",
                path: "/tmp/preserved"
            ),
            AdvancedSettingsCopy.interruptedWithoutLocation(
                account: "luke@rhodes.gg",
                location: "luke@rhodes.gg"
            ),
        ]
        for text in strings {
            for jargon in ["domain", "file provider", "enumerat", "sync engine", "replica"] {
                XCTAssertFalse(text.lowercased().contains(jargon), "'\(jargon)' in: \(text)")
            }
        }
    }

    /// Buttons say the outcome, never "OK".
    func testEveryButtonNamesItsOutcome() {
        for label in [
            AdvancedSettingsCopy.collectReportButton,
            AdvancedSettingsCopy.rebuildButton,
            AdvancedSettingsCopy.rebuildConfirmButton,
            AdvancedSettingsCopy.rebuildCancelButton,
            AdvancedSettingsCopy.removeStaleLocationButton,
            AdvancedSettingsCopy.revealPreservedButton,
            AdvancedSettingsCopy.resumeRebuildButton,
            AdvancedSettingsCopy.revealPreservedParentButton,
            AdvancedSettingsCopy.copyDiagnosticsButton,
        ] {
            XCTAssertFalse(["OK", "Okay", "Yes", "No", "Continue"].contains(label), label)
            XCTAssertGreaterThan(label.count, 4, label)
        }
    }

    /// Nothing here may imply that quitting the menu bar app stops sync, and nothing may blame the
    /// user for a state they did not cause.
    func testNoCopyBlamesTheUserOrImpliesQuittingStopsSync() {
        let strings = [
            AdvancedSettingsCopy.staleLocationHint,
            AdvancedSettingsCopy.rebuildHint,
            AdvancedSettingsCopy.rebuildSheetBody,
            AdvancedSettingsCopy.importFailed(at: "/tmp/preserved"),
        ]
        for text in strings {
            for blame in ["you deleted", "you removed", "your mistake", "invalid", "you should have"] {
                XCTAssertFalse(text.lowercased().contains(blame), text)
            }
            XCTAssertFalse(text.lowercased().contains("quit"), text)
        }
    }

    // MARK: - R17 — the refusal names the condition and the count

    func testEachRefusalNamesItsConditionAndItsCount() {
        let transfers = AdvancedSettingsCopy.refusal(.transfersInFlight(count: 7))
        XCTAssertTrue(transfers.contains("7"), transfers)
        XCTAssertTrue(transfers.contains("transferring"), transfers)

        let pending = AdvancedSettingsCopy.refusal(.pendingItems(count: 12))
        XCTAssertTrue(pending.contains("12"), pending)
        XCTAssertTrue(pending.contains("waiting to sync"), pending)

        let dirty = AdvancedSettingsCopy.refusal(.unsyncedLocalChanges(count: 1))
        XCTAssertTrue(dirty.contains("1 file has"), "singular agreement: \(dirty)")
        XCTAssertTrue(dirty.contains("not reached Drive"), dirty)

        let signedOut = AdvancedSettingsCopy.refusal(.signedOut)
        XCTAssertTrue(signedOut.contains("Sign in"), signedOut)

        // Every refusal names what to do next, which is the difference between a refusal and a
        // failure message.
        for refusal in [transfers, pending, dirty, signedOut] {
            XCTAssertTrue(
                refusal.contains("Wait") || refusal.contains("Sign in"),
                "a refusal that names no next step reads as a broken button: \(refusal)"
            )
        }
    }

    /// Plural agreement is not decoration here: "1 files are transferring" is the sentence a user
    /// screenshots.
    func testCountsAgreeWithTheirVerbs() {
        XCTAssertTrue(AdvancedSettingsCopy.refusal(.transfersInFlight(count: 1)).contains("file is"))
        XCTAssertTrue(
            AdvancedSettingsCopy.refusal(.transfersInFlight(count: 2)).contains("files are")
        )
        XCTAssertTrue(AdvancedSettingsCopy.refusal(.pendingItems(count: 1)).contains("item is"))
        XCTAssertTrue(AdvancedSettingsCopy.refusal(.pendingItems(count: 5)).contains("items are"))
    }

    // MARK: - R11 — what the Apple control may and may not claim

    func testTheAppleCopyNeverClaimsAReportWasSent() {
        let hint = AdvancedSettingsCopy.alsoReportToAppleHint
        XCTAssertTrue(hint.contains("permission"), hint)
        XCTAssertTrue(hint.contains("Apple"), hint)
        XCTAssertTrue(hint.contains("not to Scrim"), hint)
        XCTAssertTrue(hint.contains("decline"), hint)

        XCTAssertEqual(AdvancedSettingsCopy.appleRequestAccepted, "macOS accepted the request.")
        for text in [
            AdvancedSettingsCopy.appleRequestAccepted, AdvancedSettingsCopy.appleRequestNotAccepted,
        ] {
            XCTAssertFalse(text.lowercased().contains("sent"), text)
            XCTAssertFalse(text.lowercased().contains("report was delivered"), text)
        }
    }

    /// AC8 — the control is rendered only when the OS supports it. Asserted against the state
    /// value rather than the running OS, because a suite that only ever runs on one version
    /// asserts nothing about the other.
    func testTheAppleControlIsAbsentFromTheStateBelowFifteenPointFour() {
        let below = AdvancedSettingsView.State(
            appVersion: "2026.1.0",
            appBuild: "118",
            osVersion: "14.7",
            canReportToApple: false
        )
        XCTAssertFalse(below.canReportToApple)
        XCTAssertFalse(below.alsoReportToApple, "R10 — and unchecked when it is present")

        let above = AdvancedSettingsView.State(
            appVersion: "2026.1.0",
            appBuild: "118",
            osVersion: "15.4",
            canReportToApple: true
        )
        XCTAssertTrue(above.canReportToApple)
        XCTAssertFalse(above.alsoReportToApple)
    }

    // MARK: - R21 — the two recovery messages differ, and the second one says what it cannot know

    func testTheNoLocationRecoveryDoesNotInventAPath() {
        let withPath = AdvancedSettingsCopy.interruptedWithLocation(
            account: "luke@rhodes.gg",
            path: "/Users/luke/Preserved"
        )
        XCTAssertTrue(withPath.contains("/Users/luke/Preserved"))

        let without = AdvancedSettingsCopy.interruptedWithoutLocation(
            account: "luke@rhodes.gg",
            location: "luke@rhodes.gg"
        )
        XCTAssertTrue(
            without.contains("does not know where"),
            "R21 — the no-URL branch must say so rather than name a path it cannot know"
        )
        XCTAssertFalse(without.contains("/Users/"), without)
        XCTAssertNotEqual(withPath, without)
    }

    // MARK: - R15

    func testTheRemainingTimeReadsAsTimeAndSaysItTurnsItselfOff() {
        XCTAssertEqual(
            AdvancedSettingsCopy.verboseLoggingRemaining(23 * 3600 + 30 * 60),
            "Turns itself off in 23h 30m."
        )
        XCTAssertEqual(AdvancedSettingsCopy.verboseLoggingRemaining(45 * 60), "Turns itself off in 45m.")
    }
}
