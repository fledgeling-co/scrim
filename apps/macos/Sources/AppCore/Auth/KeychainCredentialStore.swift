import Foundation
import Security

/// The Security-API boundary. Keeping `SecItem*` behind a protocol is what makes the query
/// and attribute contract of spec R11 assertable without signing or a live Keychain (A6, A7).
public protocol KeychainPerforming: Sendable {
    func add(_ attributes: [String: Any]) -> OSStatus
    func copyMatching(_ query: [String: Any], into result: inout CFTypeRef?) -> OSStatus
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

public struct SystemKeychain: KeychainPerforming {
    public init() {}

    public func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    public func copyMatching(_ query: [String: Any], into result: inout CFTypeRef?) -> OSStatus {
        SecItemCopyMatching(query as CFDictionary, &result)
    }

    public func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    public func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

/// Pure builders for every dictionary that reaches the Security API (spec R11).
///
/// `kSecAttrAccessGroup` and `kSecUseDataProtectionKeychain` go on **all four** operations:
/// without the data-protection flag the item lands in the file-based keychain, where the
/// access group does not apply at all and the File Provider extension can never read it
/// (spec Risks, "Data-protection Keychain drift"). `kSecAttrAccessibleAfterFirstUnlock` is
/// what lets `fileproviderd` launch the extension before the user has touched the app.
public enum KeychainQuery {
    public static func base(service: String, account: String, accessGroup: String) -> [String: Any] {
        let resolvedGroup = SharedIdentifiers.resolveAccessGroup(accessGroup)
        var dict: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if !resolvedGroup.isEmpty && !resolvedGroup.contains("$(") {
            dict[kSecAttrAccessGroup as String] = resolvedGroup
        }
        return dict
    }

    public static func addAttributes(
        service: String,
        account: String,
        accessGroup: String,
        data: Data
    ) -> [String: Any] {
        var attributes = base(service: service, account: account, accessGroup: accessGroup)
        attributes[kSecValueData as String] = data
        return attributes
    }

    public static func searchQuery(
        service: String,
        account: String,
        accessGroup: String
    ) -> [String: Any] {
        var query = base(service: service, account: account, accessGroup: accessGroup)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return query
    }

    public static func updateQuery(
        service: String,
        account: String,
        accessGroup: String
    ) -> [String: Any] {
        base(service: service, account: account, accessGroup: accessGroup)
    }

    /// The attributes half of `SecItemUpdate`. `kSecClass` and the identity attributes belong
    /// to the query, not here; the accessibility class is re-asserted on every write so an
    /// item can never drift to a weaker one.
    public static func updateAttributes(data: Data) -> [String: Any] {
        [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    public static func deleteQuery(
        service: String,
        account: String,
        accessGroup: String
    ) -> [String: Any] {
        base(service: service, account: account, accessGroup: accessGroup)
    }
}

/// Spec R14 — holds no cache of any kind, so any process may `load(account:)` cold and the
/// only thing that can satisfy the read is the Keychain itself (A7).
public struct KeychainCredentialStore: CredentialStore {
    private let keychain: KeychainPerforming
    private let service: String
    private let accessGroup: String

    public init(
        keychain: KeychainPerforming = SystemKeychain(),
        service: String = SharedIdentifiers.keychainService,
        accessGroup: String = SharedIdentifiers.keychainAccessGroup
    ) {
        self.keychain = keychain
        self.service = service
        self.accessGroup = accessGroup
    }

    public func load(account: String) throws -> StoredCredential? {
        let query = KeychainQuery.searchQuery(service: service, account: account, accessGroup: accessGroup)
        var result: CFTypeRef?
        let status = keychain.copyMatching(query, into: &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw AuthError.malformedTokenResponse }
            return try StoredCredential.decoded(from: data)
        case errSecItemNotFound:
            // Spec R15 — absent, which is a legitimate "no account connected".
            return nil
        default:
            // Spec R15 — a real failure is surfaced, never read as "signed out".
            throw AuthError.keychain(status)
        }
    }

    public func save(_ credential: StoredCredential) throws {
        let data = try credential.encoded()
        let updateStatus = keychain.update(
            KeychainQuery.updateQuery(service: service, account: credential.accountID, accessGroup: accessGroup),
            attributes: KeychainQuery.updateAttributes(data: data)
        )
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            let addStatus = keychain.add(
                KeychainQuery.addAttributes(
                    service: service,
                    account: credential.accountID,
                    accessGroup: accessGroup,
                    data: data
                )
            )
            guard addStatus == errSecSuccess else { throw AuthError.keychain(addStatus) }
        default:
            throw AuthError.keychain(updateStatus)
        }
    }

    public func delete(account: String) throws {
        let status = keychain.delete(
            KeychainQuery.deleteQuery(service: service, account: account, accessGroup: accessGroup)
        )
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AuthError.keychain(status)
        }
    }
}
