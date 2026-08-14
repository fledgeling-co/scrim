import AppCore
import XCTest

@testable import AppUI

/// R25 and the DESIGN.md writing rules, over the strings the action sheets actually render.
///
/// A substring guard catches regression and nothing more: whether the pre-flight *reads* as a
/// commitment rather than a download is a `design-review` judgement recorded there.
final class ActionCopyTests: XCTestCase {
    /// The catalog resolves a missing key to the key itself, so this is the positive control for
    /// every assertion below — without it, "the copy contains X" would fail loudly but "the copy
    /// does not contain Y" would pass on a raw key string.
    func testEveryActionStringResolvesRatherThanReturningItsOwnKey() {
        let keys =
            ActionIdentifier.allCases.map { ActionCatalog.declaration(for: $0).nameKey }
            + [
                "action.keepOffline.doc.title", "action.keepOffline.doc.body",
                "action.keepOffline.doc.skipped", "action.keepOffline.alreadyCovered",
                "action.preflight.title.named", "action.preflight.title.selection",
                "action.preflight.body", "action.preflight.body.atLeast",
                "action.preflight.freeAfter", "action.preflight.resume",
                "action.preflight.confirm", "action.preflight.blocked.title",
                "action.preflight.blocked.body", "action.cancel", "action.dismiss",
                "action.working", "action.openInDrive.opened",
                "action.exportCopy.preparing", "action.resolveConflict.preparing",
                "action.failure.title",
            ]
        for key in keys {
            XCTAssertNotEqual(
                StringCatalog.string(key),
                key,
                "\(key) is missing from the String Catalog and would render as its own key"
            )
        }
    }

    /// `DESIGN.md` §Writing — buttons say the outcome, never "OK".
    func testTheConfirmButtonSaysTheOutcome() {
        XCTAssertEqual(ActionCopy.preflightConfirm, "Keep offline")
        XCTAssertNotEqual(ActionCopy.preflightConfirm.lowercased(), "ok")
        XCTAssertNotEqual(ActionCopy.dismiss.lowercased(), "ok")
    }

    /// R25 — both real figures, and the item count, reach the sentence.
    func testThePreflightBodyCarriesBothFigures() {
        let body = ActionCopy.preflightBody(itemCount: 2_410, byteCount: 41_800_000_000, isExact: true)
        XCTAssertTrue(body.contains("2410") || body.contains("2,410"), body)
        XCTAssertTrue(body.contains("41.8 GB"), body)
    }

    /// A floor is never presented as a total. The "at least" wording is what keeps the one place
    /// this product puts a number in front of a decision from being a false claim.
    func testAnInexactEstimateSaysSo() {
        let exact = ActionCopy.preflightBody(itemCount: 10, byteCount: 1_000, isExact: true)
        let floor = ActionCopy.preflightBody(itemCount: 10, byteCount: 1_000, isExact: false)
        XCTAssertNotEqual(exact, floor)
        XCTAssertTrue(floor.lowercased().contains("at least"), floor)
        XCTAssertFalse(exact.lowercased().contains("at least"), exact)
    }

    /// R25 — the download resumes across sleep **and** restart. Sleep is the mock's claim;
    /// restart is DESIGN.md's "durable resume across a restart", and it is the half that makes a
    /// pin a commitment rather than a download.
    func testTheResumeSentenceCoversSleepAndRestart() {
        let resume = ActionCopy.preflightResume.lowercased()
        XCTAssertTrue(resume.contains("sleep"), ActionCopy.preflightResume)
        XCTAssertTrue(resume.contains("restart"), ActionCopy.preflightResume)
    }

    func testTheFreeSpaceLineCarriesBothFigures() {
        let line = ActionCopy.freeSpaceAfter(170_000_000_000, of: 512_000_000_000)
        XCTAssertTrue(line.contains("170 GB"), line)
        XCTAssertTrue(line.contains("512 GB"), line)
    }

    func testTheBlockedBodyCarriesTheWantedAndAvailableFigures() {
        let body = ActionCopy.blockedBody(byteCount: 41_800_000_000, freeNow: 12_000_000_000)
        XCTAssertTrue(body.contains("41.8 GB"), body)
        XCTAssertTrue(body.contains("12 GB"), body)
    }

    /// Names, not a count: "3 files were skipped" tells the user nothing they can act on.
    func testSkippedDocumentsAreNamedRatherThanCounted() {
        let line = try? XCTUnwrap(ActionCopy.skippedDocuments(["Q3 plan", "Budget"]))
        XCTAssertTrue(line?.contains("Q3 plan") == true, String(describing: line))
        XCTAssertTrue(line?.contains("Budget") == true, String(describing: line))
        XCTAssertNil(ActionCopy.skippedDocuments([]), "nothing skipped, nothing said")
        XCTAssertNil(ActionCopy.alreadyCovered(0))
    }

    /// The menu titles are the product's words, not the research's: `INDEX.md` row 28's "Keep
    /// Downloaded" is the corpus wording, and A1 settles on "Keep Offline".
    func testTheMenuTitlesAreTheProductsWords() {
        XCTAssertEqual(ActionCopy.actionName(.keepOffline), "Keep Offline")
        XCTAssertEqual(ActionCopy.actionName(.freeUpSpace), "Free Up Space")
        XCTAssertEqual(ActionCopy.actionName(.copyDriveLink), "Copy Drive Link")
        XCTAssertEqual(ActionCopy.actionName(.openInDrive), "Open in Google Drive")
        XCTAssertEqual(ActionCopy.actionName(.exportCopy), "Export Copy…")
        XCTAssertEqual(ActionCopy.actionName(.resolveConflict), "Resolve Conflict…")
    }

    /// R13 — a statically-titled "Retry Failed Items". `NSExtensionFileProviderActionName` is
    /// documented as localizable and nothing more; the `NSStringFormat` pair the mock's
    /// "Retry 2 failed items" would need is documented for *decoration* titles, not for these. The
    /// count appears in the result surface and the menu bar instead.
    func testRetryCarriesNoLiveCountInItsTitle() {
        let name = ActionCopy.actionName(.retryFailed)
        XCTAssertEqual(name, "Retry Failed Items")
        XCTAssertFalse(name.contains("%"), "a format specifier here would render literally")
        XCTAssertFalse(name.contains(where: \.isNumber))
    }

    /// `DESIGN.md` — the two are never styled as a pair, and no single string may pair them.
    /// `CopyLint` runs over the whole catalog; this is the assertion that the new strings were
    /// included in that sweep rather than added after it.
    func testTheNewStringsPassTheCopyLint() {
        let violations = CopyLint.violations(in: StringCatalog.values)
        XCTAssertTrue(violations.isEmpty, violations.map(\.description).joined(separator: "\n"))

        // The control: the lint can see a violation when one exists.
        XCTAssertFalse(
            CopyLint.violations(
                in: ["bad": "Free up space, or keep offline — they are opposites."]
            ).isEmpty
        )
    }

    /// `DESIGN.md` §"What the interface must never imply" — a Google Doc is not a file you can
    /// edit offline, and the explanation has to say why rather than only that it failed.
    func testTheWorkspaceDocExplanationSaysWhy() {
        let body = ActionCopy.workspaceDocBody.lowercased()
        XCTAssertTrue(body.contains("google doc"), ActionCopy.workspaceDocBody)
        XCTAssertTrue(
            body.contains("no file"),
            "the explanation must name the reason, not just refuse"
        )
        XCTAssertFalse(
            body.contains("error"),
            "nothing failed here — the user asked and we answered"
        )
    }
}
