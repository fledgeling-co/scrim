import AppCore
import XCTest

@testable import AppUI

/// R12, R14, R18, R23 and R24 — the copy comes from the mocks, not from a rewrite, and the three
/// places it deliberately *departs* from them are asserted as departures rather than left to
/// drift back.
final class DomainCopyTests: XCTestCase {
    // MARK: - R23/R24 — Settings → Accounts

    func testAccountsCopyMatchesTheMock() {
        XCTAssertEqual(AccountsSettingsCopy.addAccountButton, "Add account…")
        XCTAssertEqual(AccountsSettingsCopy.signOutButton, "Sign out")
        XCTAssertEqual(AccountsSettingsCopy.signInButton, "Sign in")
        XCTAssertEqual(
            AccountsSettingsCopy.footnote,
            "Each account gets its own entry in the Finder sidebar. They sync independently — pausing one does not pause the other."
        )
        // The mock's own status wording for a signed-out row: a claim about the user's files.
        XCTAssertEqual(AccountsSettingsCopy.status(for: .signedOut), "signed out · local files kept")
    }

    /// R24 — the row for a domain the user turned off names where the switch is. It is the only
    /// response available: the property is `readonly`, so copy is the whole of the feature.
    func testTheDisabledRowNamesTheFixAndDoesNotBlameTheUser() throws {
        let explanation = try XCTUnwrap(
            AccountsSettingsCopy.explanation(for: .turnedOffInSystemSettings)
        )
        XCTAssertTrue(explanation.contains("System Settings"), explanation)
        XCTAssertTrue(explanation.contains("Turning it on there"), explanation)
        for blame in ["you turned", "you disabled", "error", "failed", "invalid"] {
            XCTAssertFalse(explanation.lowercased().contains(blame), explanation)
        }
    }

    /// DESIGN.md — the copy is about Drive and this Mac, never about our sync engine. A row that
    /// says "domain" or "File Provider" is describing our implementation to someone who did not
    /// ask.
    ///
    /// One exemption, and it is the interesting one: the System Settings pane is *called*
    /// "Login Items & Extensions › File Providers", and clause 24's whole job is naming where the
    /// switch is. Quoting Apple's own menu path is directing the user, not describing our
    /// machinery, so the quoted path is removed before the scan rather than the rule being
    /// dropped for that row.
    func testNoRowCopyMentionsOurMachinery() {
        let states: [AccountRow.State] = [
            .syncing, .signedOut, .turnedOffInSystemSettings, .unregisterable,
            .removalInterrupted(lastCompletedStep: .removeDomain), .orphanedLocation,
        ]
        let quotedSystemPath = "System Settings › General › Login Items & Extensions › File Providers"
        for state in states {
            let text = ((AccountsSettingsCopy.explanation(for: state) ?? "")
                + " " + AccountsSettingsCopy.status(for: state))
                .replacingOccurrences(of: quotedSystemPath, with: "")
            for jargon in ["domain", "file provider", "extension", "enumerat", "sync engine"] {
                XCTAssertFalse(
                    text.lowercased().contains(jargon),
                    "\(state) copy mentions '\(jargon)': \(text)"
                )
            }
        }
        // The exemption must be earning its keep: if the copy stops quoting the pane, the
        // substitution above silently stops doing anything and the scan quietly narrows.
        XCTAssertTrue(
            AccountsSettingsCopy.explanation(for: .turnedOffInSystemSettings)?
                .contains(quotedSystemPath) == true,
            "clause 24's row must still name the exact System Settings path"
        )
    }

    /// R21c — the repair row says it continues rather than starts over, because that is the
    /// behaviour and because a user who thinks it restarts will not press it.
    func testTheInterruptedRemovalRowSaysItContinues() throws {
        let explanation = try XCTUnwrap(
            AccountsSettingsCopy.explanation(for: .removalInterrupted(lastCompletedStep: nil))
        )
        XCTAssertTrue(explanation.contains("does not start over"), explanation)
        XCTAssertEqual(AccountsSettingsCopy.finishRemovingButton, "Finish removing this account")
    }

    // MARK: - R12/R14/R18 — the removal dialog

    func testRemovalDialogTitleAndBodyMatchTheMock() {
        XCTAssertEqual(
            RemoveAccountCopy.title(email: "luke@work.com"),
            "Remove luke@work.com?"
        )
        XCTAssertEqual(
            RemoveAccountCopy.body,
            "This removes the location from your Finder sidebar and stops syncing."
        )
        XCTAssertEqual(RemoveAccountCopy.keepFilesOption, "Keep downloaded files on this Mac")
        // R14 — the label stays. It does not become "remove everything".
        XCTAssertEqual(RemoveAccountCopy.removeFilesOption, "Remove downloaded files too")
        XCTAssertEqual(RemoveAccountCopy.confirmButton, "Remove")
        XCTAssertEqual(RemoveAccountCopy.cancelButton, "Cancel")
    }

    /// R12 — the mock's "2.7 GB" is **omitted**, not zeroed and not guessed. Summing the
    /// materialized set needs SCR-0006 and SCR-0016, and a figure that is silently wrong about
    /// how much disk a user is about to free is worse than no figure.
    func testNoSizeFigureAppearsAnywhereInTheDialog() {
        let everything = [
            RemoveAccountCopy.body,
            RemoveAccountCopy.keepFilesOption, RemoveAccountCopy.keepFilesHint,
            RemoveAccountCopy.removeFilesOption, RemoveAccountCopy.removeFilesHint,
            RemoveAccountCopy.unsyncedGuarantee,
        ].joined(separator: " ")
        for figure in ["GB", "MB", "KB", "bytes", "0 B"] {
            XCTAssertFalse(everything.contains(figure), "a size figure leaked in: \(everything)")
        }
        XCTAssertFalse(
            everything.contains(where: \.isNumber),
            "no number belongs in this dialog until SCR-0016 and SCR-0007 land"
        )
    }

    /// R14 — the mock's "Frees 2.7 GB. Everything remains in Google Drive." is replaced, because
    /// `.preserveDirtyUserData` keeps items with unsynced changes: the path frees less than the
    /// stated total and returns a non-`nil` preserved location holding them.
    func testTheRemoveFilesHintSaysWhatActuallyHappens() {
        XCTAssertEqual(
            RemoveAccountCopy.removeFilesHint,
            "Frees the space used by downloaded copies. Files with changes that haven't reached Drive are kept in a folder on this Mac."
        )
        XCTAssertFalse(RemoveAccountCopy.removeFilesHint.contains("Everything remains"))
    }

    /// R18 — the guarantee without the count, which is true unconditionally and needs no data.
    ///
    /// And the boundary of the guarantee: `.preserveDownloadedUserData` keeps downloaded bytes,
    /// dirty or not, and does *not* contractually keep a dirty change that was never downloaded.
    /// So the dialog must not promise that every unsynced change survives whichever option is
    /// chosen — the qualifier "not yet uploaded … kept" is what it can honestly say.
    func testTheUnsyncedGuaranteeIsStatedWithoutANumber() {
        XCTAssertEqual(
            RemoveAccountCopy.unsyncedGuarantee,
            "Anything not yet uploaded is kept, whichever option you choose."
        )
        XCTAssertFalse(RemoveAccountCopy.unsyncedGuarantee.contains("3 files"))
    }

    // MARK: - R17

    func testThePreservedLocationAffordanceExistsOnlyAsCopy() {
        XCTAssertEqual(RemoveAccountCopy.revealPreservedButton, "Reveal kept files in Finder")
        XCTAssertEqual(
            RemoveAccountCopy.removedConfirmation(email: "luke@work.com"),
            "luke@work.com is no longer in your Finder sidebar."
        )
    }
}
