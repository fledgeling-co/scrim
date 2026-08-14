import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC12(a) and clause 14 — attributing a materialized-set shrink to macOS, by exclusion.
///
/// **The two zeros are the criterion.** An attributor that explains every shrink passes the first
/// third of this on its own, and would tell a user their Mac was low on space when someone else
/// deleted a file in Drive.
final class AutomaticEvictionAttributorTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private let domainId = EvictionFixtures.domainId
    private let start = Date(timeIntervalSince1970: 100_000)
    private var end: Date { start.addingTimeInterval(600) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try EvictionFixtures.makeStore()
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

    private var attributor: AutomaticEvictionAttributor {
        AutomaticEvictionAttributor(domainId: domainId, store: store)
    }

    private func snapshots(
        before: [MaterializedItem],
        after: [MaterializedItem]
    ) -> (MaterializedSnapshot, MaterializedSnapshot) {
        (
            MaterializedSnapshot(takenAt: start, items: before),
            MaterializedSnapshot(takenAt: end, items: after)
        )
    }

    // MARK: - The shrink nothing explains

    func testAnUnexplainedShrinkProducesTheAutomaticEvictionReport() throws {
        let (before, after) = snapshots(
            before: [
                MaterializedItem(fileID: "a", bytes: 4_000),
                MaterializedItem(fileID: "b", bytes: 1_000),
            ],
            after: [MaterializedItem(fileID: "b", bytes: 1_000)]
        )

        let report = try XCTUnwrap(attributor.attribute(before: before, after: after))

        XCTAssertEqual(report.bytesReclaimed, 4_000)
        XCTAssertEqual(report.itemCount, 1)
        XCTAssertEqual(report.observedFrom, start)
        XCTAssertEqual(report.observedTo, end)
        // Clause 14 — it is **not a fault**. `DESIGN.md` forbids presenting a system working as
        // designed as an error, and this is the flag every surface reads.
        XCTAssertEqual(report.cause, .localDiskPressure(.automaticEviction))
        XCTAssertFalse(report.cause.isFault)
    }

    // MARK: - The first zero: our own run

    /// A shrink this feature caused is subtracted, because the run is on record.
    func testAShrinkCausedByOurOwnRunProducesNoReport() throws {
        let run = EvictionRun(
            domainId: domainId,
            targets: ["a"],
            trigger: .finderAction,
            itemsEvicted: 1,
            startedAt: start.addingTimeInterval(10),
            completedAt: start.addingTimeInterval(20)
        )
        try store.upsertItems([EvictionFixtures.blob("a", parentId: nil, bytes: 4_000)])
        try store.recordEvictionRun(run, blockers: [])

        let (before, after) = snapshots(
            before: [MaterializedItem(fileID: "a", bytes: 4_000)],
            after: []
        )

        XCTAssertNil(try attributor.attribute(before: before, after: after))
    }

    // MARK: - The second zero: the sync engine's own removals

    /// A remote delete applied by SCR-0005's delta loop shrinks the set exactly as an eviction
    /// does. Calling it macOS's doing is the defect this whole subtraction exists to prevent.
    func testAShrinkCausedByARemoteDeleteProducesNoReport() throws {
        try store.upsertItems([EvictionFixtures.blob("a", parentId: nil, bytes: 4_000)])
        _ = try store.applyEnumerationDelta(
            EnumerationDelta(domainId: domainId, deletions: ["a"])
        )

        let journal = try store.changeJournalPage(
            domainId: domainId,
            afterGeneration: 0,
            limit: 10
        )
        XCTAssertEqual(journal.map(\.kind), [.delete], "the fixture recorded a remote delete")
        let recordedAt = try XCTUnwrap(journal.first?.recordedAt)

        let before = MaterializedSnapshot(
            takenAt: recordedAt.addingTimeInterval(-60),
            items: [MaterializedItem(fileID: "a", bytes: 4_000)]
        )
        let after = MaterializedSnapshot(
            takenAt: recordedAt.addingTimeInterval(60),
            items: []
        )

        XCTAssertNil(try attributor.attribute(before: before, after: after))
    }

    /// The removal walk pages. A journal longer than one page with the delete in the *second* page
    /// still subtracts it.
    ///
    /// *Passes while broken:* a single `changeJournalPage(afterGeneration: 0, limit: 1000)` — which
    /// is what this started as — returns the first thousand entries and misses everything after
    /// them, failing in the one direction that matters: a file someone deleted in Drive presented
    /// to the user as macOS reclaiming space on their Mac.
    func testTheRemovalWalkPagesPastTheFirstThousandEntries() throws {
        // 1,200 ordinary updates, then the delete — so the delete is past the first page.
        for batch in 0..<12 {
            let items = (0..<100).map { index -> Item in
                EvictionFixtures.blob("f\(batch)-\(index)", parentId: nil, bytes: 1)
            }
            _ = try store.applyEnumerationDelta(
                EnumerationDelta(domainId: domainId, upserts: items)
            )
        }
        try store.upsertItems([EvictionFixtures.blob("late", parentId: nil, bytes: 4_000)])
        _ = try store.applyEnumerationDelta(
            EnumerationDelta(domainId: domainId, deletions: ["late"])
        )

        let journal = try store.changeJournalPage(
            domainId: domainId,
            afterGeneration: 0,
            limit: 1_000
        )
        XCTAssertEqual(journal.count, 1_000, "the fixture must overflow one page")
        XCTAssertFalse(
            journal.contains { $0.fileId == "late" },
            "and the delete must be past it, or this asserts nothing"
        )

        // Generations advance per delta *batch*, not per row, so the delete's generation is 13
        // while the first page of 1,000 entries stops inside generation 10. Found by walking
        // rather than by a guessed number.
        var deletedAt: Date?
        var generation: Int64 = 0
        while deletedAt == nil {
            let page = store.changeJournalPageOrEmpty(
                domainId: domainId,
                afterGeneration: generation,
                limit: 1_000
            )
            if page.isEmpty { break }
            deletedAt = page.first { $0.fileId == "late" }?.recordedAt
            generation = page.last?.generation ?? generation + 1
        }
        let deleteTime = try XCTUnwrap(deletedAt)
        let before = MaterializedSnapshot(
            takenAt: deleteTime.addingTimeInterval(-60),
            items: [MaterializedItem(fileID: "late", bytes: 4_000)]
        )
        let after = MaterializedSnapshot(takenAt: deleteTime.addingTimeInterval(60), items: [])

        XCTAssertNil(try attributor.attribute(before: before, after: after))
    }

    /// A local delete SCR-0007 recorded. It reaches the attributor as an operation rather than
    /// from a table this feature owns, which is why the parameter exists.
    func testAShrinkCausedByALocalDeleteProducesNoReport() throws {
        let (before, after) = snapshots(
            before: [MaterializedItem(fileID: "a", bytes: 4_000)],
            after: []
        )

        XCTAssertNil(
            try attributor.attribute(
                before: before,
                after: after,
                additionalOperations: [
                    RecordedLocalOperation(
                        kind: .localDelete,
                        fileID: "a",
                        at: start.addingTimeInterval(30)
                    )
                ]
            )
        )
    }

    // MARK: - Pinned roots

    /// A pinned item is never in the freed set. Whether the pin set survives a real system
    /// eviction is macOS policy (AC12(b)); excluding it here means the report never claims we let
    /// a kept-offline file go, which is the claim that would be most damaging to get wrong.
    func testPinnedRootsAreAbsentFromTheFreedSet() throws {
        let (before, after) = snapshots(
            before: [
                MaterializedItem(fileID: "pinned", bytes: 9_000, isPinned: true),
                MaterializedItem(fileID: "cache", bytes: 1_000),
            ],
            after: []
        )

        let report = try XCTUnwrap(attributor.attribute(before: before, after: after))

        XCTAssertEqual(report.itemCount, 1)
        XCTAssertEqual(report.bytesReclaimed, 1_000, "the pinned bytes are not claimed as freed")
    }

    // MARK: - No error row, no decoration

    /// Clause 14's last requirement: the path emits **no** error-classification record and changes
    /// no decoration. `quotaPaused`, `rateLimited` and this are all the system working as designed;
    /// `DESIGN.md` forbids badging a non-fault.
    func testAttributionWritesNoErrorRow() throws {
        let (before, after) = snapshots(
            before: [MaterializedItem(fileID: "a", bytes: 4_000)],
            after: []
        )

        _ = try attributor.attribute(before: before, after: after)

        XCTAssertTrue(
            try store.errorPage(domainId: domainId, faultsOnly: false, after: nil, limit: 50)
                .isEmpty
        )
        // The positive control: the error table does record when something asks it to, so the
        // emptiness above is a fact about this path rather than about the fixture.
        _ = try store.recordError(
            domainId: domainId,
            errorClass: .rateLimited,
            fileId: nil,
            message: "backing off"
        )
        XCTAssertEqual(
            try store.errorPage(domainId: domainId, faultsOnly: false, after: nil, limit: 50).count,
            1
        )
    }

    /// Clause 14's residual case: a shrink that is fully accounted for is a diagnostics note, not
    /// a presented surface. Returning `nil` for "no shrink" and for "explained shrink" alike would
    /// lose the difference.
    func testAFullyAccountedShrinkIsDistinguishableFromNoShrink() throws {
        let (before, after) = snapshots(
            before: [MaterializedItem(fileID: "a", bytes: 4_000)],
            after: []
        )
        let operations = [
            RecordedLocalOperation(kind: .unpin, fileID: "a", at: start.addingTimeInterval(5))
        ]
        let report = try attributor.attribute(
            before: before,
            after: after,
            additionalOperations: operations
        )

        XCTAssertNil(report)
        XCTAssertNotNil(
            attributor.unattributableNote(before: before, after: after, report: report)
        )
        // No shrink at all: nothing to note.
        let steady = MaterializedSnapshot(takenAt: end, items: before.items)
        XCTAssertNil(
            attributor.unattributableNote(before: before, after: steady, report: nil)
        )
    }
}

extension StoreReading {
    /// A non-throwing page read, so the walk above reads as a walk rather than as error handling.
    func changeJournalPageOrEmpty(
        domainId: String,
        afterGeneration: Int64,
        limit: Int
    ) -> [ChangeJournalEntry] {
        (try? changeJournalPage(
            domainId: domainId,
            afterGeneration: afterGeneration,
            limit: limit
        )) ?? []
    }
}
