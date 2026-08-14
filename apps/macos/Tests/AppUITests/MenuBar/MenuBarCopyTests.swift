import AppCore
import SyncStore
import XCTest

@testable import AppUI

/// The copy criteria: AC4, AC9, AC13, AC15, AC16, and the clauses the review flagged as having no
/// covering criterion (17, 21, 25).
///
/// Every string comes from `Resources/Localizable.xcstrings` (clause 27). That catalog exists so
/// clause 25 has an artefact to check against, and `CopyLint` is what checks it.
final class MenuBarCopyTests: XCTestCase {
    // MARK: - The catalog itself

    /// The positive control. If the catalog failed to parse, every lookup returns its own key and
    /// every other assertion in this file would be comparing keys to keys.
    func testTheCatalogParsedAndResolvesKeys() {
        XCTAssertGreaterThan(StringCatalog.values.count, 80, "the catalog must have been read")
        XCTAssertEqual(StringCatalog.string("popover.idle.title"), "Everything is up to date")
        XCTAssertEqual(
            StringCatalog.string("a.key.that.does.not.exist"),
            "a.key.that.does.not.exist",
            "a missing key comes back as itself, which is what makes it detectable"
        )
    }

    func testEveryStringTheMenuBarRendersResolvesToRealCopy() {
        let rendered: [String] = [
            MenuBarCopy.idleTitle,
            MenuBarCopy.completeTitle,
            MenuBarCopy.pausedTitle,
            MenuBarCopy.signedOutTitle,
            MenuBarCopy.pause,
            MenuBarCopy.resume,
            MenuBarCopy.pausedFootnote,
            MenuBarCopy.pauseReasonShown,
            MenuBarCopy.transferringSection,
            MenuBarCopy.waitingSection,
            MenuBarCopy.showAllTransfers,
            MenuBarCopy.openInFinder,
            MenuBarCopy.settings,
            MenuBarCopy.transfersWindowTitle,
            MenuBarCopy.tryAgain,
            MenuBarCopy.revealInFinder,
            MenuBarCopy.truncatedNotice,
            MenuBarCopy.unknownFailureReason,
            MenuBarCopy.pinnedTitle,
            MenuBarCopy.pinnedNoticeTitle,
            MenuBarCopy.pinnedNoticeBody,
            MenuBarCopy.unknownBytes,
            MenuBarCopy.storageTitle,
            MenuBarCopy.storageDriveSection,
            MenuBarCopy.storageLocalSection,
            MenuBarCopy.storageUsed,
            MenuBarCopy.storageDownloaded,
            MenuBarCopy.storageKeptOffline,
            MenuBarCopy.storageCached,
            MenuBarCopy.storageQuotaUnknown,
            MenuBarCopy.accountsTitle,
            MenuBarCopy.accountsSubtitle,
            MenuBarCopy.accountsAdd,
            MenuBarCopy.accountsNotice,
            MenuBarCopy.driveRow,
            MenuBarCopy.keptOfflineRow,
            MenuBarCopy.driveStorageRow,
            MenuBarCopy.signedOutNoticeTitle,
            MenuBarCopy.signedOutNoticeBody,
            MenuBarCopy.signInAgain,
            MenuBarCopy.extensionUnreachable,
            MenuBarCopy.back,
            MenuBarCopy.cancelTransfer,
            MenuBarCopy.removeTransfer,
        ]
        for value in rendered {
            XCTAssertFalse(value.isEmpty)
            XCTAssertFalse(
                value.contains(".") && !value.contains(" "),
                "\(value) looks like an unresolved catalog key"
            )
        }
    }

    // MARK: - AC16, and the review's extension of it

    func testTheCatalogCarriesNoCopyImplyingQuittingStopsSync() {
        let violations = CopyLint.violations(in: StringCatalog.values)
        XCTAssertEqual(violations, [], violations.map(\.description).joined(separator: "\n"))
    }

    /// The lint's own positive control: it fires on a seeded bad string, so an unparsed catalog
    /// fails rather than passes.
    func testTheLintFiresOnASeededViolation() {
        let seeded = [
            "bad.quit": "Quit Scrim to stop syncing.",
            "bad.pair": "Free up space or keep offline — your choice.",
            "fine": "Files already on this Mac stay available.",
        ]
        let violations = CopyLint.violations(in: seeded)
        XCTAssertEqual(violations.map(\.key), ["bad.pair", "bad.quit"])
    }

    /// AC16 correctly does **not** ban the word `quit` on its own — the popover's Quit item is
    /// allowed; what is banned is pairing it with sync.
    func testTheLintAllowsAPlainQuitCommand() {
        XCTAssertEqual(CopyLint.violations(in: ["menu.quit": "Quit Scrim"]), [])
    }

    // MARK: - AC4 — the mono state vocabulary

    func testAQueuedRowWithNoBytesRendersExactlyWaiting() {
        XCTAssertEqual(MenuBarCopy.transferState(.waiting(percentComplete: nil)), "Waiting")
    }

    /// Clause 15 — the paused list keeps each row's partial progress.
    func testAQueuedRowThatMovedBytesKeepsItsOffsetInTheStateText() {
        XCTAssertEqual(
            MenuBarCopy.transferState(.waiting(percentComplete: 22)),
            "Waiting · 22% done"
        )
    }

    func testAnActiveRowRendersItsPercentage() {
        XCTAssertEqual(MenuBarCopy.transferState(.active(percentComplete: 48)), "48%")
    }

    /// Clause 16 — a failed row never reads only "Failed"; the state word points at the person who
    /// has to act, and the reason travels with the row.
    func testAFailedRowStateNeverReadsFailedAlone() {
        let text = MenuBarCopy.transferState(.failed)
        XCTAssertNotEqual(text.lowercased(), "failed")
        XCTAssertEqual(text, "Needs you")
    }

    // MARK: - AC15

    func testAFailedRowCarriesItsReasonAndBothActions() {
        var transfer = Transfer(
            id: nil,
            domainId: "d",
            fileId: "f",
            direction: .upload,
            requestedVersion: "v",
            state: .failed
        )
        transfer.id = 9
        let row = TransferRowMapping.row(for: transfer, name: "contract-final.docx")
        let failed = FailedTransferRow(
            row: row!,
            reason: "Your Drive is full. Free space in Drive, or remove the file from this folder."
        )

        XCTAssertTrue(failed.reason.contains("Drive is full"))
        XCTAssertEqual(
            TransfersWindow.failedRowActionTitles,
            ["Try again", "Reveal in Finder"]
        )

        let window = TransfersWindow(
            groups: TransferGroups(
                downloading: [],
                uploading: [],
                needsAttention: [failed],
                done: []
            ),
            header: TransferListHeader(totalCount: nil, showsTruncationNotice: false)
        )
        _ = window.body
    }

    // MARK: - AC9 — the Drive breakdown names no service but Drive

    func testTheDriveBreakdownLabelsNameNoOtherService() {
        let entries = [
            StorageBreakdownEntry(kind: .drive, bytes: 38_400_000_000),
            StorageBreakdownEntry(kind: .otherGoogleServices, bytes: 2_800_000_000),
        ]
        let labels = entries.map(MenuBarCopy.storageBreakdown)

        XCTAssertEqual(labels, ["Drive 38.4 GB", "Other Google services 2.8 GB"])
        for label in labels {
            let text = label.lowercased()
            XCTAssertFalse(text.contains("gmail"), label)
            XCTAssertFalse(text.contains("photos"), label)
            XCTAssertFalse(text.contains("trash"), label)
        }
    }

    // MARK: - AC13

    func testTheTruncationNoticeDoesNotClaimTheListIsComplete() {
        let notice = MenuBarCopy.truncatedNotice.lowercased()
        XCTAssertTrue(notice.contains("not the whole"), MenuBarCopy.truncatedNotice)
    }

    // MARK: - Clause 17

    func testAnUnenumeratedPinnedRootRendersQueuedAndAnEmDash() {
        XCTAssertEqual(MenuBarCopy.pinnedState(.queued), "Queued")
        XCTAssertEqual(MenuBarCopy.pinnedBytes(nil), "—")
        XCTAssertEqual(MenuBarCopy.pinnedState(.filling(done: 412, known: 980)), "412 / 980")
        XCTAssertEqual(MenuBarCopy.pinnedBytes(1_100_000_000), "1.1 GB")
    }

    // MARK: - Clause 21

    func testTheSignedOutCopySaysDownloadedFilesStayAndUnuploadedChangesAreKept() {
        let withBytes = MenuBarCopy.signedOutPreserved(bytesOnDisk: 3_100_000_000)
        XCTAssertTrue(withBytes.contains("3.1 GB"), withBytes)
        XCTAssertTrue(withBytes.contains("stays exactly where it is"), withBytes)
        XCTAssertTrue(withBytes.contains("not yet uploaded are kept"), withBytes)

        let withoutBytes = MenuBarCopy.signedOutPreserved(bytesOnDisk: nil)
        XCTAssertFalse(withoutBytes.contains("GB"), "no invented figure when nothing was read")
        XCTAssertTrue(withoutBytes.contains("not yet uploaded are kept"), withoutBytes)

        // And the connection ending is not presented as the user's fault or as our failure.
        let notice = MenuBarCopy.signedOutNoticeBody.lowercased()
        XCTAssertFalse(notice.contains("error"))
        XCTAssertFalse(notice.contains("failed"))
    }

    // MARK: - Clause 25

    /// Free Up Space and Keep Offline are not siblings. The storage panel carries no controls at
    /// all, so they cannot appear on it as two buttons of equal weight.
    func testTheStoragePanelPlacesNoKeepOfflineControl() {
        XCTAssertTrue(StorageViewModel.controlTitles.isEmpty)

        let storageStrings = StringCatalog.values
            .filter { $0.key.hasPrefix("storage.") }
            .map { $0.value.lowercased() }
        for value in storageStrings {
            XCTAssertFalse(value.contains("free up space"), value)
            XCTAssertFalse(value.contains("make available offline"), value)
        }
    }

    // MARK: - Clause 6's copy half

    func testAnIdleThroughputRendersNoRateAtAll() {
        XCTAssertNil(
            MenuBarCopy.throughput(.idle),
            "idle shows the idle copy and no rate — never 0 B/s"
        )
    }

    func testASyncingThroughputRendersTheRateAndTheETA() {
        let readout = ThroughputReadout(
            isIdle: false,
            bytesPerSecond: 12_400_000,
            bytesRemaining: 1_488_000_000,
            itemsRemaining: 5,
            itemsInFlight: 3,
            eta: 120
        )
        XCTAssertEqual(MenuBarCopy.throughput(readout), "12.4 MB/s · about 2 minutes left")
    }

    // MARK: - Clause 23

    func testNoTextIsBelowElevenPoints() {
        XCTAssertEqual(MenuBarMetrics.smallestType, 11)
        XCTAssertGreaterThanOrEqual(MenuBarMetrics.denseType, MenuBarMetrics.smallestType)
        XCTAssertGreaterThanOrEqual(MenuBarMetrics.bodyType, MenuBarMetrics.denseType)
    }

    // MARK: - The popover builds in every status

    func testThePopoverBuildsInEveryStatus() {
        for status in StatusItemState.allCases {
            let state = MenuBarViewState(status: status, lastCheckedAt: Date())
            _ = MenuBarPopover(state: state).body
        }
    }
}
