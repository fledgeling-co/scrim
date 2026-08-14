import Foundation

/// The credential for one Google account (spec R10): refresh token, access token, expiry.
/// One Keychain generic-password item holds exactly this, keyed by the account identifier.
public struct StoredCredential: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let accountID: String
    public let refreshToken: RefreshToken
    public let accessToken: AccessToken?
    public let accessTokenExpiry: Date?

    public init(
        accountID: String,
        refreshToken: RefreshToken,
        accessToken: AccessToken?,
        accessTokenExpiry: Date?
    ) {
        self.accountID = accountID
        self.refreshToken = refreshToken
        self.accessToken = accessToken
        self.accessTokenExpiry = accessTokenExpiry
    }

    public var description: String {
        "StoredCredential(accountID: \(accountID), refreshToken: <redacted>, accessToken: <redacted>, expiry: \(accessTokenExpiry.map(String.init(describing:)) ?? "nil"))"
    }

    public var debugDescription: String { description }

    /// Spec R17 — valid means present *and* further from expiry than the skew.
    public func isAccessTokenValid(at now: Date, skew: TimeInterval) -> Bool {
        guard accessToken != nil, let expiry = accessTokenExpiry else { return false }
        return expiry.timeIntervalSince(now) > skew
    }

    public func replacingAccessToken(_ token: AccessToken, expiry: Date) -> StoredCredential {
        StoredCredential(
            accountID: accountID,
            refreshToken: refreshToken,
            accessToken: token,
            accessTokenExpiry: expiry
        )
    }

    /// Spec R19 — a refresh response that omits `refresh_token` keeps the existing one.
    public func replacingRefreshToken(_ token: RefreshToken?) -> StoredCredential {
        StoredCredential(
            accountID: accountID,
            refreshToken: token ?? refreshToken,
            accessToken: accessToken,
            accessTokenExpiry: accessTokenExpiry
        )
    }
}

extension StoredCredential {
    /// The payload written to `kSecValueData`. A private Codable shape keeps the wire format
    /// separate from the redacting domain type.
    private struct Payload: Codable {
        let accountID: String
        let refreshToken: String
        let accessToken: String?
        let accessTokenExpiry: Date?
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(
            Payload(
                accountID: accountID,
                refreshToken: refreshToken.rawValue,
                accessToken: accessToken?.rawValue,
                accessTokenExpiry: accessTokenExpiry
            )
        )
    }

    public static func decoded(from data: Data) throws -> StoredCredential {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return StoredCredential(
            accountID: payload.accountID,
            refreshToken: RefreshToken(payload.refreshToken),
            accessToken: payload.accessToken.map(AccessToken.init),
            accessTokenExpiry: payload.accessTokenExpiry
        )
    }
}

/// Spec R13 — the Keychain sits behind this protocol so callers under test never touch one.
///
/// Spec R15: a missing item returns `nil`; an OSStatus failure throws. Collapsing the two
/// would present a locked or misconfigured Keychain as "signed out" and trigger a pointless
/// re-authorization, which R21's issuance-limit note makes an actual hazard.
public protocol CredentialStore: Sendable {
    func load(account: String) throws -> StoredCredential?
    func save(_ credential: StoredCredential) throws
    func delete(account: String) throws
}

/// The double for callers under test (spec R13).
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: StoredCredential] = [:]

    public init(seed: [StoredCredential] = []) {
        for credential in seed { items[credential.accountID] = credential }
    }

    public func load(account: String) throws -> StoredCredential? {
        lock.lock()
        defer { lock.unlock() }
        return items[account]
    }

    public func save(_ credential: StoredCredential) throws {
        lock.lock()
        defer { lock.unlock() }
        items[credential.accountID] = credential
    }

    public func delete(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        items[account] = nil
    }
}
