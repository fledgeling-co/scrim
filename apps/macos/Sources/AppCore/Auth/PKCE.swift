import CryptoKit
import Foundation
import Security

/// The CSPRNG boundary, injectable so PKCE and `state` generation are testable without
/// stubbing out the algorithm itself.
public protocol RandomBytesProviding: Sendable {
    func bytes(count: Int) -> [UInt8]
}

public struct SecureRandomBytes: RandomBytesProviding {
    public init() {}

    public func bytes(count: Int) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &buffer)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with \(status)")
        return buffer
    }
}

/// Spec R3 — PKCE verifier and challenge.
///
/// `code_challenge_method` "defaults to `plain` if omitted" (claude-local.md §5.1) and
/// nothing errors when it is wrong, so the only defence is that S256 is unconditional in
/// the one URL builder and asserted over every entry point (A1).
public enum PKCE {
    /// RFC 7636 unreserved set.
    public static let unreservedCharacters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    public static let minimumVerifierLength = 43
    public static let maximumVerifierLength = 128
    public static let defaultVerifierLength = 64

    public static func makeVerifier(
        length: Int = defaultVerifierLength,
        random: RandomBytesProviding = SecureRandomBytes()
    ) -> PKCEVerifier {
        let clamped = min(max(length, minimumVerifierLength), maximumVerifierLength)
        return PKCEVerifier(randomString(length: clamped, random: random))
    }

    /// Spec R4 — a per-attempt CSPRNG `state`.
    public static func makeState(
        length: Int = 32,
        random: RandomBytesProviding = SecureRandomBytes()
    ) -> String {
        randomString(length: length, random: random)
    }

    /// base64url(SHA256(verifier)) with no padding.
    public static func challenge(for verifier: PKCEVerifier) -> String {
        let digest = SHA256.hash(data: Data(verifier.rawValue.utf8))
        return Data(digest).base64URLEncodedStringNoPadding
    }

    /// Rejection sampling — the alphabet is 66 characters, so plain modulo over a byte
    /// would bias the first 58 of them.
    private static func randomString(length: Int, random: RandomBytesProviding) -> String {
        let alphabet = unreservedCharacters
        let bound = UInt8(256 - (256 % alphabet.count))
        var out = String()
        out.reserveCapacity(length)
        while out.count < length {
            for byte in random.bytes(count: length) where out.count < length {
                guard byte < bound else { continue }
                out.append(alphabet[Int(byte) % alphabet.count])
            }
        }
        return out
    }
}

extension Data {
    public var base64URLEncodedStringNoPadding: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func fromBase64URL(_ string: String) -> Data? {
        var padded = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = padded.count % 4
        if remainder > 0 { padded += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: padded)
    }
}
