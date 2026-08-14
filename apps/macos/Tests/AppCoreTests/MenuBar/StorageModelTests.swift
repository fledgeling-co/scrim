import SyncStore
import XCTest

@testable import AppCore

/// AC8 and clause 18 — two figures, two providers, and neither one standing in for the other.
final class StorageModelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_760_000_000)

    private func quota(fetchedAt: Date? = nil) -> FixedDriveQuota {
        FixedDriveQuota(
            snapshot: DriveQuotaSnapshot(
                limitBytes: 200_000_000_000,
                usageBytes: 41_200_000_000,
                usageInDriveBytes: 38_400_000_000,
                fetchedAt: fetchedAt ?? now
            )
        )
    }

    func testEachFieldCarriesItsOwnProvidersValue() {
        let model = StorageViewModel.make(
            domainID: "d",
            quota: quota(),
            // Deliberately different values, so a field fed from the wrong provider is visible.
            local: FixedLocalMaterializedBytes(
                bytes: LocalMaterializedBytes(
                    keptOfflineBytes: 2_700_000_000,
                    cachedBytes: 400_000_000
                )
            ),
            now: now
        )

        XCTAssertEqual(model.driveUsedBytes, 41_200_000_000)
        XCTAssertEqual(model.driveLimitBytes, 200_000_000_000)
        XCTAssertEqual(model.keptOfflineBytes, 2_700_000_000)
        XCTAssertEqual(model.cachedBytes, 400_000_000)
        XCTAssertEqual(model.localMaterializedBytes, 3_100_000_000)
        XCTAssertNotEqual(
            model.driveUsedBytes,
            model.localMaterializedBytes,
            "Drive quota and local disk are unrelated numbers"
        )
    }

    func testAThrowingQuotaProviderStillLeavesTheLocalFigure() {
        let model = StorageViewModel.make(
            domainID: "d",
            quota: ThrowingDriveQuota(),
            local: FixedLocalMaterializedBytes(
                bytes: LocalMaterializedBytes(keptOfflineBytes: 1, cachedBytes: 2)
            ),
            now: now
        )
        XCTAssertNil(model.driveUsedBytes)
        XCTAssertEqual(model.localMaterializedBytes, 3)
        XCTAssertTrue(model.driveBreakdown.isEmpty)
    }

    /// Decision B1 — `Drive` and `Other Google services`, by subtraction. Gmail and Photos are not
    /// obtainable from `about.get`, and there is no third "Trash" line.
    func testTheBreakdownIsExactlyTwoEntriesComputedBySubtraction() {
        let model = StorageViewModel.make(
            domainID: "d",
            quota: quota(),
            local: FixedLocalMaterializedBytes(
                bytes: LocalMaterializedBytes(keptOfflineBytes: 0, cachedBytes: 0)
            ),
            now: now
        )
        XCTAssertEqual(model.driveBreakdown.map(\.kind), [.drive, .otherGoogleServices])
        XCTAssertEqual(model.driveBreakdown[0].bytes, 38_400_000_000)
        XCTAssertEqual(model.driveBreakdown[1].bytes, 2_800_000_000)
        XCTAssertEqual(StorageBreakdownKind.allCases.count, 2)
    }

    func testStalenessIsFlaggedRatherThanHidden() {
        let stale = StorageViewModel.make(
            domainID: "d",
            quota: quota(fetchedAt: now.addingTimeInterval(-3 * 24 * 3600)),
            local: FixedLocalMaterializedBytes(
                bytes: LocalMaterializedBytes(keptOfflineBytes: 0, cachedBytes: 0)
            ),
            now: now
        )
        XCTAssertTrue(stale.isQuotaStale)
        XCTAssertNotNil(stale.quotaFetchedAt)
        XCTAssertEqual(stale.driveUsedBytes, 41_200_000_000, "a stale figure is still rendered")
    }

    /// Clause 25 — the storage panel carries no controls at all, so Free Up Space and Keep Offline
    /// can never appear on it as two buttons of equal weight.
    func testTheStoragePanelPlacesNoControls() {
        XCTAssertTrue(StorageViewModel.controlTitles.isEmpty)
    }
}

/// Clause 17 — pinned-root completion is **counted**, the denominator is allowed to move, and an
/// unenumerated root renders `Queued` with no byte total.
final class PinnedRootModelTests: XCTestCase {
    private func occupancy(known: Int, done: Int, bytes: Int64) -> PinOccupancy {
        // Built through the store's own decoder so the row shape is the one SQL produces.
        let json = """
            {"pinRootId":"root","domainId":"d","itemCount":\(known),"residentCount":\(done),\
            "residentBytes":\(bytes)}
            """
        return try! JSONDecoder().decode(PinOccupancy.self, from: Data(json.utf8))
    }

    func testTheFractionUsesTheCurrentKnownCountAsEnumerationProceeds() {
        let snapshots = [
            occupancy(known: 100, done: 50, bytes: 1),
            occupancy(known: 500, done: 250, bytes: 2),
            occupancy(known: 980, done: 412, bytes: 3),
        ]
        let rows = snapshots.map { PinnedRootMapping.row(for: $0, name: "Brand assets") }

        XCTAssertEqual(rows[0].state, .filling(done: 50, known: 100))
        XCTAssertEqual(rows[1].state, .filling(done: 250, known: 500))
        XCTAssertEqual(rows[2].state, .filling(done: 412, known: 980))
        XCTAssertEqual(rows[2].fractionCompleted ?? 0, 412.0 / 980.0, accuracy: 0.0001)
    }

    func testARootWithNothingEnumeratedIsQueuedWithNoByteTotal() {
        let row = PinnedRootMapping.row(
            for: occupancy(known: 0, done: 0, bytes: 0),
            name: "Field recordings"
        )
        XCTAssertEqual(row.state, .queued)
        XCTAssertNil(row.residentBytes, "no byte total, never a guessed figure")
        XCTAssertNil(row.fractionCompleted)
    }

    func testAFullyResidentRootIsComplete() {
        let row = PinnedRootMapping.row(
            for: occupancy(known: 12, done: 12, bytes: 1_900_000_000),
            name: "Clients / Northwind"
        )
        XCTAssertEqual(row.state, .complete(known: 12))
        XCTAssertEqual(row.residentBytes, 1_900_000_000)
    }

    func testAZeroDoneRootStillReportsACountedZeroRatherThanQueued() {
        let row = PinnedRootMapping.row(for: occupancy(known: 980, done: 0, bytes: 0), name: "x")
        XCTAssertEqual(row.state, .filling(done: 0, known: 980))
        XCTAssertEqual(row.residentBytes, 0, "zero is a measurement; nil is the absence of one")
    }

    func testTheTotalCountsFoldersAndOnlyTheBytesItKnows() {
        let rows = [
            PinnedRootMapping.row(for: occupancy(known: 3, done: 3, bytes: 100), name: "a"),
            PinnedRootMapping.row(for: occupancy(known: 0, done: 0, bytes: 0), name: "b"),
        ]
        let total = PinnedRootMapping.total(of: rows)
        XCTAssertEqual(total.folders, 2)
        XCTAssertEqual(total.bytes, 100)
    }
}
