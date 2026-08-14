import XCTest

@testable import AppCore

/// A11b — the R18 lock is a *cross-process* lock, asserted against a real lock file with a
/// second OS process holding it.
///
/// An implementation whose serialisation is in-process only passes A11 and fails this, which
/// is the whole point of R18: the host app and the File Provider extension are two processes,
/// and Google's per-client refresh-token issuance limits make a double refresh a real hazard.
final class RefreshLockCrossProcessTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("scrim-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The `ScrimLockProbe` executable, built alongside the tests, sitting next to the bundle.
    private func probeURL() throws -> URL {
        let bundleDirectory = Bundle(for: RefreshLockCrossProcessTests.self)
            .bundleURL
            .deletingLastPathComponent()
        let candidate = bundleDirectory.appendingPathComponent("ScrimLockProbe")
        guard FileManager.default.isExecutableFile(atPath: candidate.path) else {
            throw XCTSkip(
                "ScrimLockProbe was not found next to the test bundle at \(candidate.path); "
                    + "A11b needs the second OS process and cannot be asserted without it."
            )
        }
        return candidate
    }

    func testAnotherProcessHoldingTheLockBlocksRefreshAndTheStoreSuppliesTheToken() async throws {
        let probe = try probeURL()
        let lock = FileRefreshLock(containerURL: directory)
        let lockFile = lock.lockFileURL(account: TokenFixtures.accountID)
        let readyFile = directory.appendingPathComponent("ready")

        let process = Process()
        process.executableURL = probe
        process.arguments = [lockFile.path, readyFile.path, "1.2"]
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        // Wait until the other process genuinely holds the lock.
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: readyFile.path) {
            guard Date() < deadline else {
                XCTFail("the lock probe never took the lock")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let clock = FixedClock()
        let http = StubHTTPClient([.response(status: 200, body: TokenFixtures.tokenResponseBody())])
        let credentials = InMemoryCredentialStore(
            seed: [TestSupport.credential(expiresIn: -60, now: clock.now())]
        )
        let records = InMemoryAccountRecordStore(
            seed: [
                AccountRecord(
                    accountID: TokenFixtures.accountID,
                    email: TokenFixtures.email,
                    domainIdentifier: TokenFixtures.domainIdentifier
                )
            ]
        )
        let config = TestSupport.config()
        let provider = TokenProvider(
            config: config,
            credentials: credentials,
            records: records,
            endpoint: TokenEndpointClient(config: config, http: http),
            refreshLock: lock,
            clock: clock,
            sleeper: RecordingSleeper(),
            jitter: RecordingJitter(),
            log: AuthLog(sink: CapturingLogSink())
        )

        let started = Date()
        async let token = provider.validAccessToken(for: TokenFixtures.accountID)

        // While the caller is blocked on the lock, the "other process" completes its refresh
        // and writes the result to the shared store. The blocked caller must pick that up by
        // re-reading, not by issuing its own request.
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(http.requestCount, 0, "the caller refreshed while another process held the lock")
        try credentials.save(
            TestSupport.credential(
                expiresIn: 3600,
                now: clock.now(),
                accessToken: TokenFixtures.secondAccessTokenValue
            )
        )

        let resolved = try await token
        XCTAssertGreaterThan(
            Date().timeIntervalSince(started),
            0.5,
            "the caller did not wait for the lock holder"
        )
        XCTAssertEqual(
            resolved.rawValue,
            TokenFixtures.secondAccessTokenValue,
            "the loser must obtain the winner's token by re-reading the store"
        )
        XCTAssertEqual(http.requestCount, 0, "the caller issued its own token request anyway")

        process.waitUntilExit()
    }

    func testTheLockFileLivesInTheInjectedContainerAndIsPerAccount() {
        let lock = FileRefreshLock(containerURL: directory)
        let first = lock.lockFileURL(account: "account-one")
        let second = lock.lockFileURL(account: "account-two")
        XCTAssertEqual(first.deletingLastPathComponent().path, directory.path)
        XCTAssertNotEqual(first, second)
        // The account identifier never appears verbatim in a path on disk.
        XCTAssertFalse(first.lastPathComponent.contains("account-one"))
    }
}
