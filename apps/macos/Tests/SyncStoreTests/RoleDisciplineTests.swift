import Foundation
import XCTest

@testable import SyncStore

/// AC9 — the host role cannot write sync state, asserted three ways.
///
/// Swift has no built-in negative-compilation test and no runtime reflection over a non-`@objc`
/// protocol, so "the host-role protocol declares no write member" is checked against the protocol's
/// own source declaration, and the compile-failure half is delegated to a script.
final class RoleDisciplineTests: StoreTestCase {
    /// Members that mutate sync state. A host-role surface declaring any of these is AC9's failure.
    private static let forbiddenMembers: Set<String> = [
        "upsertItems", "deleteItems", "setLocalState",
        "upsertAnchor", "invalidateAnchor",
        "enqueueTransfer", "claimNextTransfer", "heartbeatTransfer", "recordTransferProgress",
        "finishTransfer", "reclaimExpiredLeases",
        "addPin", "removePin",
        "recordConflict", "resolveConflict",
        "recordError", "clearError",
        "acknowledgeCommand",
    ]

    /// R4a's carve-out, and the *only* one. `purgeDomain` is exempt from the mutating-prefix scan
    /// below because it is the documented host-role exception: after `removeDomain` there is no
    /// extension instance left to delete the domain's rows, so no extension-role write can express
    /// it. Every other name that reads as a mutation still fails the scan, and `purgeDomain` stays
    /// on the forbidden list for `StoreReading`, which has no exception.
    private static let hostRoleExceptions: Set<String> = ["purgeDomain"]

    /// Verbs that read as mutation. Catches a *newly added* write member that nobody thought to
    /// put on the list above — which is the failure mode a hand-maintained denylist has.
    /// `enqueue` is the host's one permitted write: the command queue (R13).
    private static let mutatingPrefixes = [
        "upsert", "insert", "delete", "update", "set", "add", "remove", "record", "claim",
        "finish", "reclaim", "resolve", "clear", "invalidate", "heartbeat", "write", "acknowledge",
        "purge", "apply", "commit", "mutate",
    ]

    // MARK: - AC9(a): the declared surface

    func testHostRoleProtocolDeclaresNoSyncStateWriteMember() throws {
        let members = try Self.declaredMembers(
            ofProtocol: "HostStoring",
            inFile: "apps/macos/Sources/SyncStore/HostStore.swift"
        )
        XCTAssertFalse(members.isEmpty, "the surface scan found nothing — the scan itself is broken")
        XCTAssertEqual(
            members,
            ["enqueue", "purgeDomain"],
            "the host role writes intent, plus R4a's one documented purge exception, and nothing else"
        )

        for member in members where !Self.hostRoleExceptions.contains(member) {
            XCTAssertFalse(
                Self.forbiddenMembers.contains(member),
                "HostStoring declares the sync-state write member '\(member)' (AC9)"
            )
            XCTAssertFalse(
                Self.mutatingPrefixes.contains { member.lowercased().hasPrefix($0) },
                "HostStoring declares '\(member)', which reads as a sync-state mutation (AC9)"
            )
        }

        // The exception is exempt by name, so the scan must still be able to see it as a
        // mutation — otherwise the exemption is hiding nothing and a rename would slip past.
        for exception in Self.hostRoleExceptions {
            XCTAssertTrue(
                Self.mutatingPrefixes.contains { exception.lowercased().hasPrefix($0) },
                "'\(exception)' is exempted from a scan that would not have caught it anyway"
            )
        }
    }

    /// The read surface the host inherits must be read-only too, or the split leaks through it.
    func testSharedReadProtocolDeclaresNoWriteMember() throws {
        let members = try Self.declaredMembers(
            ofProtocol: "StoreReading",
            inFile: "apps/macos/Sources/SyncStore/StoreReading.swift"
        )
        XCTAssertFalse(members.isEmpty)
        for member in members {
            XCTAssertFalse(
                Self.forbiddenMembers.contains(member),
                "StoreReading declares the write member '\(member)' (AC9)"
            )
            XCTAssertFalse(
                Self.mutatingPrefixes.contains { member.lowercased().hasPrefix($0) },
                "StoreReading declares '\(member)', which reads as a mutation (AC9)"
            )
        }
    }

    /// The scan has to be able to see a write member, or its clean result proves nothing. The
    /// extension-role protocol is full of them.
    func testTheSurfaceScanDetectsWriteMembersWhereTheyExist() throws {
        let members = try Self.declaredMembers(
            ofProtocol: "ExtensionStoring",
            inFile: "apps/macos/Sources/SyncStore/ExtensionStore.swift"
        )
        XCTAssertFalse(
            Self.forbiddenMembers.isDisjoint(with: members),
            "the scan failed to see the write members the extension role plainly declares"
        )
    }

    // MARK: - AC9(b): the compile failure

    /// A committed fixture exercising a host-role write is built by a script that expects the
    /// compile to fail. The script fails the check if it compiles, and also if it fails for the
    /// wrong reason.
    func testHostRoleWriteFixtureDoesNotCompile() throws {
        let script = StoreTestSupport.repositoryFile(
            "apps/macos/scripts/check-host-role-negative-compile.sh"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: script.path),
            "AC9's negative-compilation script must be committed"
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, StoreTestSupport.buildProductsDirectory.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(
            decoding: pipe.fileHandleForReading.readDataToEndOfFile(),
            as: UTF8.self
        )
        process.waitUntilExit()

        XCTAssertEqual(
            process.terminationStatus,
            0,
            "the host-role write fixture must not compile (AC9):\n\(output)"
        )
    }

    // MARK: - AC9(c): the runtime backstop and the positive half

    func testHostCanEnqueueACommandAndTheExtensionAcknowledgesIt() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        for name in CommandName.allCases {
            _ = try fixture.hostStore.enqueue(Command(domainId: TestData.domain, name: name))
        }
        // R13 named four explicitly. `pauseDomain` was one of them and has since been removed from
        // the vocabulary — SCR-0008's review moved pause and resume onto `disconnect`/`reconnect`,
        // which are host to system and need no running extension, so no feature could ever enqueue
        // it. The other three still have to be enqueueable by the host.
        for required in [CommandName.pinRoot, .unpinRoot, .retryTransfer] {
            XCTAssertTrue(CommandName.allCases.contains(required))
        }

        let pending = try fixture.extensionStore.commandPage(
            domainId: TestData.domain,
            states: [.pending],
            after: nil,
            limit: 100
        )
        XCTAssertEqual(pending.count, CommandName.allCases.count)

        let first = try XCTUnwrap(pending.first)
        try fixture.extensionStore.acknowledgeCommand(
            id: try XCTUnwrap(first.id),
            state: .acknowledged,
            acknowledgement: "done"
        )

        let acknowledged = try fixture.hostStore.commandPage(
            domainId: TestData.domain,
            states: [.acknowledged],
            after: nil,
            limit: 100
        )
        XCTAssertEqual(acknowledged.map(\.id), [first.id])
        XCTAssertEqual(acknowledged.first?.acknowledgement, "done")
        XCTAssertNotNil(acknowledged.first?.acknowledgedAt)
    }

    /// SCR-0010 R13 — the extension writes the same queue, and the host reads the row back.
    ///
    /// Asserted alongside the host's own enqueue rather than alone, because "a pending row
    /// exists" would pass against a fixture where only the host had written one.
    func testTheExtensionCanEnqueueACommandTheHostCanRead() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        _ = try fixture.hostStore.enqueue(
            Command(domainId: TestData.domain, name: .pinRoot, payload: #"{"by":"host"}"#)
        )
        let written = try fixture.extensionStore.enqueue(
            Command(domainId: TestData.domain, name: .retryTransfer, payload: #"{"by":"extension"}"#)
        )
        XCTAssertEqual(written.state, .pending, "an enqueued row starts pending whoever wrote it")

        let pending = try fixture.hostStore.commandPage(
            domainId: TestData.domain,
            states: [.pending],
            after: nil,
            limit: 10
        )
        XCTAssertEqual(pending.map(\.name), [.pinRoot, .retryTransfer])
        XCTAssertEqual(
            pending.first(where: { $0.name == .retryTransfer })?.payload,
            #"{"by":"extension"}"#
        )
    }

    /// A command enqueued while no extension is running is executed when one next runs — commands
    /// are records of intent, not RPC (R13).
    func testCommandsSurviveWithNoExtensionRunning() throws {
        do {
            let hostOnly = try HostStore.open(
                locator: DirectoryAppGroupLocator(directory: directory)
            )
            _ = try hostOnly.enqueue(Command(domainId: TestData.domain, name: .pinRoot))
            hostOnly.close()
        }

        let fixture = try makeFixture()
        defer { fixture.close() }
        let pending = try fixture.extensionStore.commandPage(
            domainId: TestData.domain,
            states: [.pending],
            after: nil,
            limit: 10
        )
        XCTAssertEqual(pending.map(\.name), [.pinRoot])
    }

    /// The runtime backstop: a sync-state mutation attempted through the shared coordinator with a
    /// host role is rejected. The type system stops this on `HostStore`; this covers a caller that
    /// reached the coordinator directly.
    func testCoordinatorRejectsSyncStateWritesFromTheHostRole() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        XCTAssertEqual(fixture.hostStore.store.role, .host)
        XCTAssertThrowsError(
            try fixture.hostStore.store.writeSyncState("upsertItems") { db in
                try TestData.item(fileId: "smuggled").insert(db)
            }
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .roleNotPermitted(role: .host, operation: "upsertItems")
            )
        }
        XCTAssertNil(try fixture.hostStore.item(domainId: TestData.domain, fileId: "smuggled"), "the write must not land")

        // And the extension role is permitted, so the guard is a role check rather than a block.
        XCTAssertNoThrow(
            try fixture.extensionStore.store.writeSyncState("upsertItems") { db in
                try TestData.item(fileId: "permitted").insert(db)
            }
        )
        XCTAssertNotNil(try fixture.hostStore.item(domainId: TestData.domain, fileId: "permitted"))
    }

    // MARK: - Source scan

    /// Member names declared directly in a protocol body. Reads the committed source rather than
    /// reflecting, because Swift offers no runtime view of a native protocol's requirements.
    private static func declaredMembers(
        ofProtocol name: String,
        inFile relativePath: String
    ) throws -> Set<String> {
        let url = StoreTestSupport.repositoryFile(relativePath)
        let source = try String(contentsOf: url, encoding: .utf8)

        guard let declarationRange = source.range(of: "public protocol \(name)") else {
            throw ScanFailure.protocolNotFound(name: name, file: relativePath)
        }
        guard let bodyStart = source.range(of: "{", range: declarationRange.upperBound..<source.endIndex)
        else {
            throw ScanFailure.protocolNotFound(name: name, file: relativePath)
        }

        var depth = 0
        var body = ""
        var index = bodyStart.lowerBound
        while index < source.endIndex {
            let character = source[index]
            if character == "{" { depth += 1 }
            if character == "}" {
                depth -= 1
                if depth == 0 { break }
            }
            if depth >= 1 { body.append(character) }
            index = source.index(after: index)
        }
        guard depth == 0 else { throw ScanFailure.unbalancedBody(name: name) }

        var members: Set<String> = []
        let pattern = try NSRegularExpression(pattern: #"\b(?:func|var)\s+([A-Za-z_][A-Za-z0-9_]*)"#)
        let range = NSRange(body.startIndex..., in: body)
        for match in pattern.matches(in: body, range: range) {
            guard let captured = Range(match.range(at: 1), in: body) else { continue }
            members.insert(String(body[captured]))
        }
        return members
    }

    private enum ScanFailure: Error, CustomStringConvertible {
        case protocolNotFound(name: String, file: String)
        case unbalancedBody(name: String)

        var description: String {
            switch self {
            case let .protocolNotFound(name, file):
                return "protocol \(name) not found in \(file) — the AC9 surface scan is looking at the wrong file"
            case let .unbalancedBody(name):
                return "could not parse the body of protocol \(name)"
            }
        }
    }
}
