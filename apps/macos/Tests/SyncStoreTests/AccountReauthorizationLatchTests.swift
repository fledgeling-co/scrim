import Foundation
import XCTest

@testable import SyncStore

/// SCR-0002 R22 across the process boundary: the extension can latch an account as needing
/// reauthorization, and nothing routine can quietly un-latch it.
///
/// The second half is the one worth having tests for. A targeted three-column UPDATE from the
/// extension looks sufficient and is not: WAL serialises writers, it does not merge columns. The
/// host holds a "connected" snapshot, the extension latches, the host re-states its whole row, and
/// the latch is gone. Nothing is torn — the fact is simply erased by a writer that never knew it,
/// on exactly the three columns `validAccessToken` reads to decide whether to stop trying a dead
/// refresh token. That is a logical lost update, and it is invisible to a test that only checks
/// the extension's write landed.
final class AccountReauthorizationLatchTests: StoreTestCase {
    private static let account = "sub-1"

    private func seedConnected(_ fixture: StoreFixture) throws -> AccountRecordRow {
        let row = AccountRecordRow(
            accountId: Self.account,
            email: "a@example.com",
            domainIdentifier: "dom-1",
            connectionState: AccountRecordRow.connectedState,
            lastErrorClass: AccountRecordRow.noErrorClass,
            domainState: "healthy",
            domainStateStep: nil,
            connectionEndedAt: nil
        )
        try fixture.hostStore.upsertAccountRecord(row)
        return row
    }

    private func state(_ fixture: StoreFixture) throws -> String? {
        try fixture.hostStore.accountRecordPage(after: nil, limit: 10)
            .first { $0.accountId == Self.account }?.connectionState
    }

    func testTheExtensionCanLatchAnAccountItMayNotOtherwiseWrite() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        _ = try seedConnected(fixture)

        try fixture.extensionStore.latchAccountNeedsReauthorization(
            accountId: Self.account, at: Date())

        XCTAssertEqual(try state(fixture), AccountRecordRow.needsReauthorizationState)
    }

    /// The lost update. Without the rule in `upsertAccountRecord` this is what ships: the write
    /// lands, the host re-states its row moments later, and the account is silently connected
    /// again while its refresh token is dead.
    func testAHostUpsertFromAStaleSnapshotCannotClearTheLatch() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        let stale = try seedConnected(fixture)

        try fixture.extensionStore.latchAccountNeedsReauthorization(
            accountId: Self.account, at: Date())
        // The host, still holding the row it read before the latch existed.
        try fixture.hostStore.upsertAccountRecord(stale)

        XCTAssertEqual(
            try state(fixture), AccountRecordRow.needsReauthorizationState,
            "a routine re-statement of the record silently un-latched a dead account"
        )
    }

    /// And the host is not locked out: an actual reauthorization clears it, because that is the
    /// one event that makes the latch stale.
    func testAnExplicitClearIsTheWayOut() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        _ = try seedConnected(fixture)

        try fixture.extensionStore.latchAccountNeedsReauthorization(
            accountId: Self.account, at: Date())
        try fixture.hostStore.clearNeedsReauthorization(accountId: Self.account)

        XCTAssertEqual(try state(fixture), AccountRecordRow.connectedState)
    }

    /// A repeated latch keeps the first time the connection actually ended. Sliding it forward on
    /// every failed refresh would make "disconnected since" mean "last tried", which is a different
    /// and less useful fact to show someone.
    func testARepeatedLatchKeepsTheFirstEndedAt() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }
        _ = try seedConnected(fixture)

        let first = Date(timeIntervalSince1970: 1_000_000)
        try fixture.extensionStore.latchAccountNeedsReauthorization(
            accountId: Self.account, at: first)
        try fixture.extensionStore.latchAccountNeedsReauthorization(
            accountId: Self.account, at: first.addingTimeInterval(3_600))

        let stored = try XCTUnwrap(
            try fixture.hostStore.accountRecordPage(after: nil, limit: 10)
                .first { $0.accountId == Self.account }?.connectionEndedAt
        )
        XCTAssertEqual(stored.timeIntervalSince1970, first.timeIntervalSince1970, accuracy: 1)
    }
}
