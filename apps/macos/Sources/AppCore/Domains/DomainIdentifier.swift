import Foundation

/// R2/R3 — the identifier a `NSFileProviderDomain` is registered under.
///
/// A stable per-account UUID minted at first sign-in. It is never the email address, never a
/// Drive user id, and never derived from anything the user can change: a domain identifier is
/// the identity of a Finder sidebar entry and of every sync row beneath it, and changing it
/// costs a remove-and-re-add.
///
/// **The type exists because the framework does not check the one rule it documents.** Both
/// `NSFileProviderDomain` initialisers state that the identifier must contain no character from
/// `[/:]`, as a caller obligation — nothing validates it, and an identifier carrying one reaches
/// `addDomain` and fails somewhere further away. Constructing only through this type means an
/// identifier from a future non-UUID source is refused at the boundary rather than at `add`.
public struct DomainIdentifier: Hashable, Sendable, Comparable, CustomStringConvertible {
    /// The characters `NSFileProviderDomain.h` documents as forbidden.
    public static let forbiddenCharacters = CharacterSet(charactersIn: "/:")

    public let rawValue: String

    /// Returns `nil` for anything the framework's documented rule refuses, and for the empty
    /// string — a domain with no identifier is not a lenient case worth supporting.
    public init?(rawValue: String) {
        guard !rawValue.isEmpty else { return nil }
        guard rawValue.rangeOfCharacter(from: Self.forbiddenCharacters) == nil else { return nil }
        self.rawValue = rawValue
    }

    /// Mints a fresh identifier. This is the only source of new identifiers in the product: a
    /// UUID string contains no forbidden character by construction.
    public static func mint() -> DomainIdentifier {
        // The force is over a constant class of value, not over input: a UUID string is
        // hexadecimal and hyphens. `DomainIdentifier` is deliberately failable so that callers
        // with real input cannot skip the check, and this is the one place there is no input.
        guard let minted = DomainIdentifier(rawValue: UUID().uuidString) else {
            preconditionFailure("a UUID string cannot contain '/' or ':'")
        }
        return minted
    }

    public var description: String { rawValue }

    public static func < (lhs: DomainIdentifier, rhs: DomainIdentifier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

extension DomainIdentifier: Codable {
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let identifier = DomainIdentifier(rawValue: raw) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: """
                        '\(raw)' is not a usable File Provider domain identifier: it is empty or \
                        contains a character from the documented forbidden set [/:].
                        """
                )
            )
        }
        self = identifier
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
