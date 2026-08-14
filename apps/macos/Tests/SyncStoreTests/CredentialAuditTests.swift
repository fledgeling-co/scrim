import Foundation
import GRDB
import XCTest

@testable import SyncStore

/// AC6 — no credential material lands in the store (R16), checked two ways.
///
/// The end-to-end variant (authenticate for real, scan for the live refresh token) is SCR-0002's
/// acceptance, not this feature's: OAuth is out of scope here.
final class CredentialAuditTests: StoreTestCase {
    private let sentinel = "SCRIM-SENTINEL-8f4c1e0a-DO-NOT-LEAK"
    /// Never written anywhere. Its absence is what tells a positive result from a scan that
    /// matches everything.
    private let unwrittenSentinel = "SCRIM-NEVER-WRITTEN-6b21d7c3"

    /// AC6(a): drive a distinctive sentinel through every public write API, checkpoint, close, and
    /// byte-scan the database, its `-wal` and its `-shm`. The scan must **find** it — that is what
    /// proves the scan detects what it is looking for — and a value never written must be absent.
    /// A column-by-column sweep then establishes that it landed only where it was written.
    func testSentinelLandsOnlyInTheColumnsItWasWrittenTo() throws {
        var expectedLocations: Set<String> = []

        do {
            let fixture = try makeFixture()

            // Every public write API on the extension role.
            try fixture.extensionStore.upsertItems([
                TestData.item(fileId: "sentinel-item", name: sentinel)
            ])
            expectedLocations.insert("items.name")

            try fixture.extensionStore.setLocalState(
                domainId: TestData.domain,
                fileId: "sentinel-item",
                isMaterialized: true,
                localBytes: 42
            )
            try fixture.extensionStore.upsertAnchor(
                SyncAnchor(domainId: TestData.domain, scope: "root", anchorCursor: "cursor-1")
            )
            try fixture.extensionStore.invalidateAnchor(domainId: TestData.domain, scope: "root")

            let transfer = try fixture.extensionStore.enqueueTransfer(
                TestData.transfer(fileId: "sentinel-item")
            )
            let transferId = try XCTUnwrap(transfer.id)
            _ = try fixture.extensionStore.claimNextTransfer(
                domainId: TestData.domain,
                owner: "owner-1"
            )
            try fixture.extensionStore.recordTransferProgress(
                id: transferId,
                owner: "owner-1",
                bytesTransferred: 1,
                // A session URI is one of the four carriers AC6 names.
                sessionUri: "https://upload.example/\(sentinel)",
                sessionUriExpiresAt: Date()
            )
            expectedLocations.insert("transfers.session_uri")
            try fixture.extensionStore.heartbeatTransfer(id: transferId, owner: "owner-1")
            try fixture.extensionStore.finishTransfer(id: transferId, state: .completed)
            _ = try fixture.extensionStore.reclaimExpiredLeases(leaseTimeout: 60)

            try fixture.extensionStore.addPin(
                Pin(
                    fileId: "sentinel-item",
                    domainId: TestData.domain,
                    accountId: TestData.account
                ),
                members: ["sentinel-item"]
            )

            let conflict = try fixture.extensionStore.recordConflict(
                Conflict(
                    domainId: TestData.domain,
                    localFileId: "sentinel-item",
                    localDisplayName: "local.bin",
                    remoteFileId: "sentinel-item",
                    remoteDisplayName: "remote.bin"
                )
            )
            try fixture.extensionStore.resolveConflict(
                id: try XCTUnwrap(conflict.id),
                resolution: .bothPresented
            )

            let error = try fixture.extensionStore.recordError(
                domainId: TestData.domain,
                errorClass: .transferFailed,
                fileId: "sentinel-item",
                message: sentinel
            )
            expectedLocations.insert("errors.message")
            XCTAssertNotNil(error.id)

            // The host role's one write API.
            let command = try fixture.hostStore.enqueue(
                Command(
                    domainId: TestData.domain,
                    name: .retryTransfer,
                    payload: "{\"note\":\"\(sentinel)\"}"
                )
            )
            expectedLocations.insert("commands.payload")
            try fixture.extensionStore.acknowledgeCommand(
                id: try XCTUnwrap(command.id),
                state: .acknowledged,
                acknowledgement: "ok"
            )

            // Column sweep before closing: the sentinel must appear only where it was written.
            let found = try fixture.extensionStore.store.read { db in
                try Self.columnsContaining(sentinel, in: db)
            }
            XCTAssertEqual(
                Set(found),
                expectedLocations,
                "the sentinel must appear only in the columns it was written to (AC6a)"
            )

            try fixture.extensionStore.store.checkpointNow()
            fixture.close()
        }

        // Byte scan of the three files.
        var scannedAny = false
        var foundInAnyFile = false
        for url in [
            StoreLayout.databaseURL(in: directory),
            StoreLayout.walURL(in: directory),
            StoreLayout.shmURL(in: directory),
        ] {
            guard let data = FileManager.default.contents(atPath: url.path) else { continue }
            scannedAny = true
            if Self.contains(sentinel, in: data) { foundInAnyFile = true }
            XCTAssertFalse(
                Self.contains(unwrittenSentinel, in: data),
                "a value never written must not be found in \(url.lastPathComponent)"
            )
        }

        XCTAssertTrue(scannedAny, "there was nothing to scan — the scan itself is broken")
        XCTAssertTrue(
            foundInAnyFile,
            """
            the byte scan did not find a sentinel that was demonstrably written. The scan cannot \
            establish the absence of anything until it can establish the presence of this (AC6a).
            """
        )
    }

    /// AC6(b): no column, table or index name in the head schema matches the stated denylist, and
    /// no column is declared to hold credential material.
    func testHeadSchemaDeclaresNoCredentialStorage() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        let findings = try fixture.extensionStore.store.read { db in
            try SchemaAudit.credentialNameFindings(db)
        }
        XCTAssertEqual(
            findings,
            [],
            "schema names must not read as credential storage (AC6b): \(findings)"
        )

        // The denylist has to be able to fire, or its empty result means nothing. A scratch
        // database with names that *should* trip it is the positive control.
        XCTAssertTrue(SchemaAudit.credentialVocabulary.contains("token"))
        let scratch = try DatabaseQueue()
        let syntheticFindings = try scratch.write { db -> [SchemaAudit.Finding] in
            try db.execute(sql: "CREATE TABLE refresh_tokens (client_secret TEXT)")
            return try SchemaAudit.credentialNameFindings(db)
        }
        XCTAssertTrue(
            syntheticFindings.contains { $0.kind == "table" && $0.matchedTerm == "refresh" },
            "the denylist must actually match a denied table name: \(syntheticFindings)"
        )
        XCTAssertTrue(
            syntheticFindings.contains { $0.kind == "column" && $0.matchedTerm == "secret" },
            "the denylist must actually match a denied column name: \(syntheticFindings)"
        )
    }

    // MARK: - Helpers

    private static func columnsContaining(_ needle: String, in db: Database) throws -> [String] {
        var hits: [String] = []
        for table in try SchemaAudit.applicationTables(db) {
            for column in try db.columns(in: table) {
                let count =
                    try Int.fetchOne(
                        db,
                        sql: """
                            SELECT COUNT(*) FROM "\(table)"
                            WHERE CAST("\(column.name)" AS TEXT) LIKE ?
                            """,
                        arguments: ["%\(needle)%"]
                    ) ?? 0
                if count > 0 { hits.append("\(table).\(column.name)") }
            }
        }
        return hits
    }

    private static func contains(_ needle: String, in data: Data) -> Bool {
        data.range(of: Data(needle.utf8)) != nil
    }
}
