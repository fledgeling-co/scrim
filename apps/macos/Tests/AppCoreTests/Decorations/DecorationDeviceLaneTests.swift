import XCTest

@testable import AppCore

/// SCR-0009's device lane: AC7, AC8 and AC9, present and explicitly skipped, each naming what it
/// needs. A criterion that cannot run here is parked, not quietly dropped — and a test deleted to
/// keep a gate green is a failure wearing a pass.
///
/// All three need the same thing: a signed Debug build carrying
/// `com.apple.developer.fileprovider.testing-mode`, a registered domain, and a person looking at a
/// Finder window. There is no scripted Finder-render harness, and there is no honest way to fake
/// one — a double would assert our own assumptions back at us, and the assumptions are precisely
/// what is unverified.
///
/// What *is* under `swift test` is deliberately the part that would fail first:
/// `DecorationDeliveryTests` holds working-set membership and the single signal, which is the
/// mechanism AC7 measures; `DecorationResolverTests` holds the badge each state resolves to;
/// `ItemDecorationsTests` holds the array actually arriving on the emitted item.
final class DecorationDeviceLaneTests: XCTestCase {
    /// **AC7 — does a decoration change reach Finder at all, and how fast?** This is the Q2
    /// measurement and the ship gate.
    ///
    /// Pin a folder; the kept-offline badge appears within 30 seconds with no Finder relaunch,
    /// remount or domain re-add. Inject a quota error on one child; that child becomes
    /// needs-attention within 30 seconds while its siblings stay kept-offline. Clear it; it
    /// reverts.
    ///
    /// **If it fails, check working-set membership before touching the resolver.** The whole
    /// delivery path is membership plus one `signalEnumerator(for: .workingSet)` call: per-container
    /// signalling is discarded on a replicated extension, `contentVersion` must not move (the
    /// system would re-download the file to redraw a badge), and `metadataVersion` derives from
    /// Drive fields a local pin does not touch. The documented remedy — a local component in
    /// SCR-0005's `metadataVersion` derivation — does **not** help an item that is not in the
    /// working set, so measure membership first and re-measure before changing SCR-0005.
    func testAC7BadgeAppearsAndUpdatesInFinderWithin30Seconds() throws {
        throw XCTSkip(
            "AC7 is device-verified: a signed Debug build with "
                + "com.apple.developer.fileprovider.testing-mode, a registered domain and a live "
                + "Drive account. UNRUN as of this merge — whether the working-set signal is "
                + "sufficient for Finder to redraw is inferred from NSFileProviderManager.h, not "
                + "measured. See docs/plans/plan-SCR-0009.md § Manual checklist."
        )
    }

    /// AC8 — unpinning removes the badge from the folder and from every descendant that had no
    /// independent pin, within 30 seconds and with no relaunch, against a tree containing at least
    /// one independently-pinned descendant which must keep its badge.
    ///
    /// The store half is a gate: `pin_membership` attributes each descendant to the root that put
    /// it there, so an independently-pinned child keeps a row when its ancestor's goes, and
    /// `DecorationDeliveryTests.testKeptOfflineFollowsPinMembershipAndNotTheLocalCache` asserts
    /// the resolver reads it. What is unverified is the removal reaching Finder — the same
    /// question as AC7, in the clearing direction, which is the direction a stale badge reads as
    /// "the unpin did not work".
    func testAC8UnpinClearsTheBadgeFromEveryInheritingDescendant() throws {
        throw XCTSkip(
            "AC8 is device-verified: the same signed build and registered domain as AC7, plus a "
                + "fixture tree with an independently-pinned descendant. See "
                + "docs/plans/plan-SCR-0009.md § Manual checklist."
        )
    }

    /// AC9 — the greyscale contact sheet. Every shipped `Badge` over a file icon and a folder
    /// icon, at 16, 32 and 512pt, light and dark, and once in greyscale. Pass rule: (a) at 16pt
    /// each badge is identifiable from silhouette alone in greyscale; (b) neither is confusable
    /// with the system's cloud or pie glyph at any size; (c) each meets `DESIGN.md`'s contrast
    /// floor against both Finder backgrounds. Any failing cell is a blocker.
    ///
    /// `DecorationArtworkTests` holds what a machine can: the fills are token values, the dark
    /// variants are the dark token values, and the two badges are different primitives rather
    /// than one primitive in two colours. It cannot judge legibility, and it does not claim to —
    /// a rendered comparison against the system glyphs is the whole of (b).
    func testAC9GreyscaleContactSheetAtThreeSizesInBothAppearances() throws {
        throw XCTSkip(
            "AC9 is a human visual gate: rendered badges over real Finder icons at 16/32/512pt, "
                + "light, dark and greyscale, read against DESIGN.md's contrast floor and its "
                + "writing rules (clause 15). See docs/plans/plan-SCR-0009.md § Manual checklist."
        )
    }
}
