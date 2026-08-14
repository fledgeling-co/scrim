import XCTest

@testable import AppCore

/// A1–A4 — the authorization request itself.
final class AuthorizationURLTests: XCTestCase {
    private let config = TestSupport.config()

    /// A1 — every builder entry point carries `code_challenge_method=S256`. The registry is
    /// enumerated rather than a single call being spot-checked, so a second code path added
    /// later still has to satisfy this.
    func testEveryEntryPointSendsS256() throws {
        XCTAssertFalse(AuthorizationURLBuilder.allEntryPoints.isEmpty)
        for entryPoint in AuthorizationURLBuilder.allEntryPoints {
            let url = try entryPoint.build(config)
            let items = try XCTUnwrap(
                URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            )
            XCTAssertEqual(
                items.first { $0.name == "code_challenge_method" }?.value,
                "S256",
                "entry point \(entryPoint.name) did not send S256"
            )
            XCTAssertNotNil(items.first { $0.name == "code_challenge" }?.value)
            XCTAssertEqual(items.first { $0.name == "response_type" }?.value, "code")
            XCTAssertEqual(items.first { $0.name == "access_type" }?.value, "offline")
            XCTAssertEqual(items.first { $0.name == "client_id" }?.value, config.clientID)
            XCTAssertEqual(
                items.first { $0.name == "scope" }?.value,
                config.scopeParameter
            )
            XCTAssertNotNil(items.first { $0.name == "state" }?.value)
        }
    }

    /// A1, second way — a source guard. `code_challenge_method` defaults to `plain` when
    /// omitted and nothing errors, so a second place that assembles an authorization URL is
    /// the actual hazard. Nothing outside the builder may name the authorization host.
    func testNoSecondAuthorizationURLCodePath() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Auth
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Sources/AppCore", isDirectory: true)
        let allowed: Set<String> = ["OAuthClientConfig.swift", "AuthorizationURLBuilder.swift"]

        let enumerator = try XCTUnwrap(
            FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        )
        var scanned = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            scanned += 1
            guard !allowed.contains(url.lastPathComponent) else { continue }
            let contents = try String(contentsOf: url, encoding: .utf8)
            XCTAssertFalse(
                contents.contains("accounts.google.com"),
                "\(url.lastPathComponent) names the authorization host — the URL has one builder"
            )
            XCTAssertFalse(
                contents.contains("\"code_challenge"),
                "\(url.lastPathComponent) assembles PKCE parameters outside AuthorizationURLBuilder"
            )
        }
        XCTAssertGreaterThan(scanned, 5, "the source scan found almost nothing — check the path")
    }

    /// A3 — the RFC 7636 §4.2 worked example.
    func testChallengeMatchesTheRFCVector() {
        let verifier = PKCEVerifier("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        XCTAssertEqual(
            PKCE.challenge(for: verifier),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
    }

    /// A4 — the redirect is the literal loopback address, on an OS-assigned port, and no
    /// produced URL mentions `localhost`.
    func testRedirectIsLoopbackAndNeverLocalhost() throws {
        let pattern = try NSRegularExpression(pattern: #"^http://127\.0\.0\.1:\d+/"#)
        for port: UInt16 in [1024, 49_152, 65_535] {
            let redirect = AuthorizationURLBuilder.redirectURI(port: port).absoluteString
            let range = NSRange(redirect.startIndex..., in: redirect)
            XCTAssertNotNil(
                pattern.firstMatch(in: redirect, range: range),
                "\(redirect) is not a loopback redirect"
            )
        }
        for entryPoint in AuthorizationURLBuilder.allEntryPoints {
            let url = try entryPoint.build(config).absoluteString
            XCTAssertFalse(url.contains("localhost"), "\(entryPoint.name) produced \(url)")
            XCTAssertTrue(url.contains("127.0.0.1"))
        }
    }

    /// R9 — a secret never travels in a query string. The authorization URL legitimately
    /// carries the challenge (which is a hash), but never the verifier.
    func testAuthorizationURLNeverCarriesTheVerifier() throws {
        let attempt = AuthorizationAttempt(config: config, port: 51_000)
        let url = try attempt.authorizationURL().absoluteString
        XCTAssertFalse(url.contains(attempt.verifier.rawValue))
    }
}

/// A2 — verifier shape and uniqueness.
final class PKCEVerifierTests: XCTestCase {
    func testVerifiersAreUnreservedInRangeAndUnique() {
        let allowed = CharacterSet(charactersIn: String(PKCE.unreservedCharacters))
        var seen = Set<String>()
        for _ in 0..<1_000 {
            let verifier = PKCE.makeVerifier().rawValue
            XCTAssertGreaterThanOrEqual(verifier.count, 43)
            XCTAssertLessThanOrEqual(verifier.count, 128)
            XCTAssertTrue(
                verifier.unicodeScalars.allSatisfy(allowed.contains),
                "verifier contained a reserved character: \(verifier)"
            )
            XCTAssertTrue(seen.insert(verifier).inserted, "duplicate verifier: \(verifier)")
        }
        XCTAssertEqual(seen.count, 1_000)
    }

    func testRequestedLengthIsClampedToTheLegalRange() {
        XCTAssertEqual(PKCE.makeVerifier(length: 1).rawValue.count, 43)
        XCTAssertEqual(PKCE.makeVerifier(length: 10_000).rawValue.count, 128)
        XCTAssertEqual(PKCE.makeVerifier(length: 64).rawValue.count, 64)
    }
}
