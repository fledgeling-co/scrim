import XCTest

@testable import AppCore

/// SCR-0016's device lane: AC10, AC11 and AC12(b), present and explicitly skipped, each naming
/// what it needs and what would be measured. A criterion that cannot run here is parked, not
/// quietly dropped.
///
/// The honest summary of this file's existence: **the only call in this feature that removes a
/// user's bytes cannot be exercised off-device.** `evictItem` needs a registered domain, and the
/// URL the failure names cannot be manufactured — a live `~/Library/CloudStorage` path is not
/// documented API and the translation through `getIdentifierForUserVisibleFileAtURL:` needs the
/// system to own the file. AC1–AC9 and AC12(a) run under `swift test` against fakes, and a green
/// SPM suite is not evidence that the report a user reads is true of their disk. These three are
/// what would make it evidence.
final class EvictionDeviceLaneTests: XCTestCase {
    /// **AC10 — the report a user actually reads, from a single Finder invoke.**
    ///
    /// Materialize a folder holding one file held open by another process and one file modified
    /// locally whose upload Drive has not accepted, invoke Free Up Space from the Finder menu, and
    /// assert the host presents a partial result naming exactly those two items and no others. The
    /// re-drive loop (clause 7) is what makes that possible from one invoke: the first error stops
    /// at the first blocker, and `underlyingErrors` is "capped to an implementation-defined
    /// number", so a single unwrap is a sample rather than the set.
    ///
    /// The open file's reason is `openElsewhere`. The modified file's is whichever of
    /// `notUploaded` / `localChanges` clause 5 maps the error the system actually raised to
    /// (`unsyncedEdits` / `NSFileWriteNoPermissionError`) — **record which one fired**; Q3 is open
    /// on it and both are mapped, so the assertion is that the mapping held.
    ///
    /// **AC10's `isDownloaded == false` clause is not implementable and is replaced.**
    /// `NSFileProviderItem.h`: "downloaded and downloading are ignored, as they can be inferred
    /// from the result of calls to `fetchContentsForItemWithIdentifier`" — on a replicated
    /// extension that property reports the same value whether the eviction worked or not. Assert
    /// instead that the remaining descendants are **absent from
    /// `enumeratorForMaterializedItems`**, which is the same source the engine's own counts come
    /// from. Also assert Finder was not relaunched.
    ///
    /// What `swift test` covers instead is every decision around the call:
    /// `EvictionErrorMapperTests` over the unwrap and the taxonomy, `EvictionEngineTests` over the
    /// pass structure and the byte diff. What it cannot cover is which error macOS raises, and
    /// whether the offender URLs translate.
    func testAC10AFinderInvokeNamesExactlyTheTwoBlockers() throws {
        throw XCTSkip(
            "AC10 is device-verified: a signed build, a registered domain, a live Drive account "
                + "and Finder. UNRUN as of this merge. The mapping and the pass structure are "
                + "covered by EvictionErrorMapperTests and EvictionEngineTests; what is "
                + "unmeasured is which error a modified descendant raises, whether the offender "
                + "URLs translate through getIdentifierForUserVisibleFileAtURL:, and how many "
                + "offenders one error names. See docs/plans/plan-SCR-0016.md."
        )
    }

    /// **AC11 — the destructive one, and the ordering that makes it safe.**
    ///
    /// Pin a folder, then invoke Free Up Space on it: the pin is cleared, the subtree evicts, and
    /// the surface states the folder is no longer kept offline.
    ///
    /// The ordering is the whole criterion. SCR-0019's `clearPin(root:)` runs
    /// clear → signal → `waitForStabilization` and returns only after the system has caught up;
    /// eviction issued alongside it would race that and make every descendant a `nonEvictable`
    /// blocker, producing a report that says nothing. `EvictionEngineTests` asserts the ordering
    /// against an ordered spy — what it cannot assert is that stabilization actually settles the
    /// system, and SCR-0019 A7 flags that the call may need the testing-mode entitlement, in which
    /// case R30's fallback is the signal alone plus this feature's re-drive absorbing the blocker.
    ///
    /// **Unpinning ends a commitment; it does not free disk.** This run does both, in that order,
    /// and the report says so. Confirm on device that a user who runs it does not lose files they
    /// had marked to keep — the subtree must be re-downloadable on open.
    func testAC11FreeUpSpaceOnAPinnedFolderClearsThePinThenEvicts() throws {
        throw XCTSkip(
            "AC11 is device-verified: a signed build with the testing-mode entitlement, a "
                + "registered domain and a live Drive account. UNRUN as of this merge. The "
                + "clearPin-before-evictItem ordering is covered by "
                + "EvictionEngineTests.testAPinnedTargetIsClearedBeforeAnythingIsEvicted; what is "
                + "unmeasured is whether waitForStabilization settles the system without the "
                + "entitlement. See docs/plans/plan-SCR-0016.md and SCR-0019 A7."
        )
    }

    /// **AC12(b) — one recorded manual check on a real low-disk Mac.**
    ///
    /// After a system-initiated eviction: pinned roots are **still materialized** — established
    /// from `enumeratorForMaterializedItems`, not from `isDownloaded`, which is ignored on a
    /// replicated extension and would report the same value whether the pin held or not — and the
    /// surface the user sees is the explanation, not an error.
    ///
    /// It is a **measured check with a written result, not an automated gate** (R5). Filling the
    /// boot volume does not deterministically evict *this* domain: macOS reclaims the minimum
    /// least-recently-used set across every purgeable source, which may be none of ours. A test
    /// that filled the disk and asserted an eviction would fail for reasons that have nothing to
    /// do with this code.
    ///
    /// AC12(a) — the attribution logic, including the two zeros that stop a remote delete or a
    /// local delete being blamed on macOS — is automated in
    /// `AutomaticEvictionAttributorTests` and needs no disk-pressure fixture.
    func testAC12bPinnedRootsSurviveASystemEviction() throws {
        throw XCTSkip(
            "AC12(b) is a measured check on a real low-disk Mac with a written result, not an "
                + "automated gate: macOS reclaims the minimum LRU set across every purgeable "
                + "source and may evict none of this domain. UNRUN as of this merge. The "
                + "attribution itself is covered by AutomaticEvictionAttributorTests. See "
                + "docs/plans/plan-SCR-0016.md."
        )
    }
}
