import Foundation
import XCTest

@testable import AppCore
@testable import SyncStore

/// SCR-0020 R1/R2 — the durable `AccountRecordStore`, at the level the product uses it.
///
/// `AccountRecordDurabilityTests` covers the row and the schema; this covers the mapping and the
/// two-instance round trip of a whole `AccountRecord`, which is the shape `AuthCoordinator`
/// writes and `FileProviderExtension.init(domain:)` reads.
final class StoreAccountRecordsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoreAccountRecordsTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        try super.tearDownWithError()
    }

    private func openHost() throws -> HostStore {
        try HostStore.open(locator: DirectoryAppGroupLocator(directory: directory))
    }

    private func record(
        accountID: String = "acct-1",
        domainState: AccountDomainState = .healthy
    ) -> AccountRecord {
        AccountRecord(
            accountID: accountID,
            email: "luke@rhodes.gg",
            displayName: "Luke Rhodes",
            domainIdentifier: DomainIdentifier(rawValue: "domain-\(accountID)")!,
            connectionState: .needsReauthorization,
            lastErrorClass: .terminal,
            domainState: domainState,
            connectionEndedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    /// AC2 through the product's own type. Every field survives, not just the identifier.
    func testAWholeRecordSurvivesReopeningTheStore() throws {
        let written = record()

        let writerStore = try openHost()
        try StoreAccountRecords(reader: writerStore, writer: writerStore).upsert(written)
        writerStore.close()

        let readerStore = try openHost()
        defer { readerStore.close() }
        let records = StoreAccountRecords(reader: readerStore, writer: readerStore)

        XCTAssertEqual(try records.record(for: "acct-1"), written)
        XCTAssertEqual(try records.allRecords(), [written])
    }

    /// R3's read: the extension knows only its domain, and asks which account owns it.
    func testARecordIsResolvableByItsDomainIdentifier() throws {
        let store = try openHost()
        defer { store.close() }
        let records = StoreAccountRecords(reader: store, writer: store)
        try records.upsert(record())

        XCTAssertEqual(
            try records.record(forDomain: DomainIdentifier(rawValue: "domain-acct-1")!),
            record()
        )
        XCTAssertNil(try records.record(forDomain: DomainIdentifier(rawValue: "not-a-domain")!))
    }

    /// The one case with an associated value, both ways, including the `nil` step SCR-0004 R21c
    /// says is a real state rather than a decode failure.
    func testTheInterruptedRemovalStateRoundTripsWithAndWithoutAStep() throws {
        let store = try openHost()
        defer { store.close() }
        let records = StoreAccountRecords(reader: store, writer: store)

        for (index, state) in [
            AccountDomainState.healthy,
            .unregisterable,
            .removalInterrupted(lastCompletedStep: nil),
            .removalInterrupted(lastCompletedStep: .removeDomain),
        ].enumerated() {
            let written = record(accountID: "acct-\(index)", domainState: state)
            try records.upsert(written)
            XCTAssertEqual(try records.record(for: written.accountID)?.domainState, state)
        }
    }

    /// R2 — the handle the extension is given has no writer, and says so by name rather than by
    /// silently dropping the write.
    func testAReadOnlyHandleRefusesWrites() throws {
        let store = try openHost()
        defer { store.close() }
        let readOnly = StoreAccountRecords(reader: store)

        XCTAssertThrowsError(try readOnly.upsert(record())) { error in
            XCTAssertEqual(error as? AccountRecordStoreError, .notWritableFromThisRole)
        }
        XCTAssertThrowsError(try readOnly.delete(account: "acct-1")) { error in
            XCTAssertEqual(error as? AccountRecordStoreError, .notWritableFromThisRole)
        }
    }

    /// Decoding is strict. A row carrying a state this build does not know is reported, never
    /// read as a neighbour — presenting an account as connected when a newer build recorded that
    /// it is not is the failure this refuses.
    func testAnUnrecognisedStateIsReportedRatherThanReadAsANeighbour() throws {
        let row = AccountRecordRow(
            accountId: "acct-1",
            email: "luke@rhodes.gg",
            domainIdentifier: "domain-acct-1",
            connectionState: "suspendedByGoogle",
            lastErrorClass: "none",
            domainState: "healthy"
        )
        XCTAssertThrowsError(try StoreAccountRecords.record(from: row)) { error in
            XCTAssertEqual(
                error as? AccountRecordStoreError,
                .malformedRow(
                    accountID: "acct-1",
                    column: "connection_state",
                    value: "suspendedByGoogle"
                )
            )
        }
    }

    /// The v9 vocabularies are frozen literals in `Migrations`, and this is what keeps them from
    /// becoming *stale* literals: a fourth `AccountConnectionState` cannot be added without either
    /// a v10 migration or a failing test here. v1 derived its CHECK from a live enum and a v1
    /// database silently already accepted a value v1 never shipped.
    func testTheFrozenVocabulariesAndTheEnumsStillAgree() {
        XCTAssertEqual(
            Migrations.v9ConnectionStates.sorted(),
            AccountConnectionState.allCases.map(\.rawValue).sorted()
        )
        XCTAssertEqual(
            Migrations.v9ErrorClasses.sorted(),
            AuthErrorClass.allCases.map(\.rawValue).sorted()
        )
        // `AccountDomainState` has an associated value and so no `allCases`; its tags are asserted
        // by round-tripping every case through the mapping instead.
        XCTAssertEqual(
            Set(Migrations.v9DomainStateTags),
            Set(
                [
                    AccountDomainState.healthy,
                    .unregisterable,
                    .removalInterrupted(lastCompletedStep: nil),
                ].map { StoreAccountRecords.domainStateColumns($0).tag }
            )
        )
    }
}
