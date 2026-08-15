import Foundation

/// Everything the OAuth layer needs to talk to Google, in one value.
///
/// No client secret exists here by design: an installed app "cannot keep secrets"
/// (`docs/deep-research/claude-local.md` §5.1), and the flow is authorization-code + PKCE
/// with a public client.
public struct OAuthClientConfig: Sendable, Equatable {
    /// Google prefers the literal loopback address; `localhost` "may cause issues with client
    /// firewalls" (claude-local.md §5.1). Spec R5 forbids `localhost` outright.
    public static let loopbackHost = "127.0.0.1"

    /// Spec Assumption 1 / Q1 — one constant, so the owner's scope decision is a one-line
    /// change. `drive` is here because a Finder mount must enumerate files the app did not
    /// create. `openid` and `email` are non-sensitive and are what supply the stable account
    /// identifier R10 keys storage by and the address R27's repair screen names; without them
    /// the token response carries no `id_token` and there is no in-scope way to identify the
    /// account (no Drive API call is permitted here).
    public static let defaultScopes = [
        "https://www.googleapis.com/auth/drive",
        "openid",
        "email",
    ]

    public static let defaultAuthorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    public static let defaultTokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    public static let defaultRevocationEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!

    public let clientID: String
    public let clientSecret: String?
    public let authorizationEndpoint: URL
    public let tokenEndpoint: URL
    public let revocationEndpoint: URL
    public let scopes: [String]

    /// Spec Assumption 6 — chosen defaults, not sourced values.
    public let authorizationTimeout: TimeInterval
    public let refreshSkew: TimeInterval
    public let backoffCap: TimeInterval
    public let backoffBase: TimeInterval
    /// A chosen default in the spirit of Assumption 6. R21 caps the *delay* at 64 s but names
    /// no attempt limit; an unbounded loop would keep a caller suspended forever on a network
    /// that never comes back, so the retry gives up and reports the transient failure to a
    /// caller that can decide.
    public let maxRefreshAttempts: Int

    public let keychainAccessGroup: String
    public let keychainService: String
    public let appGroupIdentifier: String

    public init(
        clientID: String,
        clientSecret: String? = nil,
        authorizationEndpoint: URL = OAuthClientConfig.defaultAuthorizationEndpoint,
        tokenEndpoint: URL = OAuthClientConfig.defaultTokenEndpoint,
        revocationEndpoint: URL = OAuthClientConfig.defaultRevocationEndpoint,
        scopes: [String] = OAuthClientConfig.defaultScopes,
        authorizationTimeout: TimeInterval = 300,
        refreshSkew: TimeInterval = 300,
        backoffCap: TimeInterval = 64,
        backoffBase: TimeInterval = 1,
        maxRefreshAttempts: Int = 8,
        keychainAccessGroup: String = SharedIdentifiers.keychainAccessGroup,
        keychainService: String = SharedIdentifiers.keychainService,
        appGroupIdentifier: String = SharedIdentifiers.appGroup
    ) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.scopes = scopes
        self.authorizationTimeout = authorizationTimeout
        self.refreshSkew = refreshSkew
        self.backoffCap = backoffCap
        self.backoffBase = backoffBase
        self.maxRefreshAttempts = maxRefreshAttempts
        self.keychainAccessGroup = keychainAccessGroup
        self.keychainService = keychainService
        self.appGroupIdentifier = appGroupIdentifier
    }

    public var scopeParameter: String { scopes.joined(separator: " ") }
}

/// Spec Assumption 4 / R12. Defined once; any later access-group process adopts these
/// verbatim. `$(AppIdentifierPrefix)` is substituted by the signing toolchain, so the real
/// Team ID never enters the repo (CLAUDE.md).
public enum SharedIdentifiers {
    public static let appGroup = "group.scrim.fledgeling.app"
    public static let keychainAccessGroup = "$(AppIdentifierPrefix)group.scrim.fledgeling.app"
    public static let keychainService = "scrim.fledgeling.app.google-oauth"
    public static let bundleIdentifier = "scrim.fledgeling.app"

    /// Resolves $(AppIdentifierPrefix) or $(TeamIdentifierPrefix) at runtime from the bundle or fallback team ID.
    public static func resolveAccessGroup(_ raw: String) -> String {
        guard raw.contains("$(") || raw.contains("${") else { return raw }
        let teamID = (Bundle.main.infoDictionary?["AppIdentifierPrefix"] as? String)
            ?? (Bundle.main.infoDictionary?["DEVELOPMENT_TEAM"] as? String)
            ?? "H4HGFL52W7"
        let prefix = teamID.hasSuffix(".") ? teamID : "\(teamID)."
        return raw
            .replacingOccurrences(of: "$(AppIdentifierPrefix)", with: prefix)
            .replacingOccurrences(of: "${AppIdentifierPrefix}", with: prefix)
            .replacingOccurrences(of: "$(TeamIdentifierPrefix)", with: prefix)
            .replacingOccurrences(of: "${TeamIdentifierPrefix}", with: prefix)
    }
}
