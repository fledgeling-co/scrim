import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// SCR-0019 R11 — the v6 migration, and the discipline that keeps a migration a migration.
final class PinMembershipStateTests: StoreTestCase {
    /// **The freeze check.**
    ///
    /// `Migrations.v7PinMembershipStates` is a literal list, not `PinMembershipState.allCases`,
    /// for the reason v1 proved by doing the opposite: it derived its working-set CHECK from a live
    /// constant, SCR-0009 added `attention`, and a v1 database silently already accepted the new
    /// reason — which made `registerV2`, whose entire job was to widen that CHECK, a provable
    /// no-op. Worse, two databases both recording `user_version = 1` could carry different
    /// constraints depending on which build created them.
    ///
    /// So the literal is frozen and this test is the alarm: adding a seventh case without a v7
    /// migration fails here rather than failing in the field, where it would present as a pin that
    /// stops recording state on some machines and not others.
    func testTheFrozenVocabularyStillMatchesTheEnum() {
        XCTAssertEqual(
            Migrations.v7PinMembershipStates,
            PinMembershipState.allCases.map(\.rawValue),
            """
            `pin_membership.state`'s CHECK was frozen at v6. A new case needs its own migration; \
            editing the v6 literal would change what the identifier `v6` produces.
            """
        )
    }

    /// A database at v5 — the head before this feature — carries forward with its rows intact and
    /// gains the columns. A fresh database proves nothing: `registerV6` and `registerV7` both run,
    /// so it would be green even if v6 did nothing at all.
    func testAV5DatabaseGainsTheFillColumnsAndKeepsItsRows() throws {
        let fixtureURL = directory.appendingPathComponent("pins-v5.sqlite")
        try MigrationFixtures.materialise(version: 5, at: fixtureURL)

        let pool = try DatabasePool(
            path: fixtureURL.path,
            configuration: StoreConfiguration.makeConfiguration(label: "pins-v5")
        )
        defer { try? pool.close() }

        // The positive control: at v5 the column does not exist, so the assertion below is about
        // the migration rather than about the schema having always been this way.
        XCTAssertFalse(
            try pool.read { db in try db.columns(in: "pin_membership").contains { $0.name == "state" } }
        )
        let before = try pool.read { db in try MigrationFixtures.rowCounts(db) }
        XCTAssertGreaterThan(before["pin_membership"] ?? 0, 0, "the fixture must carry a member")

        // Migrated **up to v7 exactly**, not to head. Head moves as later features land — SCR-0016
        // took v8 — and this test is about what v7 does, so coupling it to head would make it fail
        // on a migration it is not testing.
        try Migrations.migrator().migrate(pool, upTo: SchemaVersion.migrationIdentifier(7))

        let (version, columns, after) = try pool.read { db in
            (
                try Migrations.recordedSchemaVersion(db),
                try db.columns(in: "pin_membership").map(\.name),
                try MigrationFixtures.rowCounts(db)
            )
        }
        XCTAssertEqual(version, 7, "v7 is this feature's migration")
        XCTAssertTrue(columns.contains("state"))
        XCTAssertTrue(columns.contains("byte_size"))
        XCTAssertTrue(columns.contains("state_changed_at"))
        XCTAssertEqual(after, before, "migrating forward must preserve every row")

        // A row carried forward reads as "we do not know what this needs yet", and nil rather than
        // a sentinel date for a transition that never happened.
        let carried = try pool.read { db in
            try PinMembership.fetchAll(db, sql: "SELECT * FROM pin_membership")
        }
        XCTAssertEqual(carried.first?.state, .pendingEnumeration)
        XCTAssertNil(carried.first?.stateChangedAt)
        XCTAssertNil(carried.first?.byteSize, "an unknown size is nil, never zero")
    }

    /// The CHECK is real: a state outside the frozen vocabulary is rejected at the boundary rather
    /// than stored and misread later.
    func testAnUnknownStateIsRejectedByTheSchema() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        try fixture.extensionStore.upsertItems([TestData.item(fileId: "pinned")])
        try fixture.extensionStore.applyPinRoot(
            Pin(fileId: "pinned", domainId: TestData.domain, accountId: TestData.account),
            rootState: .pendingDownload,
            rootByteSize: nil
        )
        XCTAssertThrowsError(
            try fixture.extensionStore.store.writeSyncState("test") { db in
                try db.execute(
                    sql: """
                        UPDATE pin_membership SET state = 'downloading'
                        WHERE domain_id = ? AND file_id = ?
                        """,
                    arguments: [TestData.domain, "pinned"]
                )
            },
            "a state outside the frozen vocabulary must be refused"
        )
    }

    /// R9 — the key is composite, and `pins` is its composite parent.
    ///
    /// A single-column foreign key to a composite parent key is accepted by `CREATE TABLE` and
    /// fails at runtime with `foreign key mismatch`; and GRDB's `fetchOne(db, key: <scalar>)`
    /// throws "Filtering by primary key requires a single-column primary key" against one. Both
    /// are stated here as the reason every read in `PinStore` passes all three columns.
    func testOverlappingPinsAreIndependentRows() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let store = try XCTUnwrap(fixture.extensionStore)
        try store.upsertItems([
            TestData.item(fileId: "ancestor"),
            TestData.item(fileId: "descendant"),
            TestData.item(fileId: "shared"),
        ])
        for root in ["ancestor", "descendant"] {
            try store.applyPinRoot(
                Pin(fileId: root, domainId: TestData.domain, accountId: TestData.account),
                rootState: .pendingEnumeration,
                rootByteSize: nil
            )
            try store.addPinMembers([
                PinMembership(pinRootId: root, fileId: "shared", domainId: TestData.domain)
            ])
        }

        XCTAssertEqual(
            try store.pinRootsCovering(domainId: TestData.domain, fileIds: ["shared"])["shared"],
            ["ancestor", "descendant"],
            "one item covered by two roots holds two rows"
        )
        let cleared = try store.clearPinRoot(domainId: TestData.domain, pinRootId: "ancestor")
        XCTAssertEqual(cleared.retainedByOtherRoots, ["shared"])
        XCTAssertEqual(cleared.clearedWorkingSetReasons, ["ancestor"])
        XCTAssertTrue(
            try store.workingSetReasons(domainId: TestData.domain, fileId: "shared")
                .contains(.pinned),
            "the descendant's own choice survives its ancestor being unpinned"
        )
    }

    /// The membership rows go with the `pins` row, through the composite cascade.
    func testClearingARootRemovesItsMembership() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let store = try XCTUnwrap(fixture.extensionStore)
        try store.upsertItems([TestData.item(fileId: "root"), TestData.item(fileId: "child")])
        try store.applyPinRoot(
            Pin(fileId: "root", domainId: TestData.domain, accountId: TestData.account),
            rootState: .pendingEnumeration,
            rootByteSize: nil
        )
        try store.addPinMembers([
            PinMembership(pinRootId: "root", fileId: "child", domainId: TestData.domain)
        ])
        XCTAssertEqual(try members(store).count, 2)

        let cleared = try store.clearPinRoot(domainId: TestData.domain, pinRootId: "root")
        XCTAssertEqual(cleared.removedMembers.sorted(), ["child", "root"])
        XCTAssertEqual(try members(store).count, 0)
        XCTAssertEqual(try store.pinPage(domainId: TestData.domain, after: nil, limit: 10).count, 0)
    }

    private func members(_ store: ExtensionStore) throws -> [PinMembership] {
        try store.pinMembershipPage(
            domainId: TestData.domain,
            pinRootId: nil,
            states: [],
            after: nil,
            limit: 100
        )
    }
}
