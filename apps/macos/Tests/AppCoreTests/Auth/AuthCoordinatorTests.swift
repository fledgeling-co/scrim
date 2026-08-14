import XCTest

@testable import AppCore

/// A12 and the sign-in / repair / sign-out lifecycle (spec R7, R24, R25).
final class AuthCoordinatorTests: XCTestCase {
    private func makeCoordinator(
        http: StubHTTPClient,
        flow: ScriptedAuthorizationFlow,
        credentials: CredentialStore,
        records: AccountRecordStore,
        broadcast: AuthStateBroadcasting = RecordingAuthStateBroadcast(),
        sink: CapturingLogSink = CapturingLogSink()
    ) -> AuthCoordinator {
        AuthCoordinator(
            configuration: .success(TestSupport.config()),
            credentials: credentials,
            records: records,
            http: http,
            loopback: flow,
            browser: flow,
            clock: FixedClock(),
            broadcast: broadcast,
            log: AuthLog(sink: sink)
        )
    }

    /// R7 — sign-in leaves the app for the default browser, and the URL it opens is the one
    /// the builder produced.
    func testSignInOpensTheDefaultBrowserAndStoresTheCredential() async throws {
        let http = StubHTTPClient([.response(status: 200, body: TokenFixtures.tokenResponseBody())])
        let flow = ScriptedAuthorizationFlow()
        let credentials = InMemoryCredentialStore()
        let records = InMemoryAccountRecordStore()
        let broadcast = RecordingAuthStateBroadcast()
        let coordinator = makeCoordinator(
            http: http,
            flow: flow,
            credentials: credentials,
            records: records,
            broadcast: broadcast
        )

        let record = try await coordinator.signIn()

        let opened = try XCTUnwrap(flow.openedURLs.first)
        XCTAssertEqual(opened.host, "accounts.google.com")
        XCTAssertTrue(opened.absoluteString.contains("code_challenge_method=S256"))
        XCTAssertEqual(record.accountID, TokenFixtures.accountID)
        XCTAssertEqual(record.email, TokenFixtures.email)
        XCTAssertEqual(record.connectionState, .connected)

        let stored = try XCTUnwrap(credentials.load(account: TokenFixtures.accountID))
        XCTAssertEqual(stored.refreshToken.rawValue, TokenFixtures.refreshTokenValue)
        XCTAssertEqual(broadcast.signals, [.repaired])

        let exchange = try XCTUnwrap(http.recordedRequests.first)
        let body = String(data: try XCTUnwrap(exchange.body), encoding: .utf8) ?? ""
        XCTAssertNil(exchange.url.query, "the code was exchanged over a query string")
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("code_verifier="))
    }

    /// R24 — a repair replaces the item in place, clears the latch and publishes the cleared
    /// state over the same signal.
    func testRepairClearsNeedsReauthorizationForTheSameAccount() async throws {
        let http = StubHTTPClient([
            .response(
                status: 200,
                body: TokenFixtures.tokenResponseBody(refreshToken: TokenFixtures.secondRefreshTokenValue)
            )
        ])
        let flow = ScriptedAuthorizationFlow()
        let credentials = InMemoryCredentialStore(
            seed: [TestSupport.credential(expiresIn: -60, now: Date())]
        )
        let records = InMemoryAccountRecordStore(
            seed: [
                AccountRecord(
                    accountID: TokenFixtures.accountID,
                    email: TokenFixtures.email,
                    domainIdentifier: TokenFixtures.domainIdentifier,
                    connectionState: .needsReauthorization,
                    lastErrorClass: .terminal,
                    connectionEndedAt: Date(timeIntervalSince1970: 1_759_000_000)
                )
            ]
        )
        let broadcast = RecordingAuthStateBroadcast()
        let coordinator = makeCoordinator(
            http: http,
            flow: flow,
            credentials: credentials,
            records: records,
            broadcast: broadcast
        )

        let record = try await coordinator.repair(account: TokenFixtures.accountID)
        XCTAssertEqual(record.accountID, TokenFixtures.accountID)
        XCTAssertFalse(record.needsReauthorization)
        XCTAssertEqual(record.lastErrorClass, .none)
        XCTAssertNil(record.connectionEndedAt)
        XCTAssertEqual(broadcast.signals, [.repaired])
        XCTAssertEqual(
            try credentials.load(account: TokenFixtures.accountID)?.refreshToken.rawValue,
            TokenFixtures.secondRefreshTokenValue
        )
    }

    /// R24 — a repair that signs in as a different Google account must not overwrite the
    /// credential of the account being repaired.
    func testRepairAsADifferentAccountLeavesTheStoredCredentialAlone() async throws {
        let http = StubHTTPClient([.response(status: 200, body: TokenFixtures.tokenResponseBody())])
        let flow = ScriptedAuthorizationFlow()
        let credentials = InMemoryCredentialStore(
            seed: [
                StoredCredential(
                    accountID: "some-other-account",
                    refreshToken: RefreshToken("untouched-refresh-token"),
                    accessToken: nil,
                    accessTokenExpiry: nil
                )
            ]
        )
        let coordinator = makeCoordinator(
            http: http,
            flow: flow,
            credentials: credentials,
            records: InMemoryAccountRecordStore()
        )

        do {
            _ = try await coordinator.repair(account: "some-other-account")
            XCTFail("expected .accountMismatch")
        } catch let error as AuthError {
            XCTAssertEqual(error, .accountMismatch(expected: "some-other-account"))
        }
        XCTAssertEqual(
            try credentials.load(account: "some-other-account")?.refreshToken.rawValue,
            "untouched-refresh-token"
        )
        XCTAssertNil(try credentials.load(account: TokenFixtures.accountID))
    }

    // MARK: - A12

    /// A12 — sign-out revokes, then deletes the credential, then marks the record signed out.
    ///
    /// The last step is the amendment: R25 as originally written cleared the account record here,
    /// and this feature shipped that way. SCR-0004 clause 16a overrides that half.
    func testSignOutRevokesThenDeletes() async throws {
        let http = StubHTTPClient([.response(status: 200, body: Data())])
        let credentials = InMemoryCredentialStore(
            seed: [TestSupport.credential(expiresIn: 3600, now: Date())]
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
        let broadcast = RecordingAuthStateBroadcast()
        let coordinator = makeCoordinator(
            http: http,
            flow: ScriptedAuthorizationFlow(),
            credentials: credentials,
            records: records,
            broadcast: broadcast
        )

        try await coordinator.signOut(account: TokenFixtures.accountID)

        let revocation = try XCTUnwrap(http.recordedRequests.first)
        XCTAssertEqual(revocation.url, OAuthClientConfig.defaultRevocationEndpoint)
        XCTAssertEqual(revocation.method, "POST")
        XCTAssertNil(revocation.url.query)
        let body = String(data: try XCTUnwrap(revocation.body), encoding: .utf8) ?? ""
        XCTAssertTrue(body.hasPrefix("token="))

        XCTAssertNil(try credentials.load(account: TokenFixtures.accountID))
        // R25 as amended by SCR-0004 clause 16a: credential teardown is unchanged, but the
        // account record **survives**, marked signed out. It used to be deleted here. Deleting
        // it while the domain is registered makes the domain an orphan under SCR-0004 clause 8,
        // and deleting both erases the "signed out · local files kept" row that
        // settings-accounts.html and menubar-accounts.html both draw. Removing an account, which
        // does delete the record, is SCR-0004's removal sequence and not this method.
        let survivor = try XCTUnwrap(records.record(for: TokenFixtures.accountID))
        XCTAssertEqual(survivor.connectionState, .signedOut)
        XCTAssertEqual(
            survivor.domainIdentifier,
            TokenFixtures.domainIdentifier,
            "the identifier must survive, or signing back in creates a second sidebar entry"
        )
        XCTAssertEqual(broadcast.signals, [.signedOut])
    }

    /// A12 — with revocation stubbed to fail, the item is still deleted. A failed revocation
    /// never blocks sign-out; leaving the credential behind would be the worse outcome.
    func testFailedRevocationStillDeletesTheCredential() async throws {
        let http = StubHTTPClient([.failure(URLError(.notConnectedToInternet))])
        let credentials = InMemoryCredentialStore(
            seed: [TestSupport.credential(expiresIn: 3600, now: Date())]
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
        let sink = CapturingLogSink()
        let coordinator = makeCoordinator(
            http: http,
            flow: ScriptedAuthorizationFlow(),
            credentials: credentials,
            records: records,
            sink: sink
        )

        try await coordinator.signOut(account: TokenFixtures.accountID)

        XCTAssertEqual(http.requestCount, 1, "revocation was never attempted")
        XCTAssertNil(try credentials.load(account: TokenFixtures.accountID))
        XCTAssertEqual(
            try records.record(for: TokenFixtures.accountID)?.connectionState,
            .signedOut,
            "R25 as amended (SCR-0004 clause 16a) — the record is marked, not deleted"
        )
        XCTAssertTrue(sink.joined.contains("revocation failed"), "the failure was not recorded")
    }

    /// R2 — sign-out of an unconfigured build still clears local state rather than stranding
    /// a credential nobody can revoke.
    func testSignOutWithoutAConfigStillClearsLocalState() async throws {
        let credentials = InMemoryCredentialStore(
            seed: [TestSupport.credential(expiresIn: 3600, now: Date())]
        )
        let coordinator = AuthCoordinator(
            configuration: .failure(.notConfigured(remedy: ClientID.remedy)),
            credentials: credentials,
            records: InMemoryAccountRecordStore(),
            http: StubHTTPClient(),
            loopback: SilentLoopback(),
            browser: RecordingBrowser(),
            log: AuthLog(sink: CapturingLogSink())
        )
        try await coordinator.signOut(account: TokenFixtures.accountID)
        XCTAssertNil(try credentials.load(account: TokenFixtures.accountID))
    }
}
