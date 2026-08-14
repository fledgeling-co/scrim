import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// SCR-0020 AC2 — an account written through the host role is read back by a **second store
/// instance opened separately**.
///
/// This is the test that would have caught the defect at any point in the last nineteen items,
/// and it needs no entitlement, no registered domain and no signed build. The second instance is
/// the whole point: an in-memory dictionary passes a same-instance round trip and fails this one,
/// which is exactly the difference between "sign in, quit, relaunch" working and not.
final class AccountRecordDurabilityTests: StoreTestCase {
    private func makeRow(
        accountId: String = "acct-1",
        domainIdentifier: String = "11111111-1111-1111-1111-111111111111"
    ) -> AccountRecordRow {
        AccountRecordRow(
            accountId: accountId,
            email: "luke@rhodes.gg",
            displayName: "Luke",
            domainIdentifier: domainIdentifier,
            connectionState: "connected",
            lastErrorClass: "none",
            domainState: "healthy",
            connectionEndedAt: nil
        )
    }

    /// AC2. The writing handle is **closed** before the reading one is opened, so nothing shared
    /// in this process's memory can carry the answer — the row has to have reached the file.
    func testARecordWrittenByOneStoreInstanceIsReadByAnother() throws {
        let locator = DirectoryAppGroupLocator(directory: directory)

        let writer = try HostStore.open(locator: locator)
        try writer.upsertAccountRecord(makeRow())
        writer.close()

        let reader = try HostStore.open(locator: locator)
        defer { reader.close() }
        let read = try reader.accountRecordRow(accountId: "acct-1")

        XCTAssertEqual(read, makeRow(), "the account record did not survive reopening the store")
    }

    /// The cross-*role* half, which is the one that reproduces "the extension cannot see the
    /// account". The extension opens its own handle and reads what the host wrote.
    func testTheExtensionRoleReadsTheRecordTheHostWrote() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.hostStore.upsertAccountRecord(makeRow())

        XCTAssertEqual(
            try fixture.extensionStore.accountRecordRow(
                domainIdentifier: "11111111-1111-1111-1111-111111111111"
            ),
            makeRow(),
            "the extension role must resolve the record that owns its domain (R3)"
        )
    }

    /// R2 — the extension never writes an account record, refused at the store's role gate as
    /// well as by having no writer handle to reach for.
    func testTheExtensionRoleCannotWriteAnAccountRecord() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        XCTAssertThrowsError(
            try fixture.extensionStore.store.writeAccountRecords("upsertAccountRecord") { db in
                try self.makeRow().save(db)
            }
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .roleNotPermitted(role: .fileProviderExtension, operation: "upsertAccountRecord")
            )
        }
    }

    func testUpsertReplacesTheWholeRecordAndDeleteRemovesIt() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let host = fixture.hostStore!

        try host.upsertAccountRecord(makeRow())
        var updated = makeRow()
        updated.connectionState = "signedOut"
        updated.displayName = nil
        try host.upsertAccountRecord(updated)

        XCTAssertEqual(try host.accountRecordRow(accountId: "acct-1"), updated)
        XCTAssertEqual(try host.accountRecordPage().count, 1, "upsert must not insert a second row")

        try host.deleteAccountRecord(accountId: "acct-1")
        XCTAssertNil(try host.accountRecordRow(accountId: "acct-1"))
    }

    /// The UNIQUE index on `domain_identifier`. Two accounts claiming one Finder location would
    /// make "which account owns this domain" ambiguous, and the wrong answer mounts one person's
    /// Drive under another's sidebar entry — so it fails at the boundary.
    func testTwoAccountsCannotClaimOneDomainIdentifier() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let host = fixture.hostStore!

        try host.upsertAccountRecord(makeRow(accountId: "acct-1"))
        XCTAssertThrowsError(
            try host.upsertAccountRecord(makeRow(accountId: "acct-2"))
        )
    }

    /// The three v9 CHECK constraints, one probe each. A vocabulary that is not enforced is a
    /// column of free text with a comment above it.
    func testTheSchemaRejectsValuesOutsideTheFrozenVocabularies() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let host = fixture.hostStore!

        for (column, value) in [
            ("connection_state", "connectionState"),
            ("last_error_class", "fatal"),
            ("domain_state", "removed"),
        ] {
            var row = makeRow()
            switch column {
            case "connection_state": row.connectionState = value
            case "last_error_class": row.lastErrorClass = value
            default: row.domainState = value
            }
            XCTAssertThrowsError(
                try host.upsertAccountRecord(row),
                "the v9 CHECK on \(column) accepted '\(value)'"
            )
        }
    }

    /// R1's divergence, asserted rather than merely commented: `accounts` is **not** tombstone
    /// guarded and **not** domain-purged. SCR-0004's removal sequence writes the tombstone at
    /// step one and marks the record on any later failure; a guard here would replace the real
    /// failure with a tombstone rejection, and a purge would delete the record five steps early.
    func testPurgingADomainLeavesItsAccountRecordForTheRemovalSequenceToDelete() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let host = fixture.hostStore!
        let domain = "11111111-1111-1111-1111-111111111111"

        try host.upsertAccountRecord(makeRow(domainIdentifier: domain))
        try host.purgeDomain(domain)

        XCTAssertNotNil(
            try host.accountRecordRow(accountId: "acct-1"),
            "purgeDomain must not delete the account record — RemovalSequence.deleteAccountRecord does"
        )
        var marked = makeRow(domainIdentifier: domain)
        marked.domainState = "removalInterrupted"
        marked.domainStateStep = "removeDomain"
        XCTAssertNoThrow(
            try host.upsertAccountRecord(marked),
            "a tombstoned domain must not block the removal sequence's own bookkeeping write"
        )
    }

    /// Paging, because `allRecords()` is built on it and a page-size boundary that silently
    /// truncates would lose accounts rather than fail.
    func testAccountsPageInAccountIdOrder() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let host = fixture.hostStore!

        for index in 1...5 {
            try host.upsertAccountRecord(
                makeRow(
                    accountId: "acct-\(index)",
                    domainIdentifier: "0000000\(index)-0000-0000-0000-000000000000"
                )
            )
        }

        let first = try host.accountRecordPage(after: nil, limit: 2)
        XCTAssertEqual(first.map(\.accountId), ["acct-1", "acct-2"])
        let next = try host.accountRecordPage(after: first.last?.accountId, limit: 2)
        XCTAssertEqual(next.map(\.accountId), ["acct-3", "acct-4"])
    }
}
