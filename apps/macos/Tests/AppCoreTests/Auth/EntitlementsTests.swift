import XCTest

@testable import AppCore

/// R12 — the entitlements the app target must carry. Asserted against the real file, because
/// the failure mode is a signed build that cannot bind its loopback listener or read its own
/// Keychain item, and neither shows up in a `swift test` run of the logic.
///
/// SCR-0004 created the File Provider extension target these files were staged for, and adds the
/// Release/Debug split (`DomainEntitlementsTests`); the assertions here are unchanged.
final class EntitlementsTests: XCTestCase {
    private func signingDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Auth
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Signing", isDirectory: true)
    }

    private func plist(_ name: String) throws -> [String: Any] {
        let url = signingDirectory().appendingPathComponent(name)
        let data = try Data(contentsOf: url)
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try XCTUnwrap(object as? [String: Any], "\(name) is not a plist dictionary")
    }

    func testAppTargetCarriesTheR12Entitlements() throws {
        let entitlements = try plist("App.entitlements")

        XCTAssertEqual(entitlements["com.apple.security.app-sandbox"] as? Bool, true)
        XCTAssertEqual(entitlements["com.apple.security.network.client"] as? Bool, true)
        // What permits the sandboxed loopback listener to bind (R12). Without it, sign-in
        // fails only in a signed build.
        XCTAssertEqual(entitlements["com.apple.security.network.server"] as? Bool, true)

        XCTAssertEqual(
            entitlements["com.apple.security.application-groups"] as? [String],
            [SharedIdentifiers.appGroup]
        )
        XCTAssertEqual(
            entitlements["keychain-access-groups"] as? [String],
            [SharedIdentifiers.keychainAccessGroup]
        )
    }

    /// Assumption 4 — the identifiers are defined once and are the contract any later
    /// access-group process adopts verbatim. The real Team ID stays out of the repo, so the
    /// prefix is the build variable the signing toolchain substitutes.
    func testSharedIdentifiersAreTheOnesTheEntitlementsDeclare() {
        XCTAssertEqual(SharedIdentifiers.appGroup, "group.scrim.fledgeling.app")
        XCTAssertEqual(SharedIdentifiers.keychainAccessGroup, "$(AppIdentifierPrefix)group.scrim.fledgeling.app")
        XCTAssertFalse(
            SharedIdentifiers.keychainAccessGroup.contains(where: \.isNumber),
            "a literal Team ID must never be committed"
        )
    }

    func testStagedExtensionEntitlementsCarryTheSameContract() throws {
        let entitlements = try plist("Extension.entitlements")
        XCTAssertEqual(entitlements["com.apple.security.app-sandbox"] as? Bool, true)
        XCTAssertEqual(entitlements["com.apple.security.network.client"] as? Bool, true)
        XCTAssertEqual(
            entitlements["com.apple.security.application-groups"] as? [String],
            [SharedIdentifiers.appGroup]
        )
        XCTAssertEqual(
            entitlements["keychain-access-groups"] as? [String],
            [SharedIdentifiers.keychainAccessGroup]
        )
    }

    /// R2 — the client id is injected at build time under the key `ClientID` reads.
    func testInfoPlistCarriesTheClientIDKey() throws {
        let url = signingDirectory().appendingPathComponent("Info-App.plist")
        let contents = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(contents.contains(ClientID.infoPlistKey))
        XCTAssertTrue(
            contents.contains("$(SCRIM_GOOGLE_CLIENT_ID)"),
            "the client id must come from the build environment, never a committed literal"
        )
    }
}
