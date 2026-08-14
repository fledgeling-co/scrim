import Foundation

/// A value that must never reach a log sink, the shared store, a diagnostics bundle or an
/// error message (spec R30–R31, CP §4 A09).
///
/// Conformers get a redacting `description`/`debugDescription`, so no synthesised or
/// interpolated rendering can expose the token. Raw material is reachable only through
/// `rawValue`, which is what the HTTP boundary uses and nothing else should.
public protocol RedactedSecret: CustomStringConvertible, CustomDebugStringConvertible, Sendable, Equatable {
    var rawValue: String { get }
    static var secretLabel: String { get }
}

extension RedactedSecret {
    public var description: String { "<\(Self.secretLabel) redacted>" }
    public var debugDescription: String { "<\(Self.secretLabel) redacted>" }
}

public struct RefreshToken: RedactedSecret {
    public static let secretLabel = "refresh token"
    public let rawValue: String
    public init(_ rawValue: String) {
        self.rawValue = rawValue
        SecretVault.shared.register(rawValue)
    }
}

public struct AccessToken: RedactedSecret {
    public static let secretLabel = "access token"
    public let rawValue: String
    public init(_ rawValue: String) {
        self.rawValue = rawValue
        SecretVault.shared.register(rawValue)
    }
}

public struct AuthorizationCode: RedactedSecret {
    public static let secretLabel = "authorization code"
    public let rawValue: String
    public init(_ rawValue: String) {
        self.rawValue = rawValue
        SecretVault.shared.register(rawValue)
    }
}

public struct PKCEVerifier: RedactedSecret {
    public static let secretLabel = "PKCE verifier"
    public let rawValue: String
    public init(_ rawValue: String) {
        self.rawValue = rawValue
        SecretVault.shared.register(rawValue)
    }
}

/// The registry the logging boundary redacts against.
///
/// Spec R30 puts redaction "at the logging boundary, not per call site": every secret
/// registers its raw value on construction, and `AuthLog` scrubs any registered value out
/// of a message before it reaches a sink. A call site that carelessly interpolates a token
/// still cannot leak one.
public final class SecretVault: @unchecked Sendable {
    public static let shared = SecretVault()

    /// Below this length a "secret" is more likely to be a substring of ordinary prose than
    /// a credential, and blanket replacement would corrupt unrelated messages.
    private static let minimumLength = 8
    private static let placeholder = "<redacted>"

    private let lock = NSLock()
    private var values: Set<String> = []

    public init() {}

    public func register(_ rawValue: String) {
        guard rawValue.count >= Self.minimumLength else { return }
        lock.lock()
        defer { lock.unlock() }
        values.insert(rawValue)
    }

    public func forget(_ rawValue: String) {
        lock.lock()
        defer { lock.unlock() }
        values.remove(rawValue)
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        values.removeAll()
    }

    /// Replaces every registered secret — raw and percent-encoded, since credentials travel
    /// through form bodies — with a fixed placeholder.
    public func redact(_ message: String) -> String {
        lock.lock()
        let snapshot = values.sorted { $0.count > $1.count }
        lock.unlock()

        var scrubbed = message
        for value in snapshot {
            scrubbed = scrubbed.replacingOccurrences(of: value, with: Self.placeholder)
            if let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                encoded != value {
                scrubbed = scrubbed.replacingOccurrences(of: encoded, with: Self.placeholder)
            }
        }
        return scrubbed
    }
}
