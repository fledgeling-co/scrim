import XCTest

@testable import AppCore

/// A13 — a full sign-in, refresh and failure sequence driven through a capturing logger
/// contains no fixture secret (spec R30, R31, CP §4 A09).
final class SecrecyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("scrim-secrecy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testNoSecretReachesALogSinkAcrossTheWholeSequence() async throws {
        let sink = CapturingLogSink()
        let log = AuthLog(sink: sink)
        let config = TestSupport.config()
        let credentials = InMemoryCredentialStore()
        let records = InMemoryAccountRecordStore()
        let flow = ScriptedAuthorizationFlow()
        let clock = FixedClock()

        // Sign in.
        let signInHTTP = StubHTTPClient([
            .response(status: 200, body: TokenFixtures.tokenResponseBody())
        ])
        let coordinator = AuthCoordinator(
            configuration: .success(config),
            credentials: credentials,
            records: records,
            http: signInHTTP,
            loopback: flow,
            browser: flow,
            clock: clock,
            log: log
        )
        _ = try await coordinator.signIn()

        // Refresh, then a terminal failure.
        let refreshHTTP = StubHTTPClient([
            .response(
                status: 200,
                body: TokenFixtures.tokenResponseBody(
                    accessToken: TokenFixtures.secondAccessTokenValue,
                    refreshToken: TokenFixtures.secondRefreshTokenValue
                )
            ),
            .response(status: 400, body: TokenFixtures.errorBody("invalid_grant")),
        ])
        let provider = TokenProvider(
            config: config,
            credentials: credentials,
            records: records,
            endpoint: TokenEndpointClient(config: config, http: refreshHTTP),
            refreshLock: FileRefreshLock(containerURL: directory),
            clock: clock,
            sleeper: RecordingSleeper(),
            jitter: RecordingJitter(),
            log: log
        )
        clock.advance(by: 3600)
        _ = try await provider.validAccessToken(for: TokenFixtures.accountID)
        clock.advance(by: 3600)
        _ = try? await provider.validAccessToken(for: TokenFixtures.accountID)

        // Prove the boundary actually scrubs, rather than the sequence merely never having
        // interpolated anything. R30 puts redaction at the logging boundary precisely so a
        // careless call site cannot leak.
        let stored = try XCTUnwrap(credentials.load(account: TokenFixtures.accountID))
        log.info("careless: \(stored.refreshToken.rawValue) \(TokenFixtures.codeValue)")

        let transcript = sink.joined
        XCTAssertFalse(transcript.isEmpty, "nothing was logged — the assertion would be vacuous")
        for secret in [
            TokenFixtures.refreshTokenValue,
            TokenFixtures.secondRefreshTokenValue,
            TokenFixtures.accessTokenValue,
            TokenFixtures.secondAccessTokenValue,
            TokenFixtures.codeValue,
        ] {
            XCTAssertEqual(
                transcript.components(separatedBy: secret).count - 1,
                0,
                "the log transcript contains \(secret)"
            )
        }
    }

    /// R31 — no synthesised or interpolated rendering of a secret-bearing type exposes a token.
    func testSecretBearingTypesRedactTheirDescriptions() {
        let refresh = RefreshToken("fixture-secret-refresh-value")
        let access = AccessToken("fixture-secret-access-value")
        let code = AuthorizationCode("fixture-secret-code-value")
        let verifier = PKCEVerifier("fixture-secret-verifier-value")

        for rendering in [
            "\(refresh)", "\(access)", "\(code)", "\(verifier)",
            String(describing: refresh), String(reflecting: access),
            "\(String(describing: TestSupport.credential(expiresIn: 60, now: Date())))",
        ] {
            XCTAssertTrue(rendering.contains("redacted"), rendering)
            XCTAssertFalse(rendering.contains("fixture-secret"), rendering)
        }

        let response = TokenResponse(
            accessToken: access,
            refreshToken: refresh,
            expiresIn: 3600,
            idToken: TokenFixtures.idToken,
            scope: nil
        )
        XCTAssertFalse("\(response)".contains("fixture-secret"))
        XCTAssertFalse("\(response)".contains(TokenFixtures.idToken))
    }

    /// R16 — the shared record store carries no token material. It is not the Keychain and has
    /// neither its access control nor its accessibility class.
    func testAccountRecordSerialisesNoTokenMaterial() throws {
        let record = AccountRecord(
            accountID: TokenFixtures.accountID,
            email: TokenFixtures.email,
            domainIdentifier: TokenFixtures.domainIdentifier,
            connectionState: .needsReauthorization,
            lastErrorClass: .terminal,
            connectionEndedAt: Date()
        )
        let json = String(data: try JSONEncoder().encode(record), encoding: .utf8) ?? ""
        for secret in [
            TokenFixtures.refreshTokenValue,
            TokenFixtures.accessTokenValue,
            TokenFixtures.codeValue,
        ] {
            XCTAssertFalse(json.contains(secret))
        }
        XCTAssertFalse(json.lowercased().contains("token"))
    }

    /// The vault only replaces material long enough to be a credential — blanket replacement
    /// of a short string would corrupt unrelated messages.
    func testShortValuesAreNotTreatedAsSecrets() {
        let vault = SecretVault()
        vault.register("ab")
        XCTAssertEqual(vault.redact("a cab is not a secret"), "a cab is not a secret")
        vault.register("a-long-enough-secret")
        XCTAssertEqual(vault.redact("saw a-long-enough-secret here"), "saw <redacted> here")
    }
}
