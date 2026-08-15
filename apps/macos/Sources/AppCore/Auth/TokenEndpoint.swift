import Foundation

/// A token-endpoint success response. Secrets are typed, so any interpolation of this value
/// renders redacted (spec R31); `description` is explicit rather than synthesised so a plain
/// `String` field added later cannot start leaking through reflection.
public struct TokenResponse: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let accessToken: AccessToken
    public let refreshToken: RefreshToken?
    public let expiresIn: TimeInterval
    public let idToken: String?
    public let scope: String?

    public init(
        accessToken: AccessToken,
        refreshToken: RefreshToken?,
        expiresIn: TimeInterval,
        idToken: String?,
        scope: String?
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresIn = expiresIn
        self.idToken = idToken
        self.scope = scope
    }

    public var description: String {
        "TokenResponse(accessToken: <redacted>, refreshToken: <redacted>, expiresIn: \(expiresIn), idToken: <redacted>)"
    }

    public var debugDescription: String { description }

    /// The response body crosses a trust boundary, so every field is validated rather than
    /// cast (CP §1, Trust-boundary validation). A body missing `access_token` or carrying a
    /// non-numeric `expires_in` is a malformed response, not a partially usable one.
    public static func decode(_ data: Data) throws -> TokenResponse {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let accessToken = object["access_token"] as? String,
            !accessToken.isEmpty
        else { throw AuthError.malformedTokenResponse }

        let expiresIn: TimeInterval
        if let number = object["expires_in"] as? NSNumber {
            expiresIn = number.doubleValue
        } else if let text = object["expires_in"] as? String, let parsed = TimeInterval(text) {
            expiresIn = parsed
        } else {
            throw AuthError.malformedTokenResponse
        }
        guard expiresIn > 0 else { throw AuthError.malformedTokenResponse }

        let refresh = (object["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : RefreshToken($0) }
        return TokenResponse(
            accessToken: AccessToken(accessToken),
            refreshToken: refresh,
            expiresIn: expiresIn,
            idToken: object["id_token"] as? String,
            scope: object["scope"] as? String
        )
    }
}

/// The stable account identity R10 keys storage by and R27's repair screen names.
public struct AccountIdentity: Sendable, Equatable {
    public let accountID: String
    public let email: String

    public init(accountID: String, email: String) {
        self.accountID = accountID
        self.email = email
    }

    /// Reads `sub` and `email` from the `id_token` payload.
    ///
    /// The signature is deliberately not verified: this token came straight back from
    /// Google's token endpoint over TLS in response to our own request, which is the case
    /// OpenID Connect Core §3.1.3.7 exempts from validation. It is never accepted from any
    /// other source, and no authorization decision is made from it — it only names the
    /// account the credential belongs to.
    public static func fromIDToken(_ idToken: String?) throws -> AccountIdentity {
        guard let idToken else { throw AuthError.accountIdentityUnavailable }
        let segments = idToken.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3, let payload = Data.fromBase64URL(String(segments[1])) else {
            throw AuthError.accountIdentityUnavailable
        }
        guard
            let claims = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
            let subject = claims["sub"] as? String,
            !subject.isEmpty
        else { throw AuthError.accountIdentityUnavailable }
        let email = (claims["email"] as? String) ?? ""
        return AccountIdentity(accountID: subject, email: email)
    }
}

/// Spec R9, R25 — the three token endpoints, all POST-body-only.
public struct TokenEndpointClient: Sendable {
    private let config: OAuthClientConfig
    private let http: HTTPPerforming

    public init(config: OAuthClientConfig, http: HTTPPerforming) {
        self.config = config
        self.http = http
    }

    public func exchange(
        code: AuthorizationCode,
        verifier: PKCEVerifier,
        redirectURI: URL
    ) async throws -> TokenResponse {
        var params = [
            "client_id": config.clientID,
            "code": code.rawValue,
            "code_verifier": verifier.rawValue,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI.absoluteString,
        ]
        if let secret = config.clientSecret, !secret.isEmpty {
            params["client_secret"] = secret
        }
        return try await send(
            HTTPRequest.form(
                url: config.tokenEndpoint,
                parameters: params
            )
        )
    }

    public func refresh(refreshToken: RefreshToken) async throws -> TokenResponse {
        var params = [
            "client_id": config.clientID,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken.rawValue,
        ]
        if let secret = config.clientSecret, !secret.isEmpty {
            params["client_secret"] = secret
        }
        return try await send(
            HTTPRequest.form(
                url: config.tokenEndpoint,
                parameters: params
            )
        )
    }

    /// Spec R25 — revocation is attempted, and its failure is classified but never fatal to
    /// sign-out. The caller decides that; this only reports what happened.
    public func revoke(refreshToken: RefreshToken) async throws {
        let request = HTTPRequest.form(
            url: config.revocationEndpoint,
            parameters: ["token": refreshToken.rawValue]
        )
        let response: HTTPResponse
        do {
            response = try await http.perform(request)
        } catch {
            throw TokenFailureClassifier.classify(transportError: error)
        }
        guard (200..<300).contains(response.status) else {
            throw TokenFailureClassifier.classify(status: response.status, body: response.body)
        }
    }

    private func send(_ request: HTTPRequest) async throws -> TokenResponse {
        let response: HTTPResponse
        do {
            response = try await http.perform(request)
        } catch {
            throw TokenFailureClassifier.classify(transportError: error)
        }
        guard (200..<300).contains(response.status) else {
            throw TokenFailureClassifier.classify(status: response.status, body: response.body)
        }
        return try TokenResponse.decode(response.body)
    }
}
