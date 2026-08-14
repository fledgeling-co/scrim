import Foundation
import XCTest

@testable import SyncStore

/// AC4 — **[ENTITLED] lane. Present and deliberately skipped under `swift test`.**
///
/// AC4 asks for three *signed, sandboxed, App-Group-entitled* processes — one host-role, two
/// extension-role on distinct domains — writing one database in a real App Group container. An SPM
/// test process is none of those things, and the mechanic under test is sandbox-mediated: WAL
/// across sandboxed processes needs write access to the **directory**, not just the file
/// (`claude-local.md` §1.3).
///
/// So a version of this that ran here would pass while proving nothing, which is precisely the
/// failure the spec names as the most likely way this feature ships broken ("The harness proves the
/// wrong thing"). The spec settles it explicitly: *"An [ENTITLED] criterion asserted from an SPM
/// helper is a failed criterion, not a passed one."*
///
/// What exists instead:
/// - the three-process topology is built and runnable — `scripts/run-wal-spike.sh` drives one
///   host-role and two extension-role `SyncStoreSpikeHelper` processes and reports the AC4
///   measurements;
/// - the entitled harness it needs (signed fixture bundles carrying
///   `com.apple.security.application-groups`, which requires a Developer Team ID this repo never
///   commits) is **not** built, so no verdict has been recorded;
/// - `docs/spikes/SCR-0001-wal-spike.md` carries that state, and AC11's verdict is open.
///
/// The unentitled three-process run is still worth having and is exercised by
/// `testThreeProcessTopologyRunsUnentitled` below — labelled for what it is: evidence about SQLite
/// WAL across three ordinary OS processes, and not an answer to the question the spike exists for.
final class ConcurrencyTests: StoreTestCase {
    /// Set `SCRIM_RUN_UNENTITLED_WAL_PROBE=1` to run the multi-second three-process probe. It is
    /// off in the default gate because it takes ~20 s and settles nothing AC4 asks about.
    private var runsUnentitledProbe: Bool {
        ProcessInfo.processInfo.environment["SCRIM_RUN_UNENTITLED_WAL_PROBE"] == "1"
    }

    func testConcurrentEntitledProcessesShareOneWALDatabase() throws {
        throw XCTSkip(
            """
            AC4 is [ENTITLED]: it needs three signed, sandboxed processes carrying \
            com.apple.security.application-groups against a real App Group container. An SPM test \
            process is unsandboxed and unentitled, and the mechanic under test is sandbox-mediated \
            (claude-local.md §1.3), so running this here would pass while proving nothing — the \
            spec calls that a failed criterion, not a passed one. Drive it with \
            scripts/run-wal-spike.sh once the entitled fixture bundles exist (spec Assumption 4); \
            the verdict belongs in docs/spikes/SCR-0001-wal-spike.md (AC11).
            """
        )
    }

    func testHostKilledMidRunLeavesTheDatabaseIntact() throws {
        throw XCTSkip(
            """
            AC4's second half (host-role SIGKILLed at 30 s, integrity_check ok afterwards) is \
            [ENTITLED] for the same reason. The SIGKILL mechanics themselves are covered \
            unentitled by TransferQueueTests.testKilledWriterLeavesAClaimableRowAfterTheLeaseExpires.
            """
        )
    }

    /// Three processes opening one fresh store at the same instant must all survive.
    ///
    /// This is **not** an AC4 result — it is unsandboxed, and the concurrency question AC4 asks is
    /// sandbox-mediated. It is here because the two defects it guards are not sandbox-dependent at
    /// all, and both were live in the code until the three-process run found them:
    ///
    /// 1. `DatabasePool` runs `PRAGMA journal_mode = WAL` at open. That statement takes an
    ///    exclusive lock and bypasses the busy handler, so `busy_timeout` does not cover it and a
    ///    racing open died with `SQLite error 5: database is locked`.
    /// 2. `DatabaseMigrator` decides which migrations to run from a read taken before the write
    ///    transaction that runs them, so two processes both decided to create the schema and the
    ///    loser died with `SQLite error 1: table "items" already exists`.
    ///
    /// Both are exactly the shape of a two-account install starting up, so they get a guard that
    /// runs in the default gate.
    func testThreeProcessesOpeningOneFreshStoreAllSurvive() throws {
        let seconds = 3.0
        let processes = [
            try launch(
                ["write-load", directory.path, TestData.domain, "ext-a", "\(seconds)", "60", "--read"]
            ),
            try launch(
                [
                    "write-load", directory.path, TestData.otherDomain, "ext-b", "\(seconds)", "60",
                    "--read",
                ]
            ),
            try launch(
                ["host-command-load", directory.path, TestData.domain, "\(seconds)", "40"]
            ),
        ]
        for process in processes { process.waitUntilExit() }
        for (index, process) in processes.enumerated() {
            XCTAssertEqual(
                process.terminationStatus,
                0,
                "process \(index) failed while opening or migrating a shared store"
            )
        }

        let integrity = try StoreTestSupport.runHelper(["integrity", directory.path])
        XCTAssertTrue(integrity.output.contains("ok"), integrity.output)

        // All three processes wrote, and every write is there.
        let fixture = try makeFixture()
        defer { fixture.close() }
        XCTAssertGreaterThan(try fixture.hostStore.itemCount(domainId: TestData.domain), 0)
        XCTAssertGreaterThan(try fixture.hostStore.itemCount(domainId: TestData.otherDomain), 0)
        XCTAssertFalse(
            try fixture.hostStore.commandPage(
                domainId: TestData.domain,
                states: [.pending],
                after: nil,
                limit: 10
            ).isEmpty
        )
    }

    /// The three-process topology, run unentitled. Establishes that the harness works and that
    /// SQLite WAL behaves across three ordinary OS processes on this filesystem. It is **not** an
    /// AC4 result and must never be reported as one.
    func testThreeProcessTopologyRunsUnentitled() throws {
        try XCTSkipUnless(
            runsUnentitledProbe,
            "set SCRIM_RUN_UNENTITLED_WAL_PROBE=1 to run the ~20 s unentitled three-process probe"
        )

        let seconds = 10.0
        let extensionA = try launch(
            ["write-load", directory.path, TestData.domain, "ext-a", "\(seconds)", "100", "--read"]
        )
        let extensionB = try launch(
            [
                "write-load", directory.path, TestData.otherDomain, "ext-b", "\(seconds)", "100",
                "--read",
            ]
        )
        let host = try launch(
            ["host-command-load", directory.path, TestData.domain, "\(seconds)", "50"]
        )

        for process in [extensionA, extensionB, host] { process.waitUntilExit() }
        for process in [extensionA, extensionB, host] {
            XCTAssertEqual(process.terminationStatus, 0)
        }

        let integrity = try StoreTestSupport.runHelper(["integrity", directory.path])
        XCTAssertEqual(integrity.status, 0, integrity.output)
        XCTAssertTrue(
            integrity.output.contains("ok"),
            "PRAGMA integrity_check must return ok: \(integrity.output)"
        )
        print("UNENTITLED three-process probe: integrity \(integrity.output.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    private func launch(_ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = StoreTestSupport.spikeHelperURL
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }
}
