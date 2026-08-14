import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// The decision tables — R4, R5, R6, R7, R9, R10, R11, R17, R24, R25 and AC7/AC8/AC9/AC18.
///
/// Every one of these is a function of values, which is what keeps most of this feature inside
/// `swift test` rather than behind a registered domain and a live Drive account.
final class UploadPlanTests: XCTestCase {
    // MARK: - R4 / R6 — what a change dispatches to

    func testMetadataChangesNeverOpenAnUploadOfAnyKind() {
        let metadataFields: [NSFileProviderItemFields] = [
            [.filename],
            [.parentItemIdentifier],
            [.creationDate],
            [.contentModificationDate],
            [.extendedAttributes],
            [.tagData],
            [.fileSystemFlags],
            [.filename, .parentItemIdentifier],
        ]
        for fields in metadataFields {
            let plan = UploadPlan.choose(
                UploadRequestFacts(changedFields: fields, totalBytes: 500_000_000)
            )
            XCTAssertEqual(plan, .metadataOnly, "\(fields.rawValue) must not move bytes")
            XCTAssertNil(
                plan.uploadTypeParameter,
                "a metadata PATCH carries no uploadType parameter (R4, AC5, AC6)"
            )
            XCTAssertFalse(plan.movesContent)
        }
    }

    /// R6's three-way split, at the boundary rather than in the middle of a band — 5 MB exactly is
    /// *not* above the floor, and one byte more is.
    func testUploadTypeIsChosenBySizeAndMetadata() {
        let floor = DriveUploadLimits.resumableThreshold
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(changedFields: [.contents], totalBytes: floor)
            ),
            .media,
            "at or below 5 MB with no metadata: media"
        )
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(changedFields: [.contents, .filename], totalBytes: floor)
            ),
            .multipart,
            "at or below 5 MB with metadata: multipart"
        )
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(changedFields: [.contents], totalBytes: floor + 1)
            ),
            .resumable,
            "above 5 MB: resumable"
        )
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(
                    changedFields: [.contents],
                    totalBytes: 1_024,
                    recentLinkFailure: true
                )
            ),
            .resumable,
            "a small transfer on a flaky link may pay the extra round trip (R6)"
        )
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(changedFields: [.contents], totalBytes: 1_024, isCreate: true)
            ),
            .multipart,
            "a create always carries a name and a parent, so it is never a bare media upload"
        )
    }

    // MARK: - R17 — the trash split

    /// This is the defect the shape exists to prevent. Under the old reading a Move to Trash was
    /// handled as an ordinary move, which tried to `addParents` a container that is not a Drive
    /// folder and has no `fileId` — while the acceptance criterion, written against `deleteItem`,
    /// stayed green because Finder's delete never reached `deleteItem` at all.
    func testTrashAndUntrashResolveBeforeTheMovePath() {
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(
                    changedFields: [.parentItemIdentifier],
                    destinationIsTrash: true
                )
            ),
            .trash
        )
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(
                    changedFields: [.parentItemIdentifier],
                    destinationIsTrash: false,
                    sourceIsTrash: true
                )
            ),
            .untrash
        )
        // A move that touches neither end of the trash is an ordinary move.
        XCTAssertEqual(
            UploadPlan.choose(UploadRequestFacts(changedFields: [.parentItemIdentifier])),
            .metadataOnly
        )
        for plan in [UploadPlan.trash, .untrash] {
            XCTAssertFalse(plan.movesContent, "trash is metadata, never a content transfer")
            XCTAssertNil(plan.uploadTypeParameter)
        }
    }

    // MARK: - R24 / R25 — the two rejections

    func testAWorkspaceStubEditRestoresTheStubAndAStubCreateUploadsNothing() {
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(
                    changedFields: [.contents],
                    totalBytes: 4_096,
                    isWorkspaceStub: true
                )
            ),
            .restoreStub
        )
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(
                    changedFields: [.contents],
                    totalBytes: 4_096,
                    isWorkspaceStub: true,
                    isCreate: true
                )
            ),
            .metadataOnly,
            "`createItem` of such a stub uploads no content (R24)"
        )
    }

    func testAFileAboveFiveTerabytesIsRejectedBeforeAnythingElseIsDecided() {
        let over = DriveUploadLimits.maximumFileBytes + 1
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(changedFields: [.contents], totalBytes: over)
            ),
            .rejectedOverLimit(over)
        )
        XCTAssertEqual(
            UploadPlan.choose(
                UploadRequestFacts(
                    changedFields: [.contents],
                    totalBytes: DriveUploadLimits.maximumFileBytes
                )
            ),
            .resumable,
            "exactly 5 TB is accepted; the limit is what Drive rejects above"
        )
    }

    // MARK: - AC9 / R7 — chunk sizes

    func testEveryChunkButTheLastIsAMultipleOfTwoHundredAndFiftySixKilobytes() {
        let total: Int64 = 8_388_608 * 3 + 1_234
        let ranges = ChunkPlan.ranges(totalBytes: total)
        XCTAssertEqual(ranges.count, 4)
        for range in ranges.dropLast() {
            let length = range.upperBound - range.lowerBound
            XCTAssertEqual(
                length % 262_144,
                0,
                "every chunk but the last is a multiple of 256 KB — Drive's rule"
            )
            XCTAssertEqual(length, DriveUploadLimits.chunkBytes, "and 8 MiB is ours (R7)")
        }
        XCTAssertEqual(ranges.last?.upperBound, total)
        XCTAssertEqual(ranges.last.map { $0.upperBound - $0.lowerBound }, 1_234)
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        // Contiguous and gapless: a gap here is a corrupt file Drive answers 200 over.
        for (left, right) in zip(ranges, ranges.dropFirst()) {
            XCTAssertEqual(left.upperBound, right.lowerBound)
        }
    }

    func testResumingStartsAtTheConfirmedOffsetRatherThanAtZero() {
        let ranges = ChunkPlan.ranges(totalBytes: 8_388_608 * 3, from: 8_388_608)
        XCTAssertEqual(ranges.first?.lowerBound, 8_388_608)
        XCTAssertEqual(ranges.count, 2)
        XCTAssertEqual(ChunkPlan.ranges(totalBytes: 0), [])
    }

    func testContentRangeHeadersUseDriveSpelling() {
        XCTAssertEqual(
            ChunkPlan.contentRange(0..<43, totalBytes: 100),
            "bytes 0-42/100"
        )
        XCTAssertEqual(ChunkPlan.probeRange(totalBytes: 100), "bytes */100")
    }

    // MARK: - AC8 — the Range arithmetic

    /// *"`bytes=0-42` indicates that the first 43 bytes … were received"*, so the next byte is
    /// **43**. Google's own resume walkthrough says 44; the off-by-one either drops a byte or
    /// re-sends one, and both are silent.
    func testTheNextByteIsOneAfterTheLastByteTheServerConfirmed() {
        XCTAssertEqual(ResumeArbiter.nextByte(fromRangeHeader: "bytes=0-42"), 43)
        XCTAssertEqual(ResumeArbiter.nextByte(fromRangeHeader: "0-42"), 43)
        XCTAssertEqual(ResumeArbiter.nextByte(fromRangeHeader: "bytes=0-0"), 1)
        XCTAssertEqual(
            ResumeArbiter.nextByte(fromRangeHeader: nil),
            0,
            "an absent Range means zero bytes received"
        )
        XCTAssertEqual(ResumeArbiter.nextByte(fromRangeHeader: "nonsense"), 0)
    }

    func testAThreeOhEightResumesAtTheServersOffsetAndNotOurs() {
        XCTAssertEqual(
            ResumeArbiter.decide(
                status: 308,
                rangeHeader: "bytes=0-42",
                confirmedOffset: 1_000_000
            ),
            .resume(from: 43, afterBackoff: false),
            "the server's answer wins over anything we believed"
        )
        XCTAssertEqual(
            ResumeArbiter.decide(status: 308, rangeHeader: nil, confirmedOffset: 1_000_000),
            .resume(from: 0, afterBackoff: false)
        )
    }

    // MARK: - AC7 — the status table

    /// A client that always restarts satisfies every restart row and nothing else, which is why
    /// the resume rows are here in the same test.
    func testTheStatusTableSeparatesRestartFromResume() {
        let offset: Int64 = 4_194_304
        XCTAssertEqual(
            ResumeArbiter.decide(status: 404, rangeHeader: nil, confirmedOffset: offset),
            .restart,
            "404 means the session is gone"
        )
        XCTAssertEqual(
            ResumeArbiter.decide(status: 400, rangeHeader: nil, confirmedOffset: offset),
            .restart,
            "any other 4xx restarts the whole upload"
        )
        XCTAssertEqual(
            ResumeArbiter.decide(status: 503, rangeHeader: nil, confirmedOffset: offset),
            .resume(from: offset, afterBackoff: true),
            "5xx resumes from the confirmed offset"
        )
        XCTAssertEqual(
            ResumeArbiter.decide(status: 429, rangeHeader: nil, confirmedOffset: offset),
            .resume(from: offset, afterBackoff: true),
            """
            429 resumes after a backoff rather than restarting (R11's flagged deviation — invert \
            this row if a live 429 turns out to invalidate the session)
            """
        )
        XCTAssertEqual(
            ResumeArbiter.decide(
                status: 403,
                rangeHeader: nil,
                confirmedOffset: offset,
                isRateLimited: true
            ),
            .resume(from: offset, afterBackoff: true),
            "a 403 rate limit is carved out of the 4xx restart rule"
        )
        XCTAssertEqual(
            ResumeArbiter.decide(
                status: 403,
                rangeHeader: nil,
                confirmedOffset: offset,
                isRateLimited: false
            ),
            .restart,
            "a permission 403 is not a rate limit and does not get the carve-out"
        )
        XCTAssertEqual(
            ResumeArbiter.decide(status: nil, rangeHeader: nil, confirmedOffset: offset),
            .resume(from: offset, afterBackoff: true),
            "a dropped connection touched nothing on the server"
        )
    }

    // MARK: - AC15 / R10 — the seven-day clock

    func testASessionOlderThanSevenDaysIsDeadWithoutBeingAsked() {
        let opened = Date(timeIntervalSince1970: 1_760_000_000)
        let lifetime = DriveUploadLimits.sessionLifetime
        XCTAssertFalse(
            ResumeArbiter.isSessionExpired(
                openedAt: opened,
                lastUsedAt: opened,
                now: opened.addingTimeInterval(lifetime - 1)
            )
        )
        XCTAssertTrue(
            ResumeArbiter.isSessionExpired(
                openedAt: opened,
                lastUsedAt: opened,
                now: opened.addingTimeInterval(lifetime)
            ),
            "seven days from opening"
        )
        XCTAssertTrue(
            ResumeArbiter.isSessionExpired(
                openedAt: opened,
                lastUsedAt: opened.addingTimeInterval(60),
                now: opened.addingTimeInterval(lifetime + 30)
            ),
            "and seven days of inactivity, which is the other half of the rule"
        )
        XCTAssertFalse(
            ResumeArbiter.isSessionExpired(openedAt: nil, lastUsedAt: nil, now: opened),
            "no session, nothing to expire"
        )
    }
}
