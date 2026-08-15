import Foundation
import XCTest

@testable import AppCore

/// The 7-day refresh token is a product fact, not a footnote, so it is pinned by a test.
///
/// Scrim requests the restricted `auth/drive` scope and runs against an unverified project, which
/// Google explicitly permits for personal and testing use. The cost is that a Testing-status project
/// is issued a refresh token expiring in 7 days — the exemption covers only apps whose scopes are a
/// subset of name, email and profile, which `auth/drive` is not. So a sign-in lasts about a week and
/// then the account latches `needsReauthorization` by design.
final class VerificationStateTests: XCTestCase {
    /// The default is the safe direction. A build with no key set must not claim verification it
    /// does not have and promise a sign-in that outlives the token.
    func testAnUnmarkedBuildIsTreatedAsUnverified() {
        XCTAssertEqual(VerificationState.current(bundle: nil), .unverified)
        XCTAssertEqual(VerificationState.current(bundle: [:]), .unverified)
        XCTAssertEqual(
            VerificationState.current(bundle: ["ScrimOAuthVerificationState": "nonsense"]),
            .unverified,
            "an unrecognised value must not read as verified"
        )
    }

    func testAVerifiedBuildIsRead() {
        XCTAssertEqual(
            VerificationState.current(bundle: ["ScrimOAuthVerificationState": "verified"]),
            .verified
        )
    }

    /// The number itself, because it is the whole reason this type exists and a wrong one would
    /// make a surface promise the wrong thing.
    func testTheUnverifiedLifetimeIsSevenDays() {
        XCTAssertEqual(VerificationState.unverified.refreshTokenLifetime, .seconds(604_800))
        XCTAssertTrue(VerificationState.unverified.expectsPeriodicReauthorization)
    }

    /// Verification removes the bound rather than lengthening it: a verified project's refresh token
    /// lasts until it is revoked or goes unused, so there is no duration to state.
    func testVerificationRemovesTheBoundEntirely() {
        XCTAssertNil(VerificationState.verified.refreshTokenLifetime)
        XCTAssertFalse(VerificationState.verified.expectsPeriodicReauthorization)
    }
}
