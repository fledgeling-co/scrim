import XCTest

@testable import AppCore

/// SCR-0008's device and build lanes. Each criterion is present and explicitly skipped with the
/// reason named — a criterion that cannot run here is parked, not quietly dropped.
///
/// A gate that cannot run is not a gate that passed, and these three genuinely cannot: they need a
/// signed build, a registered domain, and a real transfer.
final class MenuBarDeviceLaneTests: XCTestCase {
    /// AC1 — with the host quit (`pgrep -x Scrim` empty), a download started in Finder runs to
    /// completion and the file materializes.
    ///
    /// The assertable half is here as `testTheHostIssuesNoTeardownOnTermination`: this app declares
    /// no termination hook at all, so there is no `disconnect` and no domain mutation to review.
    func testAC1SyncContinuesWithTheHostQuit() throws {
        throw XCTSkip(
            "AC1 is device-verified: signed build, a registered domain, a real Drive account and a "
                + "recorded run. See docs/plans/plan-SCR-0008.md § Manual checklist."
        )
    }

    /// AC7 — with sync paused, Finder displays the passed reason string for the domain.
    ///
    /// The header does not itself promise that Finder renders `localizedReason`; the research
    /// corpus does. That is why this is a recorded screenshot rather than an assertion.
    func testAC7FinderDisplaysThePauseReason() throws {
        throw XCTSkip(
            "AC7 is device-verified: a registered domain and a screenshot of Finder showing "
                + "\"\(PauseReason.userInitiated)\". See docs/plans/plan-SCR-0008.md § Manual checklist."
        )
    }

    /// AC14 — on hardware with a real domain, starting a download moves the menu bar readout within
    /// 5s and it keeps moving.
    ///
    /// This is the end-to-end check that clause 5's retain rule holds against the real framework.
    /// `GlobalProgressObserverTests` proves ownership; only hardware proves KVO delivery.
    func testAC14TheReadoutMovesAgainstTheRealFramework() throws {
        throw XCTSkip(
            "AC14 is device-verified: a registered domain and a real transfer. A unit test can "
                + "prove the observer owns the Progress; it cannot prove the framework delivers KVO."
        )
    }

    /// AC17 — the Release-configuration **built product's** entitlements, read with
    /// `codesign -d --entitlements`.
    ///
    /// The source file is asserted below, which is a different claim: it is what the build was told
    /// to sign, not what the signature carries.
    func testAC17ReleaseProductEntitlements() throws {
        throw XCTSkip(
            "AC17 inspects a signed Release build with `codesign -d --entitlements`; `swift test` "
                + "produces no signed product. See docs/plans/plan-SCR-0008.md § Manual checklist."
        )
    }

    /// B2 — the animated `syncing` glyph's idle cost through `MenuBarExtra`, measured in
    /// Instruments.
    ///
    /// Decided as not a blocker: clause 24 already carries a defined static fallback, so the
    /// measurement changes the animation, not the architecture.
    func testB2AnimatedGlyphIdleCost() throws {
        throw XCTSkip(
            "B2 is an Instruments measurement on a continuously animating MenuBarExtra label. If "
                + "idle cost is unacceptable, clause 24's static glyph applies and the host does not "
                + "change."
        )
    }

    // MARK: - The halves that are assertable here

    /// Clause 28 / AC17's source half — the entitlements the app target is built with.
    func testTheAppTargetCarriesTheClause28Entitlements() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // MenuBar
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Signing/App.entitlements")
        let data = try Data(contentsOf: url)
        let plist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        XCTAssertEqual(plist["com.apple.security.app-sandbox"] as? Bool, true)
        XCTAssertEqual(plist["com.apple.security.network.client"] as? Bool, true)
        XCTAssertEqual(
            plist["com.apple.security.application-groups"] as? [String],
            [SharedIdentifiers.appGroup]
        )
        XCTAssertEqual(
            plist["keychain-access-groups"] as? [String],
            [SharedIdentifiers.keychainAccessGroup]
        )
        // Never in a Release build. Debug may carry it.
        XCTAssertNil(plist["com.apple.developer.fileprovider.testing-mode"])
    }

    /// Clause 2's assertable half. The host must issue no teardown, `disconnect`, or domain mutation
    /// on termination — so there is no termination hook in the sources at all.
    func testTheHostIssuesNoTeardownOnTermination() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // MenuBar
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Sources", isDirectory: true)

        let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        var scanned = 0
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            scanned += 1
            let source = try String(contentsOf: url, encoding: .utf8)
            XCTAssertFalse(
                source.contains("applicationWillTerminate"),
                "\(url.lastPathComponent): quitting must not stop, pause or degrade sync"
            )
            XCTAssertFalse(
                source.contains("NSApplicationDelegateAdaptor"),
                "\(url.lastPathComponent): an app delegate is where a teardown hook would appear"
            )
        }
        XCTAssertGreaterThan(scanned, 20, "the scan must actually have read the tree")
    }
}
