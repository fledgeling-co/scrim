import XCTest

@testable import AppCore

/// SCR-0007's device lane. Each criterion is present and explicitly skipped with the reason
/// named — a criterion that cannot run here is parked, not quietly dropped.
///
/// What separates these from the rest of the suite is not difficulty: it is that each one asserts
/// something about the *framework's* behaviour or about real bytes on a real link, and a double
/// that answered them would only be asserting what the double was written to do.
final class UploadDeviceLaneTests: XCTestCase {
    /// AC1 — saving from TextEdit inside the domain produces exactly one `modifyItem`, one
    /// `files.update` and one new Drive revision, with no second Drive file in the parent folder.
    ///
    /// The assertable half is `LocalChangeCoordinatorTests`: given a `modifyItem`, exactly one
    /// request is issued. What needs a device is that an atomic save arrives as `modifyItem` at
    /// all rather than as delete+create — which is the claim R3's "no rename heuristics" rests on.
    func testAC1AnAtomicSaveArrivesAsOneModifyItem() throws {
        throw XCTSkip(
            "AC1 is device-verified: a signed build, a registered domain, a live Drive account and "
                + "a recorded TextEdit save. See docs/plans/plan-SCR-0007.md."
        )
    }

    /// AC2 — a 2 GB upload interrupted at ~40% resumes from the persisted confirmed offset,
    /// asserted three ways: the offset's provenance, a total under 1.05× the file, and a
    /// `md5Checksum` match.
    ///
    /// Provenance is covered here (`UploadResumeTests`); the byte total and the checksum need real
    /// bytes over a real link. A byte total alone cannot tell resume from restart — a full restart
    /// after a 40% drop totals 1.4× the file, which the pre-review 1.5× threshold admitted.
    func testAC2AResumedUploadSendsUnderOnePointOhFiveTimesTheFile() throws {
        throw XCTSkip(
            "AC2(b) and AC2(c) are device-verified: 2 GB over a real link, an instrumented "
                + "URLProtocol on the extension's URLSession, and Drive's md5Checksum. AC2(a)'s "
                + "provenance half runs in UploadResumeTests."
        )
    }

    /// AC3 — killing the extension mid-`createItem` of a 2 GB file and letting `fileproviderd`
    /// relaunch it resumes the same session URI, and exactly one Drive file exists afterwards.
    ///
    /// `UploadResumeTests` proves the replay attaches to the existing row and reuses its session
    /// URI. Only a device proves that `fileproviderd` replays the callback with the same template
    /// identifier after a `SIGKILL`, which is the premise the whole design rests on.
    func testAC3AKilledExtensionResumesTheSameSession() throws {
        throw XCTSkip(
            "AC3 is device-verified: a registered domain, a 2 GB create and a SIGKILL of the "
                + "extension process. The row-attach half runs in UploadResumeTests."
        )
    }

    /// AC5 and AC6 — renaming and moving a 500 MB file in Finder.
    ///
    /// The request shape is asserted in `DriveWriteRequestTests` against the composed request. The
    /// device half is the count: that Finder issues *exactly one* `modifyItem` for a rename of a
    /// large file, and that no upload session is opened for it.
    func testAC5AndAC6FinderIssuesOneMetadataUpdateForALargeFile() throws {
        throw XCTSkip(
            "AC5/AC6's counting half is device-verified: Finder, a 500 MB file and a registered "
                + "domain. The request shape runs in DriveWriteRequestTests."
        )
    }

    /// AC11(a) and (b) — that Finder's Move to Trash arrives as `modifyItem` and Empty Trash as
    /// `deleteItem`.
    ///
    /// This is the premise the trash split is built on, and it is the one this spec previously got
    /// wrong: under the old reading Finder's delete never reached `deleteItem` at all, while the
    /// criterion written against `deleteItem` stayed green. The dispatch is asserted in
    /// `LocalChangeCoordinatorTests`; which callback Finder actually raises is Apple's to answer.
    func testAC11FinderRaisesModifyItemForTrashAndDeleteItemForEmptyTrash() throws {
        throw XCTSkip(
            "AC11(a)/(b) are device-verified: Finder's Move to Trash and Empty Trash against a "
                + "registered domain with supportsSyncingTrash at its default. AC11(c) and the "
                + "dispatch halves run in LocalChangeCoordinatorTests."
        )
    }

    /// AC13 — peak resident memory of the extension process during a 2 GB upload stays under
    /// 50 MB, measured with `footprint`.
    ///
    /// **This is our own budget, not a documented platform limit.** No macOS extension memory
    /// ceiling is documented and no benchmark was found, so 50 MB is headroom chosen against a
    /// developer-reported, iOS-scoped 20 MB figure. The structural half — that nothing in the
    /// engine can buffer a clone — is `UploadSourceScanTests`.
    func testAC13PeakResidentMemoryDuringATwoGigabyteUpload() throws {
        throw XCTSkip(
            "AC13 is device-verified with `footprint`, not Instruments' Allocations view — the "
                + "corpus records a case where Allocations read flat at 6 MB while rpages climbed. "
                + "The structural half runs in UploadSourceScanTests."
        )
    }

    /// AC12's conditional second half — R20's premise that the 750 GB/day cap is distinguishable
    /// in Drive's response at all.
    ///
    /// By decision this **does not gate**: nothing in the corpus documents the status or `reason`
    /// Drive returns when the cap trips, so no failure class is invented for it. The row persists
    /// the raw status and reason so a live capture can be classified later, which is asserted in
    /// `WriteErrorMapperTests`.
    func testAC12TheSevenHundredFiftyGigabyteCapIsDistinguishable() throws {
        throw XCTSkip(
            "AC12's second half needs a captured live cap rejection, which nobody has. By decision "
                + "it does not gate; the raw status and reason are preserved on the failed row so "
                + "it can be classified when one arrives (R20)."
        )
    }

    /// R11's flagged deviation — that a live `429` does **not** invalidate a resumable session.
    ///
    /// The cited error policy carves only 403-rate-limit out of the blanket 4xx-restart rule; 429
    /// is carved out here by inference, on the grounds that restarting a multi-gigabyte upload
    /// because the server asked us to slow down is self-evidently wrong. If a live 429 turns out
    /// to kill the session, `UploadPlanTests`' 429 row inverts to `.restart`.
    func testR11ALive429DoesNotInvalidateTheSession() throws {
        throw XCTSkip(
            "R11's 429 carve-out is inference from the backoff guidance, not a quoted rule. Verify "
                + "against a live 429 before release; the AC7 429 row inverts if it is wrong."
        )
    }
}
