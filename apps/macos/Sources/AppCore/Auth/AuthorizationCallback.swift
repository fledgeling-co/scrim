import Foundation

/// The parsed loopback redirect (spec R6).
public struct AuthorizationCallback: Sendable, Equatable {
    public let code: AuthorizationCode

    /// Byte-for-byte `state` comparison happens **before** anything else is read, so a
    /// mismatched attempt can never reach the token endpoint (spec A5).
    public static func parse(
        queryItems: [URLQueryItem],
        expectedState: String
    ) throws -> AuthorizationCallback {
        guard let receivedState = queryItems.first(where: { $0.name == "state" })?.value else {
            throw AuthError.stateMismatch
        }
        guard constantTimeEquals(receivedState, expectedState) else {
            throw AuthError.stateMismatch
        }
        if let error = queryItems.first(where: { $0.name == "error" })?.value, !error.isEmpty {
            throw AuthError.authorizationDenied(error)
        }
        guard let code = queryItems.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw AuthError.malformedCallback
        }
        return AuthorizationCallback(code: AuthorizationCode(code))
    }

    /// The `state` value is attacker-influenced on the redirect, so the comparison does not
    /// short-circuit on the first differing byte (CP §4 A02).
    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        return difference == 0
    }
}
