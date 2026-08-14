import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// The v8 schema's frozen vocabularies, and the store surface SCR-0016 reads through.
///
/// A migration written against a live enum stops being a migration: v1 derived its working-set
/// CHECK from `WorkingSetReason.allCases`, so a v1 database silently already accepted a reason v1
/// never shipped and the migration that widened it was a provable no-op. These assertions are what
/// make v8's literals *frozen* rather than merely stale — a seventh reason cannot be added without
/// either a v9 migration or a failing test here.
final class EvictionVocabularyTests: StoreTestCase {
    func testTheFrozenReasonListAndTheEnumStillAgree() {
        XCTAssertEqual(
            Migrations.v8EvictionReasons.sorted(),
            EvictionReason.allCases.map(\.rawValue).sorted()
        )
        XCTAssertEqual(
            Migrations.v8EvictionTerminationReasons.sorted(),
            EvictionTerminationReason.allCases.map(\.rawValue).sorted()
        )
        XCTAssertEqual(
            Migrations.v8EvictionTriggers.sorted(),
            EvictionTrigger.allCases.map(\.rawValue).sorted()
        )
    }

    /// `nonEvictableChildren` is not spellable as a blocker reason at any layer — not in the enum,
    /// and not in the column's CHECK. Clause 4's ban is structural in both places.
    func testTheSchemaRejectsNonEvictableChildrenAsAReason() throws {
        let fixture = try makeFixture()
        let store = fixture.extensionStore!
        let run = EvictionRun(
            domainId: "d1",
            targets: ["t"],
            trigger: .finderAction,
            startedAt: Date()
        )
        try store.recordEvictionRun(run, blockers: [])

        XCTAssertThrowsError(
            try store.store.writeSyncState("bad-reason") { db in
                try db.execute(
                    sql: """
                        INSERT INTO eviction_blockers
                            (run_id, domain_id, item_identifier, display_name, reason, is_retryable)
                        VALUES (?, ?, ?, ?, 'nonEvictableChildren', 0)
                        """,
                    arguments: [run.runId, "d1", "x", "x.bin"]
                )
            }
        )
        // The positive control: a legal reason inserts through the same statement, so the throw
        // above is the CHECK doing its job rather than the statement being wrong.
        try store.store.writeSyncState("good-reason") { db in
            try db.execute(
                sql: """
                    INSERT INTO eviction_blockers
                        (run_id, domain_id, item_identifier, display_name, reason, is_retryable)
                    VALUES (?, ?, ?, ?, 'keptOffline', 0)
                    """,
                arguments: [run.runId, "d1", "x", "x.bin"]
            )
        }
    }

    /// Clause 3 and clause 20 are one row, and it survives being read back by the other role — A5's
    /// case, where a Finder-initiated run completes while the host is quit.
    func testARunAndItsBlockersRoundTripThroughTheStore() throws {
        let fixture = try makeFixture()
        let store = fixture.extensionStore!
        let run = EvictionRun(
            domainId: "d1",
            targets: ["t1", "t2"],
            trigger: .storagePanel,
            bytesConsidered: 1_100,
            bytesFreed: 890,
            itemsEvicted: 12,
            itemsExamined: 40,
            passCount: 3,
            terminationReason: .capped,
            clearedPinRoots: ["t1"],
            startedAt: Date(timeIntervalSince1970: 1),
            completedAt: Date(timeIntervalSince1970: 9)
        )
        try store.recordEvictionRun(
            run,
            blockers: [
                EvictionBlocker(
                    itemIdentifier: "b1",
                    displayName: "contract-final.docx",
                    reason: .notUploaded,
                    rawErrorDomain: "NSFileProviderErrorDomain",
                    rawErrorCode: -2_007
                )
            ]
        )

        let read = try XCTUnwrap(store.latestEvictionRun(domainId: "d1"))
        XCTAssertEqual(read.run.targets, ["t1", "t2"])
        XCTAssertEqual(read.run.clearedPinRoots, ["t1"])
        XCTAssertEqual(read.run.terminationReason, .capped)
        XCTAssertEqual(read.run.bytesFreed, 890)
        XCTAssertEqual(read.blockers.count, 1)
        XCTAssertEqual(read.blockers[0].reason, .notUploaded)
        XCTAssertEqual(read.blockers[0].rawErrorCode, -2_007)
        XCTAssertFalse(read.blockers[0].isRetryable == false, "notUploaded is retryable")
    }

    /// Recording the same run twice replaces its blockers rather than accumulating them. A run is
    /// one event; two writes that append would make the "left alone" count grow on every replay.
    func testRerecordingARunReplacesItsBlockers() throws {
        let fixture = try makeFixture()
        let store = fixture.extensionStore!
        var run = EvictionRun(
            domainId: "d1",
            targets: ["t"],
            trigger: .finderAction,
            startedAt: Date(),
            completedAt: Date()
        )
        try store.recordEvictionRun(
            run,
            blockers: [
                EvictionBlocker(itemIdentifier: "a", displayName: "a.bin", reason: .openElsewhere),
                EvictionBlocker(itemIdentifier: "b", displayName: "b.bin", reason: .hardLinked),
            ]
        )
        run.bytesFreed = 10
        try store.recordEvictionRun(
            run,
            blockers: [
                EvictionBlocker(itemIdentifier: "a", displayName: "a.bin", reason: .openElsewhere)
            ]
        )

        let read = try XCTUnwrap(store.latestEvictionRun(domainId: "d1"))
        XCTAssertEqual(read.blockers.map(\.itemIdentifier), ["a"])
        XCTAssertEqual(read.run.bytesFreed, 10)
    }

    /// The tombstone guards the two new tables like every other domain-scoped one: a run row
    /// landing after `purgeDomain` is a corpse that survives the teardown.
    func testATombstonedDomainRejectsARunRow() throws {
        let fixture = try makeFixture()
        let store = fixture.extensionStore!
        // Through the host's own purge, which is the only role allowed to write a tombstone.
        try fixture.hostStore.purgeDomain("d1")

        XCTAssertThrowsError(
            try store.recordEvictionRun(
                EvictionRun(
                    domainId: "d1",
                    targets: ["t"],
                    trigger: .finderAction,
                    startedAt: Date()
                ),
                blockers: []
            )
        )
        // The positive control: an untombstoned domain writes through the same call.
        try store.recordEvictionRun(
            EvictionRun(
                domainId: "d2",
                targets: ["t"],
                trigger: .finderAction,
                startedAt: Date()
            ),
            blockers: []
        )
    }
}
