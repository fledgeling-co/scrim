import Foundation
import XCTest

@testable import AppCore

/// AC9, AC10, AC15 — A3's thresholds, over the three fixtures that can actually fail.
final class PinPreflightTests: XCTestCase {
    /// Plenty of room, and a plain 10 GB free floor left afterwards.
    private let roomyDisk: Int64 = 500_000_000_000

    func testASingleFolderOverTheWarnByteThresholdWarns() {
        let decision = PinPreflight.decide(
            pinnable: PinnableEstimate(byteCount: 6_000_000_000, itemCount: 12),
            freeSpace: roomyDisk
        )
        XCTAssertEqual(decision, .warn)
    }

    /// R26 — the row that fails while the per-item flag is treated as the gate.
    ///
    /// 3,000 individually-small unpinned items carry `needsPinPreflight` on **none** of them (it
    /// is set per folder, R8), and there is no plist criterion that could fire. The handler
    /// computes the selection aggregate instead, which is the only thing that can see 60 GB
    /// spread over 3,000 files.
    func testAThousandsOfSmallItemsSelectionWarnsWithNoItemCarryingTheFlag() {
        let entries = (0..<3_000).map { index in
            SelectionEntry(
                identifier: .init("gdrive:d:myDrive:file-\(index)"),
                filename: "clip-\(index).wav",
                isWorkspaceDoc: false,
                isPinned: false,
                byteCount: 20_000_000
            )
        }
        // Not one of them is a folder, so not one of them would carry `needsPinPreflight`.
        let published = entries.map { _ in ItemUserInfo.build(ItemActionState(needsPinPreflight: false)) }
        XCTAssertTrue(
            published.allSatisfy { $0[ItemUserInfoKey.needsPinPreflight] as? Bool == false },
            "the fixture must be one where the per-item hint fires on nothing"
        )

        let selection = KeepOfflineSelection.split(entries)
        let estimate = PinnableEstimate(
            byteCount: selection.pinnable.compactMap(\.byteCount).reduce(0, +),
            itemCount: selection.pinnable.count
        )
        XCTAssertEqual(estimate.byteCount, 60_000_000_000)
        XCTAssertEqual(
            PinPreflight.decide(pinnable: estimate, freeSpace: roomyDisk),
            .warn
        )
    }

    /// The item-count arm on its own: 2,000 tiny files are nothing on disk and still a
    /// commitment worth naming, which is why A3 is an OR.
    func testTheItemCountThresholdWarnsIndependentlyOfSize() {
        XCTAssertEqual(
            PinPreflight.decide(
                pinnable: PinnableEstimate(byteCount: 1_000_000, itemCount: 2_000),
                freeSpace: roomyDisk
            ),
            .warn
        )
        XCTAssertEqual(
            PinPreflight.decide(
                pinnable: PinnableEstimate(byteCount: 1_000_000, itemCount: 1_999),
                freeSpace: roomyDisk
            ),
            .proceed
        )
    }

    /// The mock's block specimen: 41.8 GB wanted, 12 GB free. A plain does-not-fit block, which
    /// A3 produces without a fraction-of-free-disk rule.
    func testTheMocksBlockSpecimenBlocks() {
        XCTAssertEqual(
            PinPreflight.decide(
                pinnable: PinnableEstimate(byteCount: 41_800_000_000, itemCount: 2_410),
                freeSpace: 12_000_000_000
            ),
            .block
        )
    }

    /// A floor already over the block threshold blocks **now**. Waiting for an exact figure would
    /// mean scheduling a download that the true total can only make worse.
    func testAnInexactFloorAlreadyOverTheBlockThresholdBlocks() {
        let decision = PinPreflight.decide(
            pinnable: PinnableEstimate(byteCount: 300_000_000_000, itemCount: 40, isExact: false),
            freeSpace: 60_000_000_000
        )
        XCTAssertEqual(decision, .block)
    }

    /// Block beats warn. A selection that will not fit is not a selection to ask about.
    func testBlockWinsOverWarn() {
        let decision = PinPreflight.decide(
            pinnable: PinnableEstimate(byteCount: 100_000_000_000, itemCount: 5_000),
            freeSpace: 50_000_000_000
        )
        XCTAssertEqual(decision, .block)
    }

    /// The block boundary is "leaves less than 10 GB free", not "does not fit". A download
    /// finishing on a disk with 200 MB left is a working machine that has stopped working.
    func testTheBlockThresholdIsAFreeSpaceFloorRatherThanAFitCheck() {
        // Fits, but leaves 9 GB.
        XCTAssertEqual(
            PinPreflight.decide(
                pinnable: PinnableEstimate(byteCount: 41_000_000_000, itemCount: 10),
                freeSpace: 50_000_000_000
            ),
            .block
        )
        // Leaves exactly the floor.
        XCTAssertEqual(
            PinPreflight.decide(
                pinnable: PinnableEstimate(byteCount: 40_000_000_000, itemCount: 10),
                freeSpace: 50_000_000_000
            ),
            .warn
        )
    }

    func testASmallSelectionProceedsWithoutAsking() {
        XCTAssertEqual(
            PinPreflight.decide(
                pinnable: PinnableEstimate(byteCount: 40_000_000, itemCount: 3),
                freeSpace: roomyDisk
            ),
            .proceed
        )
    }

    /// A3 ships as decided, and the constants live in one place so they can change without
    /// touching a predicate. Pinned here because a silent edit to any of the three changes what
    /// the product refuses to do.
    func testTheThresholdsAreTheOnesA3Decided() {
        XCTAssertEqual(PinPreflight.warnByteThreshold, 5_000_000_000)
        XCTAssertEqual(PinPreflight.warnItemThreshold, 2_000)
        XCTAssertEqual(PinPreflight.minimumFreeBytesAfterDownload, 10_000_000_000)
    }

    /// Free space after can be negative, and the copy says so. Clamping to zero would render "it
    /// does not fit" as "0 B free", which reads as tight rather than impossible.
    func testFreeSpaceAfterIsNotClampedAtZero() {
        XCTAssertEqual(
            PinPreflight.freeSpaceAfter(
                pinnable: PinnableEstimate(byteCount: 41_800_000_000, itemCount: 1),
                freeSpace: 12_000_000_000
            ),
            -29_800_000_000
        )
    }

    // MARK: - The selection split

    func testTheSplitSeparatesDocsPinnableItemsAndAlreadyCoveredOnes() {
        let entries = [
            SelectionEntry(
                identifier: .init("gdrive:d:myDrive:doc"),
                filename: "Q3 plan",
                isWorkspaceDoc: true,
                isPinned: false
            ),
            SelectionEntry(
                identifier: .init("gdrive:d:myDrive:blob"),
                filename: "master.wav",
                isWorkspaceDoc: false,
                isPinned: false,
                byteCount: 100
            ),
            SelectionEntry(
                identifier: .init("gdrive:d:myDrive:covered"),
                filename: "already.wav",
                isWorkspaceDoc: false,
                isPinned: true,
                byteCount: 100
            ),
        ]
        let split = KeepOfflineSelection.split(entries)
        XCTAssertEqual(split.pinnable.map(\.filename), ["master.wav"])
        XCTAssertEqual(split.skippedDocumentNames, ["Q3 plan"])
        XCTAssertEqual(split.alreadyCovered.map(\.filename), ["already.wav"])
        XCTAssertFalse(split.hasNothingToSchedule)
    }

    /// R11's mixed selection: the blob members are pinned and the docs are named in the same
    /// sheet, rather than the whole invocation failing because one item cannot be downloaded.
    func testAMixedSelectionKeepsTheBlobsAndNamesTheDocs() {
        let split = KeepOfflineSelection.split([
            SelectionEntry(
                identifier: .init("gdrive:d:myDrive:doc"),
                filename: "Q3 plan",
                isWorkspaceDoc: true,
                isPinned: false
            ),
            SelectionEntry(
                identifier: .init("gdrive:d:myDrive:blob"),
                filename: "master.wav",
                isWorkspaceDoc: false,
                isPinned: false,
                byteCount: 100
            ),
        ])
        XCTAssertEqual(split.pinnable.count, 1)
        XCTAssertEqual(split.skippedDocumentNames, ["Q3 plan"])
    }
}
