import Foundation

/// The **only** producer of a Google authorization URL in this app (spec R4).
///
/// `code_challenge_method` "defaults to `plain` if omitted" and nothing errors when it is
/// wrong (`docs/deep-research/claude-local.md` §5.1), so the single defence is that S256 is
/// unconditional here and asserted over `allEntryPoints` (spec A1). A second URL-assembling
/// code path added later fails the source-guard half of A1.
public enum AuthorizationURLBuilder {
    /// Spec R5 — the loopback redirect. `localhost` is never used as the host.
    public static func redirectURI(port: UInt16) -> URL {
        // Constructed from a validated host constant and an integer port, so this cannot
        // fail; force-unwrap keeps the signature non-throwing for every caller.
        URL(string: "http://\(OAuthClientConfig.loopbackHost):\(port)/")!
    }

    /// The one authorization URL producer.
    public static func authorizationURL(
        config: OAuthClientConfig,
        redirectURI: URL,
        challenge: String,
        state: String
    ) throws -> URL {
        guard var components = URLComponents(url: config.authorizationEndpoint, resolvingAgainstBaseURL: false) else {
            throw AuthError.malformedTokenResponse
        }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: config.scopeParameter),
            URLQueryItem(name: "access_type", value: "offline"),
            // Unconditional. There is deliberately no branch, parameter or default that can
            // omit either of the next two items.
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: Self.codeChallengeMethod),
            URLQueryItem(name: "state", value: state),
            // Without this, a re-authorization for an already-consented account returns no
            // refresh token and the repair loop cannot restore sync.
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        guard let url = components.url else { throw AuthError.malformedTokenResponse }
        return url
    }

    public static let codeChallengeMethod = "S256"

    /// Spec A1 — the registry the acceptance test enumerates. Every way this app can reach
    /// an authorization URL is listed here; a new entry point that is not registered fails
    /// the source-guard test instead.
    public struct EntryPoint: Sendable {
        public let name: String
        public let build: @Sendable (OAuthClientConfig) throws -> URL

        public init(name: String, build: @escaping @Sendable (OAuthClientConfig) throws -> URL) {
            self.name = name
            self.build = build
        }
    }

    public static let allEntryPoints: [EntryPoint] = [
        EntryPoint(name: "authorizationURL(config:redirectURI:challenge:state:)") { config in
            let verifier = PKCE.makeVerifier()
            return try authorizationURL(
                config: config,
                redirectURI: redirectURI(port: 51_234),
                challenge: PKCE.challenge(for: verifier),
                state: PKCE.makeState()
            )
        },
        EntryPoint(name: "AuthorizationAttempt.authorizationURL") { config in
            let attempt = AuthorizationAttempt(config: config, port: 51_234)
            return try attempt.authorizationURL()
        },
    ]
}

/// One sign-in attempt's per-attempt material (spec R3, R4, R8): a fresh verifier, a fresh
/// state and the port the listener bound. A retry constructs a new one — nothing is reused.
public struct AuthorizationAttempt: Sendable {
    public let config: OAuthClientConfig
    public let verifier: PKCEVerifier
    public let state: String
    public let redirectURI: URL

    public init(
        config: OAuthClientConfig,
        port: UInt16,
        random: RandomBytesProviding = SecureRandomBytes()
    ) {
        self.init(
            config: config,
            verifier: PKCE.makeVerifier(random: random),
            state: PKCE.makeState(random: random),
            redirectURI: AuthorizationURLBuilder.redirectURI(port: port)
        )
    }

    public init(config: OAuthClientConfig, verifier: PKCEVerifier, state: String, redirectURI: URL) {
        self.config = config
        self.verifier = verifier
        self.state = state
        self.redirectURI = redirectURI
    }

    public func authorizationURL() throws -> URL {
        try AuthorizationURLBuilder.authorizationURL(
            config: config,
            redirectURI: redirectURI,
            challenge: PKCE.challenge(for: verifier),
            state: state
        )
    }
}
