#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import XCTest

    @testable import AppCore

    /// The SCR-0010 criteria that cannot be met off this machine, kept present and skipped with
    /// the reason named rather than deleted.
    ///
    /// Each one is in the plan's manual checklist. The skip message is the contract: a criterion
    /// that quietly disappeared would read, in a later audit, as one that passed.
    final class ActionDeviceLaneTests: XCTestCase {
        /// The one thing no off-device test can see, and the reason it is first on the checklist.
        ///
        /// `ActionDeclarationTests` proves the plists parse, that the actions sit under
        /// `NSExtension` → `NSExtensionFileProviderActions`, and that every rule is the one the
        /// catalog generates. What it cannot prove is that *the system agrees with that nesting*.
        /// The only precedent for it is Nextcloud's shipping FileProviderUIExt Info.plist; Apple's
        /// own sample shows the key with its enclosing context stripped. Wrong nesting hides all
        /// seven actions at once and looks exactly like a build problem.
        func testTheMenuActuallyShowsTheDeclaredActions() throws {
            throw XCTSkip(
                """
                Device: needs a signed build with a registered domain. Right-click each specimen \
                in Finder and confirm all seven appear on the right items — and that no system \
                “Download Now” item appears beside Keep Offline now that \
                NSExtensionFileProviderAllowsContextualMenuDownloadEntry is 0.
                """
            )
        }

        /// R4 — whether `NSExtensionFileProviderActionName` resolves a key through the declaring
        /// target's `InfoPlist.strings` at all. The header documents the value as localizable and
        /// stops there. If it does not resolve, the menu shows `app.scrim.action.keepOffline.name`
        /// and the fallback is one line per action: the base-language string in the plist body.
        func testActionNamesResolveThroughInfoPlistStrings() throws {
            throw XCTSkip(
                """
                Device: needs a signed build. Confirm the menu reads “Keep Offline”, not \
                “app.scrim.action.keepOffline.name”. Fallback if not: move the English into the \
                plist body and keep the strings file for ActionCopy's echo.
                """
            )
        }

        /// Q5's un-cited arm. Sandboxed macOS processes are generally free to write the general
        /// pasteboard, but nothing in the corpus says so for the `fileproviderd` sandbox
        /// specifically. `PasteboardWriting` is where it fails closed: a refused write records an
        /// error row and leaves the pasteboard untouched (AC16, asserted off-device with the write
        /// stubbed to fail).
        func testTheGeneralPasteboardIsWritableFromTheExtensionSandbox() throws {
            throw XCTSkip(
                """
                Device: needs a signed, sandboxed build. Copy Drive Link on a cloud-only item, \
                then paste. If the write is refused, SCR-0008 owns the request-row fallback.
                """
            )
        }

        /// `FPUIActionExtensionContext` inherits `openURL:completionHandler:` and does not mark it
        /// unavailable, where it *does* mark `completeRequestReturningItems:` unavailable — so the
        /// absence is meaningful. That is not the same as it working from a view service.
        ///
        /// R-g's point is the half worth testing deliberately: **with the menu bar app quit**.
        /// Neither link action crosses to the host, so quitting it must not break either.
        func testOpenURLLaunchesABrowserFromTheViewService() throws {
            throw XCTSkip(
                """
                Device: needs a signed build. Quit the Scrim menu bar app, then Open in Google \
                Drive on a cloud-only item and confirm the browser opens.
                """
            )
        }

        /// AC12's third check. The first two run off-device (`performAction` is never entered for
        /// the four UI identifiers; those four appear only in the UI bundle's plist); this one is
        /// a process list plus a linked-framework read, and neither can be faked here.
        func testTheUIActionsRunInTheirOwnProcess() throws {
            throw XCTSkip(
                """
                Device: invoke Export Copy…, then confirm an FPUIActionExtension process exists \
                for the request and that `otool -L` on the File Provider extension binary shows \
                no AppKit window entry point.
                """
            )
        }

        /// AC13's device half. The committed Release entitlements file is parsed off-device; what
        /// a signed binary actually carries is a different claim.
        func testTheSignedUIExtensionCarriesNoTestingModeEntitlement() throws {
            throw XCTSkip(
                """
                Device: `codesign -d --entitlements - --xml` on the Release ScrimFileProviderUI \
                binary. A read yielding no entitlements fails rather than passes.
                """
            )
        }

        /// Q6, and it is not verified at all. R18 has already reduced to naming and copy, so the
        /// answer changes the grouping and nothing else.
        func testDeclarationOrderGroupsTheMenu() throws {
            throw XCTSkip(
                """
                Device, and unverified either way: whether the system honours plist declaration \
                order for grouping. If it does not, Keep Offline and Free Up Space are kept apart \
                by their names and copy alone (DESIGN.md — never styled as a pair).
                """
            )
        }

        /// Q10. R11 sidesteps it by completing rather than cancelling on the explanation path;
        /// this would confirm the reasoning rather than change the code.
        func testCancelRequestDoesNotDrawASecondSystemAlert() throws {
            throw XCTSkip(
                """
                Device: cancel the pre-flight and confirm Finder draws no error of its own over \
                the sheet. R11 already avoids the question on every non-cancellation path.
                """
            )
        }

        /// The skips above are only worth anything if this file is actually reached — a suite that
        /// failed to build would report nothing at all rather than eight skips.
        func testTheDeviceLaneIsPresent() {
            XCTAssertEqual(ActionIdentifier.allCases.count, 7)
        }
    }
#endif
