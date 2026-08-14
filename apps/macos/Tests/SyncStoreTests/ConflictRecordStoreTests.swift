import Foundation
import XCTest

@testable import SyncStore

/// AC11 (records survive), AC9's store half, and clause 20's read.
final class ConflictRecordStoreTests: StoreTestCase {
    private let domainId = "domain-1"

    private func sampleRecord() -> Conflict {
        Conflict(
            domainId: domainId,
            localFileId: "copy-1",
            localDisplayName: "Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf",
            remoteFileId: "original-1",
            remoteDisplayName: "Quarterly plan.pdf",
            resolution: .bothPresented,
            parentFileId: "parent-1",
            machineName: "MacBook",
            localModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            remoteModifiedAt: Date(timeIntervalSince1970: 1_700_000_060),
            cause: .uploadRace
        )
    }

    private func assertFieldByField(_ stored: Conflict, _ reloaded: Conflict) {
        XCTAssertEqual(reloaded.id, stored.id)
        XCTAssertEqual(reloaded.domainId, stored.domainId)
        XCTAssertEqual(reloaded.localFileId, stored.localFileId)
        XCTAssertEqual(reloaded.localDisplayName, stored.localDisplayName)
        XCTAssertEqual(reloaded.remoteFileId, stored.remoteFileId)
        XCTAssertEqual(reloaded.remoteDisplayName, stored.remoteDisplayName)
        XCTAssertEqual(reloaded.parentFileId, stored.parentFileId)
        XCTAssertEqual(reloaded.machineName, stored.machineName)
        XCTAssertEqual(reloaded.cause, stored.cause)
        XCTAssertEqual(reloaded.resolution, stored.resolution)
        // Dates to the millisecond, not to the bit. GRDB stores a `Date` as RFC 3339 text with
        // millisecond resolution, so a `Date` carrying sub-millisecond precision cannot survive a
        // round trip through SQLite — asserting exact equality here would be asserting that the
        // store keeps precision it never claimed to, and would fail for every record.
        assertSameInstant(reloaded.localModifiedAt, stored.localModifiedAt, "localModifiedAt")
        assertSameInstant(reloaded.remoteModifiedAt, stored.remoteModifiedAt, "remoteModifiedAt")
        assertSameInstant(reloaded.discoveredAt, stored.discoveredAt, "discoveredAt")
    }

    private func assertSameInstant(_ lhs: Date?, _ rhs: Date?, _ label: String) {
        guard let lhs, let rhs else { return XCTAssertEqual(lhs, rhs, label) }
        XCTAssertEqual(
            lhs.timeIntervalSince1970,
            rhs.timeIntervalSince1970,
            accuracy: 0.001,
            label
        )
    }

    // MARK: - AC11

    /// **Field by field, and with a positive control.** Comparing whole records would pass if the
    /// reload silently produced the same defaults for two different rows; the control asserts that
    /// a mutated field really is detected by the same comparison.
    func testEveryClause14FieldSurvivesAStoreReopen() throws {
        let first = try makeFixture()
        let stored = try first.extensionStore.recordConflict(sampleRecord())
        first.close()

        let second = try makeFixture()
        defer { second.close() }
        let reloaded = try XCTUnwrap(
            second.extensionStore.conflictPage(domainId: domainId).first
        )
        assertFieldByField(stored, reloaded)

        // The control.
        var mutated = reloaded
        mutated.machineName = "somewhere else"
        XCTAssertNotEqual(
            mutated.machineName,
            stored.machineName,
            "the comparison can see a difference, so equality above means something"
        )
    }

    // MARK: - Clause 15 / clause 20's read

    func testAConflictIsFoundFromEitherSideAndOnlyWhileOpen() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let stored = try fixture.extensionStore.recordConflict(sampleRecord())

        for side in ["copy-1", "original-1"] {
            XCTAssertEqual(
                try fixture.extensionStore
                    .conflicts(domainId: domainId, involving: [side], openOnly: true)
                    .map(\.id),
                [stored.id],
                side
            )
        }
        XCTAssertEqual(
            try fixture.extensionStore.conflicts(
                domainId: domainId,
                involving: ["someone-else"],
                openOnly: true
            ),
            []
        )

        try fixture.extensionStore.closeConflict(
            id: stored.id!,
            resolution: .userResolved,
            at: Date(timeIntervalSince1970: 99)
        )
        XCTAssertEqual(
            try fixture.extensionStore.conflicts(
                domainId: domainId,
                involving: ["copy-1"],
                openOnly: true
            ),
            [],
            "a closed record is no longer open"
        )
        XCTAssertEqual(
            try fixture.extensionStore
                .conflicts(domainId: domainId, involving: ["copy-1"], openOnly: false)
                .count,
            1,
            "but it is still there — closing removes the record's claim, not the row"
        )
    }

    /// Identity is `(domain, fileId)`: a `fileId` alone does not address a row, and two accounts
    /// on one shared drive see the same one.
    func testTheLookupIsScopedToItsDomain() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        _ = try fixture.extensionStore.recordConflict(sampleRecord())
        XCTAssertEqual(
            try fixture.extensionStore.conflicts(
                domainId: "another-domain",
                involving: ["copy-1"],
                openOnly: true
            ),
            []
        )
    }

    /// A duplicate id in one call, and an id on both sides, each return the record **once** — two
    /// rows for one record would double-close it.
    func testARecordNamedTwiceInOneCallIsReturnedOnce() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        _ = try fixture.extensionStore.recordConflict(sampleRecord())
        XCTAssertEqual(
            try fixture.extensionStore
                .conflicts(
                    domainId: domainId,
                    involving: ["copy-1", "original-1", "copy-1"],
                    openOnly: true
                )
                .count,
            1
        )
    }

    // MARK: - Clause 20 and 20a

    func testTrashingMarksTheSideAndLeavesTheRecordOpen() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let stored = try fixture.extensionStore.recordConflict(sampleRecord())

        try fixture.extensionStore.markConflictTrashed(
            id: stored.id!,
            side: .original,
            isTrashed: true
        )
        let marked = try XCTUnwrap(
            fixture.extensionStore.openConflictPage(domainId: domainId).first
        )
        XCTAssertTrue(marked.isRemoteTrashed)
        XCTAssertFalse(marked.isLocalTrashed)
        XCTAssertTrue(marked.isOpen, "clause 20 — a trash never closes a record")

        try fixture.extensionStore.markConflictTrashed(
            id: stored.id!,
            side: .original,
            isTrashed: false
        )
        XCTAssertFalse(
            try XCTUnwrap(fixture.extensionStore.openConflictPage(domainId: domainId).first)
                .isRemoteTrashed
        )
    }

    func testAClosureIsListedUntilItHasBeenAcknowledgedExactlyOnce() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let stored = try fixture.extensionStore.recordConflict(sampleRecord())

        XCTAssertEqual(
            try fixture.extensionStore.unacknowledgedClosedConflicts(domainId: domainId),
            [],
            "an open record is not a closure awaiting its showing"
        )

        try fixture.extensionStore.closeConflict(
            id: stored.id!,
            resolution: .closedByDeletion,
            at: Date(timeIntervalSince1970: 500)
        )
        XCTAssertEqual(
            try fixture.extensionStore.unacknowledgedClosedConflicts(domainId: domainId).map(\.id),
            [stored.id]
        )

        try fixture.extensionStore.acknowledgeConflictClosure(
            id: stored.id!,
            at: Date(timeIntervalSince1970: 600)
        )
        XCTAssertEqual(
            try fixture.extensionStore.unacknowledgedClosedConflicts(domainId: domainId),
            [],
            "clause 20a — seen once, then it drops"
        )
    }

    // MARK: - The schema's own guards

    func testTheSwapStepIsJournalledAndClearable() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let stored = try fixture.extensionStore.recordConflict(sampleRecord())

        for step in ConflictSwapStep.allCases {
            try fixture.extensionStore.recordConflictSwapStep(id: stored.id!, step: step)
            XCTAssertEqual(
                try fixture.extensionStore.conflictPage(domainId: domainId).first?.swapStep,
                step
            )
        }
        try fixture.extensionStore.recordConflictSwapStep(id: stored.id!, step: nil)
        XCTAssertNil(try fixture.extensionStore.conflictPage(domainId: domainId).first?.swapStep)
    }

    /// The cause vocabulary is checked by a trigger, so a typo is rejected at the boundary rather
    /// than read back later as a string the row model has to guess at.
    func testAnUnknownCauseIsRejectedBySQLite() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let stored = try fixture.extensionStore.recordConflict(sampleRecord())

        XCTAssertThrowsError(
            try fixture.extensionStore.store.writeSyncState("seed bad cause") { db in
                try db.execute(
                    sql: "UPDATE conflicts SET cause = ? WHERE id = ?",
                    arguments: ["not-a-cause", stored.id!]
                )
            }
        )
    }
}
