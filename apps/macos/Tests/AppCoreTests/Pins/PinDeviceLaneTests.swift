import XCTest

@testable import AppCore

/// SCR-0019's device lane: AC10 and AC18, present and explicitly skipped, each naming what it
/// needs and what would be measured. A criterion that cannot run here is parked, not quietly
/// dropped.
///
/// R-f is the honest summary of this file's existence: **most of the proof is off-device.** AC1–AC9
/// and AC11–AC17 run under `swift test` against fakes, and a green SPM suite is not evidence that
/// the marketed sentence — "the folders you chose are still there on a plane, and after a reboot" —
/// is true. These two are what would make it evidence.
final class PinDeviceLaneTests: XCTestCase {
    /// **AC10 — the marketed half of AC9, and the sentence `MARKETING-FEATURES.md` row 3 sells.**
    ///
    /// Pin a folder on a live domain, reboot the Mac, and assert after login that the root's pin,
    /// its membership counts and its completion figure are unchanged, and that the fill continues.
    ///
    /// What `swift test` covers instead is the mechanism the reboot exercises:
    /// `FillRunTests.testAFreshEngineResumesFromTheRowsAndRepeatsNothing` tears the handle down
    /// without a graceful shutdown and rebuilds over the same store file, which is the same
    /// question minus the kernel. What it cannot cover is that the extension is relaunched at all
    /// after login and that the domain survives it — both of which are the system's decisions.
    ///
    /// Recorded as a measured result with a written outcome, following SCR-0016 AC12(b)'s
    /// precedent: a reboot is not an automatable gate.
    func testAC10ThePinAndItsProgressSurviveAReboot() throws {
        throw XCTSkip(
            "AC10 is device-verified: a signed build, a registered domain, a live Drive account "
                + "and a physical reboot. UNRUN as of this merge. The durable half is covered by "
                + "FillRunTests.testAFreshEngineResumesFromTheRowsAndRepeatsNothing; what is "
                + "unmeasured is that macOS relaunches the extension after login and the fill "
                + "picks up. See docs/plans/plan-SCR-0019.md."
        )
    }

    /// **AC18 — the observable proof that the eager content policy reached the system.**
    ///
    /// Pin a folder in Finder, confirm the pre-flight, and assert the kept-offline decoration
    /// appears (SCR-0009 AC7), the subtree materializes, and a subsequent `evictItem` on the root
    /// **without unpinning** fails with `nonEvictableChildren`. That failure is the only external
    /// evidence there is: `contentPolicy` is a read-only property the system reads at its own
    /// discretion, and nothing in a unit test can show that it was read.
    ///
    /// Two things to know before writing the assertion.
    /// `NSFileProviderErrorNonEvictableChildren`'s `underlyingErrors` name the offenders by
    /// `NSURLErrorKey` — a **URL**, not an item identifier — and the list is documented as "capped
    /// to an implementation-defined number", so an assertion that the report names every blocker
    /// is asserting something the framework does not promise. Assert the error class and that the
    /// eviction was refused; treat the list as a sample.
    ///
    /// This is also gate zero's observation point (SCR-0015, `docs/decisions/recursive-offline.md`,
    /// which names no arm): whether the system materializes an already-enumerated subtree on its
    /// own when the root's policy changes. D1 ships the fill either way — it is idempotent, since
    /// clause 13 takes materialization from the system's own set — so what this measures is
    /// whether that fill turns out to be redundant, not whether it was needed.
    func testAC18TheEagerPolicyMakesTheSubtreeNonEvictable() throws {
        throw XCTSkip(
            "AC18 is device-verified: a signed build with a registered domain, a live Drive "
                + "account and Finder. UNRUN as of this merge. The store-side mechanism is "
                + "covered by ContentPolicyTests (the item answers the eager policy and stops "
                + "when unpinned) and PinEngineTests (membership is committed before the "
                + "working-set signal). What is unmeasured is that the system reads the policy at "
                + "all. See docs/plans/plan-SCR-0019.md."
        )
    }

    /// A7's fallback, recorded as a check rather than as an assumption.
    ///
    /// `waitForStabilization` is declared in `NSFileProviderManager.h` with no entitlement note,
    /// while the testing-mode requirement is stated in `NSFileProviderTesting.h` for the APIs
    /// declared there. If a device shows otherwise, R30 degrades to the working-set signal alone
    /// plus SCR-0016's re-drive loop absorbing the blocker — which is why `PinEngine`'s stabilizer
    /// is optional rather than required, and why nothing treats stabilization as a guarantee.
    func testA7WaitForStabilizationNeedsNoTestingModeEntitlement() throws {
        throw XCTSkip(
            "A7 is device-verified: call waitForStabilization from a Release-entitled build "
                + "against a registered domain and record whether it is refused. UNRUN as of this "
                + "merge; the header is the only evidence."
        )
    }
}
