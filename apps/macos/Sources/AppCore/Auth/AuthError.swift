import Foundation

/// How the OAuth layer fails. Every case is either a named, actionable state or one of the
/// two token-endpoint classes (spec R20).
public enum AuthError: Error, Equatable, CustomStringConvertible {
    /// Spec R2 — the build carries no usable client id. Carries its own remedy so the UI
    /// never has to invent one.
    case notConfigured(remedy: String)
    /// Spec R8 — no redirect within the timeout, or the attempt was cancelled.
    case cancelled
    /// Spec R6 — the redirect's `state` did not match byte-for-byte.
    case stateMismatch
    /// The authorization server returned `error=` on the redirect.
    case authorizationDenied(String)
    /// The redirect carried neither a code nor an error.
    case malformedCallback
    /// Spec R22 — the account is latched out of refresh until a repair completes.
    case needsReauthorization
    /// Spec R20 terminal class: re-authorization is the only fix.
    case terminal(TerminalTokenError)
    /// Spec R20 transient class: retried with backoff, never a sign-out.
    case transient(TransientTokenError)
    /// No credential is stored for the account.
    case noStoredCredential
    /// The Keychain answered with an OSStatus failure — distinct from "absent" (spec R15).
    case keychain(OSStatus)
    /// The token endpoint answered with something that is not a token response.
    case malformedTokenResponse
    /// The token response carried no `id_token`, so the account cannot be identified.
    case accountIdentityUnavailable
    /// Spec R24 — a repair signed in as a different Google account, so the credential item
    /// must not be replaced in place.
    case accountMismatch(expected: String)
    case loopbackListenerFailed(String)
    /// Spec R18 — the cross-process refresh lock could not be taken at all. Distinct from
    /// "another process holds it", which is waited for rather than reported.
    case refreshLockUnavailable(String)

    public var description: String {
        switch self {
        case .notConfigured(let remedy): return "notConfigured(\(remedy))"
        case .cancelled: return "cancelled"
        case .stateMismatch: return "stateMismatch"
        case .authorizationDenied(let reason): return "authorizationDenied(\(reason))"
        case .malformedCallback: return "malformedCallback"
        case .needsReauthorization: return "needsReauthorization"
        case .terminal(let reason): return "terminal(\(reason.rawValue))"
        case .transient(let reason): return "transient(\(reason))"
        case .noStoredCredential: return "noStoredCredential"
        case .keychain(let status): return "keychain(\(status))"
        case .malformedTokenResponse: return "malformedTokenResponse"
        case .accountIdentityUnavailable: return "accountIdentityUnavailable"
        case .accountMismatch(let expected): return "accountMismatch(expected: \(expected))"
        case .loopbackListenerFailed(let reason): return "loopbackListenerFailed(\(reason))"
        case .refreshLockUnavailable(let reason): return "refreshLockUnavailable(\(reason))"
        }
    }
}

/// Spec R20 — the closed terminal set. Anything outside it is transient.
public enum TerminalTokenError: String, Sendable, Equatable, CaseIterable {
    case invalidGrant = "invalid_grant"
    case invalidClient = "invalid_client"
    case unauthorizedClient = "unauthorized_client"
}

public enum TransientTokenError: Sendable, Equatable, CustomStringConvertible {
    case network
    case timeout
    case rateLimited
    case serverError(Int)
    case unrecognised(status: Int, code: String?)

    public var description: String {
        switch self {
        case .network: return "network"
        case .timeout: return "timeout"
        case .rateLimited: return "rateLimited"
        case .serverError(let status): return "serverError(\(status))"
        case .unrecognised(let status, let code): return "unrecognised(\(status),\(code ?? "-"))"
        }
    }
}

/// The non-secret error class published to the shared store and rendered by SCR-0008
/// (spec R16, R29). Deliberately coarse — it names a class, never a token or a message body.
public enum AuthErrorClass: String, Sendable, Equatable, Codable, CaseIterable {
    case none
    case notConfigured
    case cancelled
    case transient
    case terminal
}

extension AuthError {
    public var errorClass: AuthErrorClass {
        switch self {
        case .notConfigured: return .notConfigured
        case .cancelled: return .cancelled
        case .terminal, .needsReauthorization: return .terminal
        default: return .transient
        }
    }
}
