import XCTest

@testable import AppCore

/// A6, A7 — the Keychain query and attribute contract (spec R11, R13–R15).
///
/// What is assertable without signing or a live Keychain is the *contract*: which attributes
/// reach the Security API, and that nothing but the Keychain can satisfy a read. Whether a
/// second process can actually read the item is device-verified (A14).
final class KeychainCredentialStoreTests: XCTestCase {
    private let accessGroup = "TEAMID.group.scrim.fledgeling.app"
    private let service = SharedIdentifiers.keychainService

    private func store(_ keychain: KeychainPerforming) -> KeychainCredentialStore {
        KeychainCredentialStore(keychain: keychain, service: service, accessGroup: accessGroup)
    }

    private func credential() -> StoredCredential {
        StoredCredential(
            accountID: TokenFixtures.accountID,
            refreshToken: RefreshToken(TokenFixtures.refreshTokenValue),
            accessToken: AccessToken(TokenFixtures.accessTokenValue),
            accessTokenExpiry: Date(timeIntervalSince1970: 1_760_003_600)
        )
    }

    /// A6 — the captured dictionaries carry the accessibility class, the access group and the
    /// data-protection flag. Asserted on **all four** operations: an item written without
    /// `kSecUseDataProtectionKeychain` lands in the file-based keychain, where the access group
    /// does not apply at all.
    func testEveryOperationCarriesTheR11Attributes() throws {
        let spy = SpyKeychain()
        let subject = store(spy)

        try subject.save(credential())  // update (item not found) then add
        _ = try subject.load(account: TokenFixtures.accountID)  // copyMatching
        try subject.save(credential())  // update (item found)
        try subject.delete(account: TokenFixtures.accountID)  // delete

        var sawAdd = false, sawCopy = false, sawUpdate = false, sawDelete = false
        for operation in spy.recorded {
            switch operation {
            case .add(let attributes):
                sawAdd = true
                assertR11(attributes, operation: "add")
                XCTAssertNotNil(attributes[kSecValueData as String] as? Data)
            case .copyMatching(let query):
                sawCopy = true
                assertR11(query, operation: "copyMatching")
            case .update(let query, let attributes):
                sawUpdate = true
                // The identity half is the query; the value half is the attributes. Between
                // them every R11 key is present on the operation.
                assertR11(query.merging(attributes) { _, new in new }, operation: "update")
            case .delete(let query):
                sawDelete = true
                assertR11(query, operation: "delete")
            }
        }
        XCTAssertTrue(sawAdd && sawCopy && sawUpdate && sawDelete, "an operation was never exercised")
    }

    private func assertR11(_ dictionary: [String: Any], operation: String) {
        XCTAssertEqual(
            dictionary[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlock as String,
            "\(operation) did not set kSecAttrAccessibleAfterFirstUnlock"
        )
        XCTAssertEqual(
            dictionary[kSecAttrAccessGroup as String] as? String,
            accessGroup,
            "\(operation) did not set the shared access group"
        )
        XCTAssertEqual(
            dictionary[kSecUseDataProtectionKeychain as String] as? Bool,
            true,
            "\(operation) did not set kSecUseDataProtectionKeychain"
        )
    }

    /// A7 — a cold read issues exactly one `SecItemCopyMatching`, and a second, independently
    /// constructed instance issues its own rather than answering from instance or static state.
    func testColdReadGoesToTheKeychainAndIsNeverCached() throws {
        let spy = SpyKeychain()
        spy.seed(account: TokenFixtures.accountID, data: try credential().encoded())

        let first = store(spy)
        let loaded = try first.load(account: TokenFixtures.accountID)
        XCTAssertEqual(loaded?.accountID, TokenFixtures.accountID)
        XCTAssertEqual(loaded?.refreshToken.rawValue, TokenFixtures.refreshTokenValue)
        XCTAssertEqual(spy.copyMatchingCount, 1, "a cold read issued more or fewer than one query")

        let second = store(spy)
        _ = try second.load(account: TokenFixtures.accountID)
        XCTAssertEqual(spy.copyMatchingCount, 2, "the second instance answered from shared state")

        _ = try first.load(account: TokenFixtures.accountID)
        XCTAssertEqual(spy.copyMatchingCount, 3, "the first instance cached its own earlier read")
    }

    /// R15 — `nil` and a failure are different answers. Collapsing them would present a locked
    /// or misconfigured Keychain as "signed out" and trigger a pointless re-authorization.
    func testAbsentIsNotTheSameAsFailed() throws {
        XCTAssertNil(try store(SpyKeychain()).load(account: "nobody"))

        XCTAssertThrowsError(
            try store(FailingKeychain(status: errSecInteractionNotAllowed))
                .load(account: TokenFixtures.accountID)
        ) { error in
            XCTAssertEqual(error as? AuthError, .keychain(errSecInteractionNotAllowed))
        }
    }

    func testDeleteOfAMissingItemIsNotAnError() throws {
        XCTAssertNoThrow(try store(SpyKeychain()).delete(account: "nobody"))
    }

    func testCredentialRoundTripsThroughTheItemPayload() throws {
        let original = credential()
        let decoded = try StoredCredential.decoded(from: original.encoded())
        XCTAssertEqual(decoded, original)
    }
}
