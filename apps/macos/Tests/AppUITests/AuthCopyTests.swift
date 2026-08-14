import XCTest

@testable import AppCore
@testable import AppUI

/// Spec R26–R28 — the copy comes from the mocks, not a rewrite. These assert the strings a
/// designer signed off, so a well-meaning reword shows up as a failing test rather than as a
/// quiet drift away from `design/mocks/html/`.
final class AuthCopyTests: XCTestCase {
    // R26 — design/mocks/html/onboarding-connect.html
    func testConnectCopyMatchesTheMock() {
        XCTAssertEqual(ConnectAccountCopy.waitingBadge, "waiting for the browser")
        XCTAssertEqual(ConnectAccountCopy.waitingTitle, "Finish signing in your browser")
        XCTAssertEqual(
            ConnectAccountCopy.waitingBody,
            "Google only allows sign-in in a real browser, so Scrim never sees your password."
        )
        XCTAssertEqual(ConnectAccountCopy.reopenButton, "Open the page again")
        XCTAssertEqual(ConnectAccountCopy.cancelButton, "Cancel")
        XCTAssertEqual(ConnectAccountCopy.failureTitle, "Sign-in didn't complete")
        XCTAssertEqual(
            ConnectAccountCopy.failureBody,
            "The browser closed before Google sent us back. Nothing was changed — try again."
        )
    }

    // R27 — design/mocks/html/auth-repair.html
    func testRepairCopyMatchesTheMock() {
        XCTAssertEqual(AuthRepairCopy.badge, "repair")
        XCTAssertEqual(AuthRepairCopy.title, "Sign in again to keep syncing")
        XCTAssertEqual(AuthRepairCopy.signInButton, "Sign in")
        XCTAssertEqual(AuthRepairCopy.removeAccountButton, "Remove this account…")
    }

    /// R27 — names the account and says when the connection ended.
    func testRepairSubtitleNamesTheAccountAndWhenItEnded() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let subtitle = AuthRepairCopy.subtitle(
            email: "luke@work.com",
            endedAt: now.addingTimeInterval(-7200),
            now: now
        )
        XCTAssertTrue(subtitle.hasPrefix("luke@work.com — Google ended the connection "), subtitle)
        XCTAssertTrue(subtitle.contains("2 hours ago"), subtitle)
        // DESIGN.md § Writing — revocation is never presented as an application fault.
        XCTAssertFalse(subtitle.lowercased().contains("error"))
        XCTAssertFalse(subtitle.lowercased().contains("failed"))
    }

    /// R27 — states what is preserved locally, and does not invent a number when the sync
    /// layer that owns those counts has not shipped.
    func testPreservedSentence() {
        XCTAssertEqual(
            AuthRepairCopy.preserved(bytesOnDisk: 2_700_000_000, pendingUploads: 3),
            "Nothing has been lost. 2.7 GB is still on this Mac, and 3 files with changes are waiting to upload. They will go up as soon as you sign in."
        )
        let unknown = AuthRepairCopy.preserved(bytesOnDisk: nil, pendingUploads: nil)
        XCTAssertTrue(unknown.hasPrefix("Nothing has been lost."))
        XCTAssertFalse(unknown.contains("GB"))
    }

    /// R2 — an unconfigured build states the remedy rather than failing generically.
    func testNotConfiguredPhaseCarriesARemedy() {
        let view = ConnectAccountView(
            phase: .failed(.notConfigured),
            notConfiguredRemedy: ClientID.remedy,
            onOpenAgain: {},
            onCancel: {}
        )
        _ = view.body
        XCTAssertTrue(ClientID.remedy.contains("SCRIM_GOOGLE_CLIENT_ID"))
    }
}
