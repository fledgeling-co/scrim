import XCTest

@testable import AppCore

/// The device lane of this spec's acceptance criteria: present and explicitly skipped, with the
/// reason named. A criterion that cannot run here is parked, not quietly dropped — and a test
/// deleted to keep a gate green is a failure wearing a pass.
///
/// The spec's harness preconditions apply to this lane only. Everything in the other suites runs
/// against `RecordingDomainManager` with no signing, no Keychain and no registered domain, which
/// is why they gate and these do not.
final class DomainDeviceLaneTests: XCTestCase {
    /// **AC5 — the experiment that settles the re-registration inference, and it has not been
    /// run.**
    ///
    /// Two sentences from `NSFileProviderManager.h` conflict when read literally: "if a domain
    /// with the same identifier already exists, `addDomain` will update the display name and
    /// hidden state of the domain and succeed", and "if that location already exists on disk this
    /// call will fail with the code `NSFileWriteFileExistsError`". A live registered domain
    /// necessarily has its replication directory on disk. The reading this feature is built on —
    /// sentence 1 governs a registered domain, sentence 2 governs a leftover directory — is
    /// **inference, not verification**, and it is the single largest dependency in the spec.
    ///
    /// It cannot be faked against a double: a doubled version would assert our own assumption
    /// back at us, which is worse than not asserting it. If the experiment shows that re-adding a
    /// live domain throws, `Reconciler`'s `.updateDisplayName` arm does not exist and it collapses
    /// into the clause 21b repair path — an implementation-blocking finding, not a test failure.
    /// The outcome is recorded in `docs/specs/spec-SCR-0004.md` either way.
    func testAC5ReAddingALiveDomainUpdatesItsDisplayName() throws {
        throw XCTSkip(
            "AC5 is device-verified: a signed Debug build carrying "
                + "com.apple.developer.fileprovider.testing-mode, registering a real domain with "
                + "testingModes = .alwaysEnabled. UNRUN as of this merge — the inference under "
                + "Reconciler.updateDisplayName is unverified. See "
                + "docs/plans/plan-SCR-0004.md § Manual checklist."
        )
    }

    /// AC4a — with the replication directory present on disk but the domain deregistered, `add`
    /// returns `NSFileWriteFileExistsError`, the app does not crash, and the repair leaves exactly
    /// one registered domain.
    ///
    /// AC4b is the gate and runs in `DomainCoordinatorTests`; this half needs a disk fixture that
    /// deregisters a domain while leaving its replication artefacts behind. The directory is
    /// understood to live under `~/Library/CloudStorage`, which is **observed convention, not
    /// documented API** — no Apple source in the corpus states the path — so nothing outside the
    /// fixture may depend on it.
    func testAC4aAddAgainstALeftoverReplicationDirectory() throws {
        throw XCTSkip(
            "AC4a is device-verified and best-effort: it needs a real replication directory left "
                + "on disk with the domain deregistered. AC4b is the gate and runs under "
                + "`swift test`. See docs/plans/plan-SCR-0004.md § Manual checklist."
        )
    }

    /// AC10b — `codesign -d --entitlements - --xml` on the Release app and extension binaries
    /// parses to a non-empty plist containing `com.apple.security.app-sandbox` and not the
    /// testing-mode key.
    ///
    /// The source half (AC10a) runs in `DomainEntitlementsTests`. This half needs signing
    /// credentials: this repo injects `DEVELOPMENT_TEAM` from the environment, so a machine
    /// without them produces an ad-hoc binary with **no entitlements at all** — which would pass
    /// the negative assertion while proving nothing, exactly the vacuous pass AC10's two-read
    /// split exists to prevent. A read yielding no entitlements fails rather than passes.
    func testAC10bReleaseBinariesCarryNoTestingModeEntitlement() throws {
        throw XCTSkip(
            "AC10b is device-verified: it needs Developer ID signing credentials, which this "
                + "repo injects from the environment. Without them the binary has no "
                + "entitlements and the check would pass vacuously. See "
                + "docs/plans/plan-SCR-0004.md § Manual checklist."
        )
    }

    /// R5 — the rendered sidebar string.
    ///
    /// `finder-sidebar-location.html` draws "Scrim — luke@rhodes.gg", but **no evidence in the
    /// corpus or the SDK establishes how macOS composes the visible string from `displayName`**.
    /// The tests assert `displayName` and nothing more; the rendered string is confirmed by eye on
    /// first run, and no product copy may depend on the prefix until it is.
    func testR5TheSidebarRowRendersTheAppNamePrefix() throws {
        throw XCTSkip(
            "R5's rendered string is unverified system behaviour, confirmed by eye on first run. "
                + "Tests assert `displayName` only. See docs/specs/spec-SCR-0004.md R5."
        )
    }
}
