import XCTest

@testable import AppCore

/// A5 — a callback whose `state` differs by one character is rejected, and nothing reaches the
/// token endpoint.
final class AuthorizationCallbackTests: XCTestCase {
    func testOneCharacterStateMutationIsRejectedAndNoTokenRequestIsMade() async throws {
        let http = StubHTTPClient([
            .response(status: 200, body: TokenFixtures.tokenResponseBody())
        ])
        let flow = ScriptedAuthorizationFlow(mutateState: { state in
            // One character, in the middle, changed to something else in the same alphabet.
            var characters = Array(state)
            let index = characters.count / 2
            characters[index] = characters[index] == "A" ? "B" : "A"
            return String(characters)
        })
        let coordinator = AuthCoordinator(
            configuration: .success(TestSupport.config()),
            credentials: InMemoryCredentialStore(),
            records: InMemoryAccountRecordStore(),
            http: http,
            loopback: flow,
            browser: flow,
            log: AuthLog(sink: CapturingLogSink())
        )

        do {
            _ = try await coordinator.signIn()
            XCTFail("a mismatched state must not complete sign-in")
        } catch let error as AuthError {
            XCTAssertEqual(error, .stateMismatch)
        }
        XCTAssertEqual(http.requestCount, 0, "the code was exchanged despite a state mismatch")
    }

    func testMatchingStateYieldsTheCode() throws {
        let callback = try AuthorizationCallback.parse(
            queryItems: [
                URLQueryItem(name: "state", value: "abc123"),
                URLQueryItem(name: "code", value: "the-code"),
            ],
            expectedState: "abc123"
        )
        XCTAssertEqual(callback.code.rawValue, "the-code")
    }

    func testStateIsCheckedBeforeAnErrorParameterIsRead() {
        // A redirect carrying `error` but the wrong state is a state mismatch, not a denial —
        // the comparison happens first, so nothing attacker-supplied is interpreted.
        XCTAssertThrowsError(
            try AuthorizationCallback.parse(
                queryItems: [
                    URLQueryItem(name: "state", value: "wrong"),
                    URLQueryItem(name: "error", value: "access_denied"),
                ],
                expectedState: "right"
            )
        ) { error in
            XCTAssertEqual(error as? AuthError, .stateMismatch)
        }
    }

    func testDenialAndMalformedCallbacksAreDistinct() {
        XCTAssertThrowsError(
            try AuthorizationCallback.parse(
                queryItems: [
                    URLQueryItem(name: "state", value: "s"),
                    URLQueryItem(name: "error", value: "access_denied"),
                ],
                expectedState: "s"
            )
        ) { XCTAssertEqual($0 as? AuthError, .authorizationDenied("access_denied")) }

        XCTAssertThrowsError(
            try AuthorizationCallback.parse(
                queryItems: [URLQueryItem(name: "state", value: "s")],
                expectedState: "s"
            )
        ) { XCTAssertEqual($0 as? AuthError, .malformedCallback) }

        XCTAssertThrowsError(
            try AuthorizationCallback.parse(queryItems: [], expectedState: "s")
        ) { XCTAssertEqual($0 as? AuthError, .stateMismatch) }
    }

    /// R8 — no redirect inside the window ends the attempt `.cancelled`.
    func testNoRedirectEndsTheAttemptCancelled() async {
        let http = StubHTTPClient()
        let coordinator = AuthCoordinator(
            configuration: .success(TestSupport.config()),
            credentials: InMemoryCredentialStore(),
            records: InMemoryAccountRecordStore(),
            http: http,
            loopback: SilentLoopback(),
            browser: RecordingBrowser(),
            log: AuthLog(sink: CapturingLogSink())
        )
        do {
            _ = try await coordinator.signIn()
            XCTFail("expected .cancelled")
        } catch let error as AuthError {
            XCTAssertEqual(error, .cancelled)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(http.requestCount, 0)
    }

    /// R2 — an unconfigured build fails sign-in with a named remedy, not a generic failure.
    func testUnconfiguredClientIDFailsWithANamedRemedy() async {
        for raw in ["", "   ", "$(SCRIM_GOOGLE_CLIENT_ID)", "not-a-google-client-id"] {
            guard case .failure(let error) = ClientID.validate(raw) else {
                XCTFail("\(raw) should not validate")
                continue
            }
            guard case .notConfigured(let remedy) = error else {
                XCTFail("\(raw) produced \(error), not .notConfigured")
                continue
            }
            XCTAssertTrue(remedy.contains("SCRIM_GOOGLE_CLIENT_ID"))
        }
        XCTAssertEqual(
            try? ClientID.validate("1234-abc.apps.googleusercontent.com").get(),
            "1234-abc.apps.googleusercontent.com"
        )

        let coordinator = AuthCoordinator(
            configuration: .failure(.notConfigured(remedy: ClientID.remedy)),
            credentials: InMemoryCredentialStore(),
            records: InMemoryAccountRecordStore(),
            http: StubHTTPClient(),
            loopback: SilentLoopback(),
            browser: RecordingBrowser(),
            log: AuthLog(sink: CapturingLogSink())
        )
        do {
            _ = try await coordinator.signIn()
            XCTFail("expected .notConfigured")
        } catch let error as AuthError {
            XCTAssertEqual(error.errorClass, .notConfigured)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }
}
