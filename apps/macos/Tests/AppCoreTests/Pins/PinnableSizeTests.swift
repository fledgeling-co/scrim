import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC3 — `pinnableSize`, and that it is **not** SCR-0001 R17's pinned occupancy.
///
/// Conflating the two is what made SCR-0010's AC9 unfalsifiable: occupancy answers "what is
/// resident now", which is 0 for a freshly pinned root, while the pre-flight has to answer "what
/// would this download", which is 41.8 GB. The assertion below requires them to **differ**.
///
/// Every expected figure comes from `PinFixtures.Manifest`, whose totals are written out by hand
/// (A2). A test that summed the fixture with the code under test would assert that the code agrees
/// with itself.
final class PinnableSizeTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private let domainId = PinFixtures.domainId

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try PinFixtures.makeStore()
        store = made.store
        directory = made.directory
        try PinFixtures.Manifest.seed(into: store)
    }

    override func tearDownWithError() throws {
        store?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
        store = nil
        directory = nil
        try super.tearDownWithError()
    }

    func testTheExactFigureMatchesTheManifestAndDiffersFromPinnedOccupancy() async throws {
        let client = RecordingDriveClient()
        client.fileListPages = PinFixtures.Manifest.pages()
        let sizer = PinnableSize(domainId: domainId, store: store, client: client)

        let result = try await sizer.pinnableSize(root: PinFixtures.Manifest.root)
        XCTAssertEqual(result.byteCount, PinFixtures.Manifest.byteTotal)
        XCTAssertEqual(result.itemCount, PinFixtures.Manifest.itemTotal)
        XCTAssertEqual(result.workspaceDocCount, PinFixtures.Manifest.workspaceDocTotal)
        XCTAssertTrue(result.isExact, "the walk completed inside A6's bounds")
        XCTAssertGreaterThan(result.byteCount, 0)
        XCTAssertGreaterThan(result.itemCount, 0)

        // The other quantity, for the same root. Nothing is materialized, so occupancy is 0 —
        // and a pre-flight that answered 0 would be telling the user the download is free.
        try store.applyPinRoot(
            Pin(
                fileId: PinFixtures.Manifest.root,
                domainId: domainId,
                accountId: PinFixtures.accountId
            ),
            rootState: .pendingEnumeration,
            rootByteSize: nil
        )
        let occupancy = try XCTUnwrap(
            try store.pinOccupancy(domainId: domainId)
                .first { $0.pinRootId == PinFixtures.Manifest.root }
        )
        XCTAssertEqual(occupancy.residentBytes, 0)
        XCTAssertNotEqual(
            result.byteCount,
            occupancy.residentBytes,
            "pinnable size and pinned occupancy answer different questions and must differ here"
        )
    }

    /// D5 — exceeding A6's page bound returns the figures gathered so far with
    /// `isExact == false`, and they are then a **floor**: at or below the manifest's true totals,
    /// never above.
    func testABoundedWalkReturnsAFloorAndSaysSo() async throws {
        let client = RecordingDriveClient()
        client.fileListPages = PinFixtures.Manifest.pages()
        let sizer = PinnableSize(
            domainId: domainId,
            store: store,
            client: client,
            // One page: enough for the root's own listing and not enough to descend.
            pageLimit: 1
        )
        let result = try await sizer.pinnableSize(root: PinFixtures.Manifest.root)
        XCTAssertFalse(result.isExact, "a bound was hit, so this is a floor")
        XCTAssertLessThanOrEqual(result.byteCount, PinFixtures.Manifest.byteTotal)
        XCTAssertLessThanOrEqual(result.itemCount, PinFixtures.Manifest.itemTotal)
        XCTAssertGreaterThan(result.byteCount, 0, "a floor of nothing would not be a floor")
    }

    /// R25 — a floor never softens a block. The figure being partial makes the true total larger,
    /// not smaller, so a floor already over the threshold blocks now.
    func testAFloorOverTheBlockThresholdStillBlocks() {
        let floor = PinnableEstimate(byteCount: 400_000_000_000, itemCount: 10, isExact: false)
        XCTAssertEqual(
            PinPreflight.decide(pinnable: floor, freeSpace: 100_000_000_000),
            .block
        )
    }

    /// R22 — Drive rate limiting during a pre-flight is normal operation, not a failure.
    ///
    /// Throwing here would turn a `403 userRateLimitExceeded` into a refused pin: a fault reported
    /// for the system working as designed, which `DESIGN.md` forbids. The walk is best-effort by
    /// construction, so an interrupted one returns what it counted, marked as the floor it is.
    func testARateLimitedWalkReturnsAFloorRatherThanThrowing() async throws {
        // The root's page answers; descending into `sub` is refused, as a 403/429 would be.
        let client = RateLimitedAfterFirstPage()
        let sizer = PinnableSize(domainId: domainId, store: store, client: client)
        let result = try await sizer.pinnableSize(root: PinFixtures.Manifest.root)
        XCTAssertFalse(result.isExact)
        XCTAssertGreaterThan(result.byteCount, 0, "what was counted before the interruption")
        XCTAssertLessThan(
            result.byteCount,
            PinFixtures.Manifest.byteTotal,
            "and it is a floor: the subtree it could not reach is missing from it"
        )
    }

    /// R26's fallback: the store-only figure, always partial. Nothing in the store distinguishes
    /// "this folder is empty" from "nobody has listed this folder", so claiming exactness from
    /// rows alone would report a floor as a total.
    func testTheStoreOnlyFigureIsAlwaysAFloor() throws {
        let reader = StorePinnableSize(domainId: domainId, store: store)
        let result = try reader.estimate(root: PinFixtures.Manifest.root)
        XCTAssertEqual(result.byteCount, PinFixtures.Manifest.byteTotal)
        XCTAssertEqual(result.itemCount, PinFixtures.Manifest.itemTotal)
        XCTAssertEqual(result.workspaceDocCount, PinFixtures.Manifest.workspaceDocTotal)
        XCTAssertFalse(
            result.isExact,
            "the rows happen to be complete here, and the store still cannot know that"
        )
    }

    /// R26 — an unreachable service falls back rather than failing the pre-flight, and the caller
    /// still gets figures.
    func testTheClientFallsBackWhenTheServiceIsUnreachable() async throws {
        let client = PinPreflightClient(
            transport: FailingTransport(),
            fallback: StorePinnableSize(domainId: domainId, store: store)
        )
        let result = try await client.pinnableSize(root: PinFixtures.Manifest.root)
        XCTAssertEqual(result.byteCount, PinFixtures.Manifest.byteTotal)
        XCTAssertFalse(result.isExact)

        // The positive control: a reachable service is preferred, and its answer is the exact one.
        let reachable = PinPreflightClient(
            transport: FixedTransport(
                result: PinnableSizeResult(
                    byteCount: PinFixtures.Manifest.byteTotal,
                    itemCount: PinFixtures.Manifest.itemTotal,
                    workspaceDocCount: PinFixtures.Manifest.workspaceDocTotal,
                    isExact: true
                )
            ),
            fallback: StorePinnableSize(domainId: domainId, store: store)
        )
        let exact = try await reachable.pinnableSize(root: PinFixtures.Manifest.root)
        XCTAssertTrue(exact.isExact)
    }
}

/// Answers the first listing and refuses every one after it, which is what a per-user rate limit
/// looks like part-way through a walk.
/// Stands in for a `403 userRateLimitExceeded`. The class of the error does not matter to the
/// walk — what matters is that it does not become a refused pin.
private struct RateLimited: Error {}

private final class RateLimitedAfterFirstPage: DriveListing, @unchecked Sendable {
    private let lock = NSLock()
    private var served = 0

    func listFiles(_ request: DriveFileListRequest) async throws -> DriveFileListPage {
        lock.lock()
        let index = served
        served += 1
        lock.unlock()
        guard index == 0,
            let page = PinFixtures.Manifest.pages()[PinFixtures.Manifest.root]?.first
        else {
            throw RateLimited()
        }
        return page
    }

    func searchFiles(_ request: DriveSearchRequest) async throws -> DriveFileListPage {
        throw RateLimited()
    }
    func listSharedDrives(pageToken: String?, pageSize: Int) async throws -> DriveSharedDrivePage {
        DriveSharedDrivePage(drives: [])
    }
    func startPageToken(scope: ChangeLogScope) async throws -> String { "t" }
    func listChanges(_ request: DriveChangeListRequest) async throws -> DriveChangePage {
        DriveChangePage(changes: [])
    }
    func file(id: String, resourceKey: String?) async throws -> DriveFile {
        throw RateLimited()
    }
    func exportFormats() async throws -> [String: [String]] { [:] }
    // SCR-0012 widened `DriveListing` after this branch was cut. The walk never asks for a
    // thumbnail, so refusing is the honest stub: a double that answered one would hide a
    // pre-flight that had started making calls it has no business making.
    func thumbnailMetadata(
        _ request: DriveThumbnailMetadataRequest
    ) async throws -> DriveThumbnailMetadata {
        throw RateLimited()
    }
}

private struct FailingTransport: PinPreflightTransporting {
    func pinnableSize(root: String) async throws -> PinnableSizeResult {
        throw NSError(domain: "PinnableSizeTests", code: 1)
    }
}

private struct FixedTransport: PinPreflightTransporting {
    var result: PinnableSizeResult
    func pinnableSize(root: String) async throws -> PinnableSizeResult { result }
}
