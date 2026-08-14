import FileProvider
import Foundation
import XCTest

@testable import AppCore

/// The SCR-0011 criteria that cannot run in this harness, kept present and skipped with their
/// reason named rather than deleted.
///
/// `docs/TESTING.md` declares XCTest over SPM `AppCore` for `apps/macos`. It hosts neither Finder's
/// Kind column, nor LaunchServices with a competing client installed, nor a registered domain, nor
/// the FileProviderUI extension process — and every one of those is where this feature's remaining
/// claims would be observed.
final class WorkspaceDeviceLaneTests: XCTestCase {
    /// Clause 5 and the LaunchServices risk.
    ///
    /// Measured here on 2026-08-15: `UTType(importedAs:conformingTo:)` returns the declared
    /// identifier under `swift test` but reports `conforms(to: .data) == false`, because the test
    /// host has no declaration for the type and LaunchServices is where a conformance is
    /// registered. So the conformance is asserted against `Info-App.plist`
    /// (`WorkspaceDeclarationTests`) and the *rendering* is device-only.
    func testFinderShowsGoogleDocAsTheKindAndHidesTheStubExtension() throws {
        throw XCTSkip(
            """
            Clauses 5 and 7, device-gated. Needs a signed build with a registered domain and a \
            real Google account: a `vnd.google-apps.document` must appear in Finder as \
            "Quarterly plan" — no visible ".gdoc" — with Kind "Google Doc". Nothing in the \
            headers or the corpus establishes that an *imported* UTI's description renders in the \
            Kind column at all, which is why this is a measurement rather than an assumption. \
            The automatable halves run in WorkspaceDeclarationTests (the declaration is present, \
            imported, and conforms to public.data) and WorkspaceItemTests (the item reports \
            `.pathExtensionHidden` and the declared identifier).
            """
        )
    }

    /// The spec's own "LaunchServices contention" risk, whose mitigation is untested by
    /// construction: there is only one machine state in which it can be observed.
    func testGoogleDriveForDesktopKeepsItsOwnHandlerAssociation() throws {
        throw XCTSkip(
            """
            Clause 5's mitigation and Q7, device-gated. Needs a Mac with **both** Scrim and \
            Google Drive for desktop installed: opening a `.gdoc` must go to the user's existing \
            association, and Scrim must not have taken it. The mitigation — an imported \
            declaration with no `CFBundleDocumentTypes` claim and no `LSHandlerRank` — is asserted \
            statically in WorkspaceDeclarationTests; that the mitigation *works* is not assertable \
            without the second client.
            """
        )
    }

    /// Clause 12's premise rather than its answer.
    func testATerminalWriteToAStubReachesModifyItemAndIsRestored() throws {
        throw XCTSkip(
            """
            Clause 12, device-gated. Needs a registered domain: `echo x > "Quarterly plan.gdoc"` \
            from Terminal, after which the stub must be restored and the Drive document must be \
            unchanged. The tests assert what this feature returns *given* the call — success, \
            `shouldFetchContent`, no error, no Drive request, no conflict copy \
            (WorkspaceItemTests) — and that the restore stages the stub with no network \
            (WorkspaceStubProviderTests). They cannot prove the call arrives once `AllowsWriting` \
            is dropped, which is the half that needs a device.
            """
        )
    }

    /// Clause 13's and clause 16's surfaces, both of which live in SCR-0010's extension process.
    func testTheMenuOffersKeepOfflineAndExportCopyOnARealSelection() throws {
        throw XCTSkip(
            """
            Clauses 13 and 16, device-gated **and** cross-feature. A File Provider activation rule \
            is a static `NSPredicate` evaluated by the system against a registered domain, so \
            "the predicate reads `app.scrim.canExport`" and "Keep Offline appears on a \
            Workspace-only selection" are both observations of SCR-0010's menu. This feature \
            asserts the value it publishes (ExportTests) and the plan it computes when invoked \
            (OfflineSelectionTests); the menu that reads them is SCR-0010's to verify.
            """
        )
    }

    /// Q3's save panel, presented from a host that may not support one.
    func testTheExportSavePanelPresentsFromTheFileProviderUIExtension() throws {
        throw XCTSkip(
            """
            Clause 19 and Q3, device-gated. Needs SCR-0010's FileProviderUI extension running: an \
            `NSSavePanel` must present from `FPUIActionExtensionViewController` with \
            `ExportCopyAccessoryView` as its accessory, defaulting to Downloads. If it does not, \
            the fallback named in the plan is a directory-less format picker writing to Downloads \
            — the export itself is unaffected either way, because `ExportSession` takes the \
            destination as a parameter and is asserted against an injected directory \
            (ExportTests).
            """
        )
    }
}
