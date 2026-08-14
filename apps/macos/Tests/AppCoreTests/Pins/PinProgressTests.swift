import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC16 — progress is **counted**, never derived.
///
/// `globalProgress(for:)` is domain-wide and additive — "If new operations of the matching kind
/// arrive while the global progress is already ongoing, they will just be summed to the existing
/// global progress" — and SCR-0008 already records from the same header that it idles at `1` and
/// `finished` rather than at zero. There is no system-supplied per-root completion, so every
/// figure here comes from rows. No assertion in this file reads `globalProgress`.
final class PinProgressTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private let domainId = PinFixtures.domainId

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try PinFixtures.makeStore()
        store = made.store
        directory = made.directory
    }

    override func tearDownWithError() throws {
        store?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
        store = nil
        directory = nil
        try super.tearDownWithError()
    }

    /// 412 of 980, counted from the rows that exist.
    func testItemsDoneOverItemsKnown() throws {
        let known = 980
        let done = 412
        try seed(rootId: "counted", children: known - 1)
        let members = try allMembers()
        XCTAssertEqual(members.count, known)

        for member in members.prefix(done) {
            _ = try store.advancePinMembership(
                domainId: domainId,
                pinRootId: "counted",
                fileId: member.fileId,
                to: .materialized,
                origin: .reconciliation,
                byteSize: nil
            )
        }

        let progress = try store.pinRootProgress(domainId: domainId, pinRootId: "counted")
        XCTAssertEqual(progress.materializedCount, done)
        XCTAssertEqual(progress.knownCount, known)
        XCTAssertFalse(progress.isComplete)
    }

    /// R27 — the denominator is allowed to **grow** as discovery proceeds, and never shrinks below
    /// the materialized count. A denominator that moved down would be a completion figure going
    /// backwards, which reads as work being undone.
    func testTheDenominatorGrowsAcrossPassesAndNeverDropsBelowTheNumerator() async throws {
        try store.upsertItems([
            PinFixtures.folder("growing"),
            PinFixtures.blob("first", parentId: "growing"),
        ])
        let engine = makeEngine()
        _ = try await engine.pinRoot(fileId: "growing", confirmation: .confirmed)
        _ = try await engine.pump()
        _ = try await engine.reconcile(observing: FixedMaterializedSet(fileIds: ["growing"]))
        let firstPass = try store.pinRootProgress(domainId: domainId, pinRootId: "growing")

        // Discovery finds more.
        try store.upsertItems([
            PinFixtures.blob("second", parentId: "growing"),
            PinFixtures.blob("third", parentId: "growing"),
        ])
        _ = try await engine.pump()
        let secondPass = try store.pinRootProgress(domainId: domainId, pinRootId: "growing")

        XCTAssertGreaterThan(secondPass.knownCount, firstPass.knownCount, "the denominator grew")
        XCTAssertGreaterThanOrEqual(secondPass.knownCount, secondPass.materializedCount)
        XCTAssertGreaterThanOrEqual(firstPass.knownCount, firstPass.materializedCount)
    }

    /// R28 — a root whose subtree has not begun enumeration exposes a state and **no total**.
    /// SCR-0008 clause 17 renders that `Queued` and `—`; a zero here would be a placeholder byte
    /// total put there to make a bar move.
    func testARootWithNoEnumerationReportsNoByteTotal() async throws {
        try store.upsertItems([PinFixtures.folder("unknown-size")])
        let engine = makeEngine()
        _ = try await engine.pinRoot(fileId: "unknown-size", confirmation: .confirmed)

        let progress = try store.pinRootProgress(domainId: domainId, pinRootId: "unknown-size")
        XCTAssertNil(progress.knownByteTotal, "nil, not zero — nothing is known yet")
        XCTAssertEqual(progress.materializedCount, 0)
        XCTAssertFalse(progress.isComplete)

        // The positive control: once a sized member exists, a total appears.
        try store.upsertItems([PinFixtures.blob("sized", parentId: "unknown-size", size: 4_096)])
        _ = try await engine.pump()
        let after = try store.pinRootProgress(domainId: domainId, pinRootId: "unknown-size")
        XCTAssertEqual(after.knownByteTotal, 4_096)
    }

    // MARK: - Helpers

    private func allMembers() throws -> [PinMembership] {
        try store.pinMembershipPage(
            domainId: domainId,
            pinRootId: nil,
            states: [],
            after: nil,
            limit: StoreTuning.maximumPageSize
        )
    }

    private func seed(rootId: String, children: Int) throws {
        try store.upsertItems([PinFixtures.folder(rootId)])
        try store.applyPinRoot(
            Pin(fileId: rootId, domainId: domainId, accountId: PinFixtures.accountId),
            rootState: .pendingEnumeration,
            rootByteSize: nil
        )
        let rows = (0..<children).map {
            PinFixtures.blob(String(format: "c-%04d", $0), parentId: rootId, size: 1_000)
        }
        try store.upsertItems(rows)
        try store.addPinMembers(
            rows.map {
                PinMembership(
                    pinRootId: rootId,
                    fileId: $0.fileId,
                    domainId: domainId,
                    state: .pendingDownload,
                    byteSize: $0.remoteSize
                )
            }
        )
    }

    private func makeEngine() -> PinEngine {
        PinEngine(
            domainId: domainId,
            domainIdentifier: PinFixtures.domainIdentifier,
            accountId: PinFixtures.accountId,
            store: store,
            signalling: RecordingSignaller(),
            requester: RecordingRequester(),
            freeSpace: SettableFreeSpace(900_000_000_000),
            sizing: FixedSizing(
                result: PinnableSizeResult(
                    byteCount: 1_000,
                    itemCount: 1,
                    workspaceDocCount: 0,
                    isExact: true
                )
            )
        )
    }
}
