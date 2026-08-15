import XCTest

@testable import AppCore

/// A8–A11 — refresh, classification, backoff and single-flight.
final class TokenProviderTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDownWithError() throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories = []
    }

    private struct Harness {
        let provider: TokenProvider
        let http: StubHTTPClient
        let credentials: InMemoryCredentialStore
        let records: InMemoryAccountRecordStore
        let clock: FixedClock
        let sleeper: RecordingSleeper
        let jitter: RecordingJitter
        let broadcast: RecordingAuthStateBroadcast
        let log: CapturingLogSink
    }

    private func makeHarness(
        outcomes: [StubHTTPClient.Outcome],
        credential: StoredCredential?,
        record: AccountRecord? = AccountRecord(
            accountID: TokenFixtures.accountID,
            email: TokenFixtures.email,
            domainIdentifier: TokenFixtures.domainIdentifier
        ),
        maxRefreshAttempts: Int = 8
    ) throws -> Harness {
        let (lock, directory) = try TestSupport.temporaryLock()
        temporaryDirectories.append(directory)

        let clock = FixedClock()
        let http = StubHTTPClient(outcomes)
        let credentials = InMemoryCredentialStore(seed: credential.map { [$0] } ?? [])
        let records = InMemoryAccountRecordStore(seed: record.map { [$0] } ?? [])
        let sleeper = RecordingSleeper()
        let jitter = RecordingJitter()
        let broadcast = RecordingAuthStateBroadcast()
        let sink = CapturingLogSink()
        let config = TestSupport.config(maxRefreshAttempts: maxRefreshAttempts)

        return Harness(
            provider: TokenProvider(
                config: config,
                credentials: credentials,
                records: records,
                endpoint: TokenEndpointClient(config: config, http: http),
                refreshLock: lock,
                clock: clock,
                sleeper: sleeper,
                jitter: jitter,
                broadcast: broadcast,
                log: AuthLog(sink: sink)
            ),
            http: http,
            credentials: credentials,
            records: records,
            clock: clock,
            sleeper: sleeper,
            jitter: jitter,
            broadcast: broadcast,
            log: sink
        )
    }

    // MARK: - A8

    /// A8 — the 300 s skew. 299 s from expiry refreshes; 301 s reuses the cached token and
    /// issues nothing.
    func testTokenExpiringInsideTheSkewIsRefreshed() async throws {
        let clock = FixedClock()
        let harness = try makeHarness(
            outcomes: [
                .response(
                    status: 200,
                    body: TokenFixtures.tokenResponseBody(
                        accessToken: TokenFixtures.secondAccessTokenValue,
                        refreshToken: nil
                    )
                )
            ],
            credential: TestSupport.credential(expiresIn: 299, now: clock.now())
        )
        let token = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
        XCTAssertEqual(token.rawValue, TokenFixtures.secondAccessTokenValue)
        XCTAssertEqual(harness.http.requestCount, 1)
    }

    /// SCR-0012 R6 — a caller holding a token the server has just rejected can say so, and gets a
    /// different one. Before `forcingRefresh` was honoured, the parameter existed and was dropped,
    /// so a thumbnail that 401d retried with the token that had just failed and kept failing until
    /// it expired naturally. The credential here is deliberately *well inside* the skew, so nothing
    /// about time would trigger a refresh: only the caller's assertion does.
    func testAForcedRefreshReplacesATokenThatIsStillValidByTheClock() async throws {
        let clock = FixedClock()
        let harness = try makeHarness(
            outcomes: [
                .response(
                    status: 200,
                    body: TokenFixtures.tokenResponseBody(
                        accessToken: TokenFixtures.secondAccessTokenValue,
                        refreshToken: nil
                    )
                )
            ],
            credential: TestSupport.credential(expiresIn: 3_600, now: clock.now())
        )

        // The control first: without the flag this token is reused and nothing is requested. Both
        // halves matter, because a forced refresh that always refreshed would pass the assertion
        // below while making every ordinary call an extra network round trip.
        let cached = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
        XCTAssertEqual(cached.rawValue, TokenFixtures.accessTokenValue)
        XCTAssertEqual(harness.http.requestCount, 0)

        let forced = try await harness.provider.validAccessToken(
            for: TokenFixtures.accountID,
            forcingRefresh: true
        )
        XCTAssertEqual(forced.rawValue, TokenFixtures.secondAccessTokenValue)
        XCTAssertEqual(harness.http.requestCount, 1)

        // And the replacement is durable, not just returned: the next ordinary call must not hand
        // back the token the caller told us was dead.
        let after = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
        XCTAssertEqual(after.rawValue, TokenFixtures.secondAccessTokenValue)
        XCTAssertEqual(harness.http.requestCount, 1)
    }

    /// R18's single flight survives the flag. Two callers each told their token is dead cost one
    /// network call between them, not two — the post-lock re-read returns the winner's token
    /// because it is not the one either of them was holding. A `forcingRefresh` implemented as
    /// "skip the cache" would issue two refreshes here and pass every other test in this file.
    func testTwoForcedRefreshesForOneAccountCostOneNetworkCall() async throws {
        let clock = FixedClock()
        let harness = try makeHarness(
            outcomes: [
                .response(
                    status: 200,
                    body: TokenFixtures.tokenResponseBody(
                        accessToken: TokenFixtures.secondAccessTokenValue,
                        refreshToken: nil
                    )
                )
            ],
            credential: TestSupport.credential(expiresIn: 3_600, now: clock.now())
        )

        async let first = harness.provider.validAccessToken(
            for: TokenFixtures.accountID, forcingRefresh: true)
        async let second = harness.provider.validAccessToken(
            for: TokenFixtures.accountID, forcingRefresh: true)
        let tokens = try await [first, second]

        XCTAssertEqual(Set(tokens.map(\.rawValue)), [TokenFixtures.secondAccessTokenValue])
        XCTAssertEqual(
            harness.http.requestCount, 1,
            "the second forced caller took the winner's token rather than refreshing again"
        )
    }

    func testTokenOutsideTheSkewIsReusedWithNoRequest() async throws {
        let clock = FixedClock()
        let harness = try makeHarness(
            outcomes: [],
            credential: TestSupport.credential(expiresIn: 301, now: clock.now())
        )
        let token = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
        XCTAssertEqual(token.rawValue, TokenFixtures.accessTokenValue)
        XCTAssertEqual(harness.http.requestCount, 0)
    }

    /// R19 — a refresh response that omits `refresh_token` keeps the stored one.
    func testRefreshPreservesTheRefreshTokenWhenTheResponseOmitsIt() async throws {
        let clock = FixedClock()
        let harness = try makeHarness(
            outcomes: [
                .response(
                    status: 200,
                    body: TokenFixtures.tokenResponseBody(
                        accessToken: TokenFixtures.secondAccessTokenValue,
                        refreshToken: nil
                    )
                )
            ],
            credential: TestSupport.credential(expiresIn: -60, now: clock.now())
        )
        _ = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
        let stored = try XCTUnwrap(harness.credentials.load(account: TokenFixtures.accountID))
        XCTAssertEqual(stored.refreshToken.rawValue, TokenFixtures.refreshTokenValue)
        XCTAssertEqual(stored.accessToken?.rawValue, TokenFixtures.secondAccessTokenValue)
    }

    func testRefreshRotationIsStoredWhenTheResponseCarriesANewRefreshToken() async throws {
        let clock = FixedClock()
        let harness = try makeHarness(
            outcomes: [
                .response(
                    status: 200,
                    body: TokenFixtures.tokenResponseBody(
                        refreshToken: TokenFixtures.secondRefreshTokenValue
                    )
                )
            ],
            credential: TestSupport.credential(expiresIn: -60, now: clock.now())
        )
        _ = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
        let stored = try XCTUnwrap(harness.credentials.load(account: TokenFixtures.accountID))
        XCTAssertEqual(stored.refreshToken.rawValue, TokenFixtures.secondRefreshTokenValue)
    }

    // MARK: - A9

    /// A9 — `invalid_grant` latches `needsReauthorization`, and the next call issues zero
    /// requests. R22 says retries must genuinely stop, not merely be reported.
    func testTerminalFailureLatchesAndStopsAllFurtherRequests() async throws {
        let clock = FixedClock()
        let harness = try makeHarness(
            outcomes: [.response(status: 400, body: TokenFixtures.errorBody("invalid_grant"))],
            credential: TestSupport.credential(expiresIn: -60, now: clock.now())
        )

        do {
            _ = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
            XCTFail("expected a terminal failure")
        } catch let error as AuthError {
            XCTAssertEqual(error, .terminal(.invalidGrant))
        }

        let record = try XCTUnwrap(harness.records.record(for: TokenFixtures.accountID))
        XCTAssertTrue(record.needsReauthorization)
        XCTAssertEqual(record.lastErrorClass, .terminal)
        XCTAssertNotNil(record.connectionEndedAt)
        XCTAssertEqual(harness.broadcast.signals, [.needsReauthorization])

        let after = harness.http.requestCount
        do {
            _ = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
            XCTFail("expected .needsReauthorization")
        } catch let error as AuthError {
            XCTAssertEqual(error, .needsReauthorization)
        }
        XCTAssertEqual(harness.http.requestCount, after, "a latched account still issued a request")
    }

    func testEveryTerminalCodeLatchesAndAnythingElseIsTransient() {
        for terminal in TerminalTokenError.allCases {
            for status in [400, 401] {
                XCTAssertEqual(
                    TokenFailureClassifier.classify(
                        status: status,
                        body: TokenFixtures.errorBody(terminal.rawValue)
                    ),
                    .terminal(terminal)
                )
            }
        }
        // R20 — anything unrecognised is transient, in both directions.
        XCTAssertEqual(
            TokenFailureClassifier.classify(status: 429, body: Data()),
            .transient(.rateLimited)
        )
        XCTAssertEqual(
            TokenFailureClassifier.classify(status: 503, body: Data()),
            .transient(.serverError(503))
        )
        XCTAssertEqual(
            TokenFailureClassifier.classify(status: 400, body: TokenFixtures.errorBody("teapot")),
            .transient(.unrecognised(status: 400, code: "teapot"))
        )
        XCTAssertEqual(
            TokenFailureClassifier.classify(status: 403, body: TokenFixtures.errorBody("invalid_grant")),
            .transient(.unrecognised(status: 403, code: "invalid_grant")),
            "the terminal set is only terminal on 400/401"
        )
        XCTAssertEqual(
            TokenFailureClassifier.classify(transportError: URLError(.timedOut)),
            .transient(.timeout)
        )
        XCTAssertEqual(
            TokenFailureClassifier.classify(transportError: URLError(.notConnectedToInternet)),
            .transient(.network)
        )
    }

    // MARK: - A10

    /// A10 — a 503 then a 200 succeeds, and nothing about the account changes.
    func testTransientFailureRetriesAndLeavesAccountStateAlone() async throws {
        let clock = FixedClock()
        let before = AccountRecord(
            accountID: TokenFixtures.accountID,
            email: TokenFixtures.email,
            domainIdentifier: TokenFixtures.domainIdentifier
        )
        let harness = try makeHarness(
            outcomes: [
                .response(status: 503, body: Data()),
                .response(status: 200, body: TokenFixtures.tokenResponseBody()),
            ],
            credential: TestSupport.credential(expiresIn: -60, now: clock.now()),
            record: before
        )
        let token = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
        XCTAssertEqual(token.rawValue, TokenFixtures.accessTokenValue)
        XCTAssertEqual(harness.http.requestCount, 2)
        XCTAssertEqual(try harness.records.record(for: TokenFixtures.accountID), before)
        XCTAssertEqual(harness.broadcast.signals, [])
        XCTAssertEqual(harness.sleeper.recorded.count, 1)
    }

    /// A10 — with the jitter source injected, attempt *n* samples from `[0, min(64, base×2^n)]`.
    /// The **ceilings** are non-decreasing and saturate at 64 s; each delay falls inside its own
    /// attempt's range. The delays themselves are deliberately not asserted monotone: full
    /// jitter samples from zero every attempt (R21), so a shorter wait after a longer one is
    /// correct behaviour, and a monotone-delay assertion would make R21 unsatisfiable.
    func testBackoffCeilingsAreNonDecreasingAndSaturateAt64() async throws {
        let clock = FixedClock()
        let failures = Array(repeating: StubHTTPClient.Outcome.response(status: 503, body: Data()), count: 8)
        let harness = try makeHarness(
            outcomes: failures + [.response(status: 200, body: TokenFixtures.tokenResponseBody())],
            credential: TestSupport.credential(expiresIn: -60, now: clock.now()),
            maxRefreshAttempts: 9
        )
        _ = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)

        let ranges = harness.jitter.recordedRanges
        let delays = harness.sleeper.recorded
        XCTAssertEqual(ranges.count, 8)
        XCTAssertEqual(delays.count, 8)

        let ceilings = ranges.map(\.upperBound)
        XCTAssertEqual(ceilings, [1, 2, 4, 8, 16, 32, 64, 64])
        XCTAssertEqual(ceilings, ceilings.sorted(), "ceilings must be non-decreasing")
        XCTAssertEqual(ceilings.last, 64, "the ceiling must saturate at the 64 s cap")

        for (index, delay) in delays.enumerated() {
            let range = ranges[index]
            XCTAssertEqual(range.lowerBound, 0, "full jitter samples from zero every attempt")
            XCTAssertTrue(
                range.contains(delay),
                "attempt \(index) delay \(delay) is outside \(range)"
            )
        }
    }

    func testTransientFailureGivesUpAfterTheAttemptLimitWithoutSigningOut() async throws {
        let clock = FixedClock()
        let harness = try makeHarness(
            outcomes: Array(repeating: .response(status: 503, body: Data()), count: 4),
            credential: TestSupport.credential(expiresIn: -60, now: clock.now()),
            maxRefreshAttempts: 3
        )
        do {
            _ = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
            XCTFail("expected a transient failure")
        } catch let error as AuthError {
            XCTAssertEqual(error, .transient(.serverError(503)))
        }
        XCTAssertEqual(harness.http.requestCount, 3)
        let record = try XCTUnwrap(harness.records.record(for: TokenFixtures.accountID))
        XCTAssertFalse(record.needsReauthorization, "a transient failure must never sign an account out")
        XCTAssertEqual(record.connectionState, .connected)
    }

    // MARK: - A11

    /// A11 — two concurrent callers in one process produce exactly one token request, and the
    /// loser gets the winner's token by re-reading the store. `TokenProvider` holds no cache at
    /// all, so there is no shared in-memory result it could have awaited instead.
    func testConcurrentCallersProduceExactlyOneTokenRequest() async throws {
        let clock = FixedClock()
        let harness = try makeHarness(
            outcomes: [
                .response(
                    status: 200,
                    body: TokenFixtures.tokenResponseBody(
                        accessToken: TokenFixtures.secondAccessTokenValue,
                        refreshToken: nil
                    )
                )
            ],
            credential: TestSupport.credential(expiresIn: -60, now: clock.now())
        )

        async let first = harness.provider.validAccessToken(for: TokenFixtures.accountID)
        async let second = harness.provider.validAccessToken(for: TokenFixtures.accountID)
        let tokens = try await [first, second]

        XCTAssertEqual(harness.http.requestCount, 1, "both callers refreshed")
        XCTAssertEqual(tokens.map(\.rawValue), Array(repeating: TokenFixtures.secondAccessTokenValue, count: 2))
    }

    // MARK: - R9

    func testTokenRequestsCarryEverythingInThePostBody() async throws {
        let clock = FixedClock()
        let harness = try makeHarness(
            outcomes: [.response(status: 200, body: TokenFixtures.tokenResponseBody())],
            credential: TestSupport.credential(expiresIn: -60, now: clock.now())
        )
        _ = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)

        let request = try XCTUnwrap(harness.http.recordedRequests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertNil(request.url.query, "a token request must never carry a query string")
        let body = String(data: try XCTUnwrap(request.body), encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("grant_type=refresh_token"))
        XCTAssertTrue(body.contains("refresh_token="))
        // No client secret exists: an installed app cannot keep one (R1).
        XCTAssertFalse(body.contains("client_secret"))
    }

    func testNoStoredCredentialIsItsOwnState() async throws {
        let harness = try makeHarness(outcomes: [], credential: nil, record: nil)
        do {
            _ = try await harness.provider.validAccessToken(for: TokenFixtures.accountID)
            XCTFail("expected .noStoredCredential")
        } catch let error as AuthError {
            XCTAssertEqual(error, .noStoredCredential)
        }
        XCTAssertEqual(harness.http.requestCount, 0)
    }
}
