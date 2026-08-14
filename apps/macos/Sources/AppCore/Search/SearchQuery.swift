import Foundation

/// R5, R6 and R7 — the user's query to Drive's `q` expression, and back again.
///
/// **The boolean between the two `contains` clauses is the whole point.** Both of these satisfy a
/// criterion phrased as "contains a filename match, a full-text match and a non-trashed
/// constraint":
///
///     (name contains 'report q3' and fullText contains 'report q3' and trashed = false)
///     (name contains 'report q3' or  fullText contains 'report q3') and trashed = false
///
/// The first is a silently empty search for every file matching only one side — which is most of
/// them, since `name contains` matches on the name token and `fullText contains` on the body. So
/// the emitted expression is pinned exactly, and `shape(of:)` exists so a test can assert the
/// operator rather than the presence of three substrings.
///
/// **Escaping is defined by a round trip, not by a rule.** `q` is a quoted-string grammar in which
/// `'` and `\` need escaping; a query that cannot be represented yields zero results rather than an
/// expression that means something other than what the user typed. "Can be represented" is decided
/// by running `literals(in:)` over the expression this file just built and comparing — so the
/// refusal is a measurement rather than a denylist somebody has to keep current.
public enum SearchQuery {
    /// A3 — below this a search spends no quota. Three characters against Drive's whole corpus is
    /// already a very wide net; one or two is a keystroke on the way to a real query.
    public static let minimumLength = 3

    public enum Refusal: Equatable, Sendable {
        /// Shorter than `minimumLength` after trimming (R7).
        case tooShort
        /// The query cannot be put into `q`'s grammar such that it reads back identically (R6).
        case unrepresentable
    }

    public enum Translation: Equatable, Sendable {
        case expression(String)
        case refused(Refusal)

        public var expressionValue: String? {
            if case let .expression(value) = self { return value }
            return nil
        }
    }

    /// The literal actually searched for: the query with leading and trailing whitespace removed.
    ///
    /// Trimming is the only alteration this file makes to what the user typed, and it is made
    /// before the round-trip check rather than after, so "reads back identically" is a statement
    /// about this value and not about a string nobody searched for.
    public static func normalise(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func translate(_ query: String) -> Translation {
        let literal = normalise(query)
        guard literal.count >= minimumLength else { return .refused(.tooShort) }
        // Control characters have no documented behaviour in `q`'s grammar and no meaning in a
        // search field. Refusing them here means the round-trip check below is never asked to
        // decide something the grammar does not define.
        guard !literal.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return .refused(.unrepresentable) }

        let escaped = escape(literal)
        let expression =
            "(name contains '\(escaped)' or fullText contains '\(escaped)') and trashed = false"

        // The refusal is a measurement: if what we just built does not read back as the literal we
        // put in, we do not send it. Zero results is a worse answer than the right ones and a much
        // better one than results for a different query.
        guard literals(in: expression) == [literal, literal] else {
            return .refused(.unrepresentable)
        }
        return .expression(expression)
    }

    /// Drive's two documented escapes. Backslash first, or the backslash introduced by the quote
    /// escape would itself be escaped a second time.
    public static func escape(_ literal: String) -> String {
        literal
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    /// The tokenizer, and the AC3 oracle: every quoted literal in an expression, unescaped, in
    /// order. Nil when the expression does not tokenize at all — an unterminated literal, or a
    /// trailing escape with nothing after it.
    public static func literals(in expression: String) -> [String]? {
        var found: [String] = []
        var characters = Array(expression)
        var index = 0
        while index < characters.count {
            guard characters[index] == "'" else {
                index += 1
                continue
            }
            index += 1
            var literal = ""
            var closed = false
            while index < characters.count {
                let character = characters[index]
                if character == "\\" {
                    guard index + 1 < characters.count else { return nil }
                    literal.append(characters[index + 1])
                    index += 2
                    continue
                }
                if character == "'" {
                    closed = true
                    index += 1
                    break
                }
                literal.append(character)
                index += 1
            }
            guard closed else { return nil }
            found.append(literal)
        }
        characters = []
        return found
    }

    /// What an expression *is*, structurally — so a test can assert the operator between the two
    /// `contains` clauses instead of asserting that three substrings are present somewhere.
    public struct Shape: Equatable, Sendable {
        public let nameLiteral: String
        public let fullTextLiteral: String
        /// `or` in the shipping form. `and` here is the silent-empty-search defect.
        public let joiningOperator: String
    }

    private static let literalPlaceholder = "\u{0}"
    private static let skeletonPrefix = "(name contains \u{0} "
    private static let skeletonSuffix = " fullText contains \u{0}) and trashed = false"

    /// Nil when the expression is not this grammar at all. A non-nil result means the two literals
    /// and the operator joining them are exactly what it reports.
    public static func shape(of expression: String) -> Shape? {
        guard let literals = literals(in: expression), literals.count == 2 else { return nil }

        // Replace each quoted literal with a placeholder, so the operator can be read off the
        // skeleton without the literal's own contents being able to impersonate one.
        var skeleton = ""
        var characters = Array(expression)
        var index = 0
        while index < characters.count {
            guard characters[index] == "'" else {
                skeleton.append(characters[index])
                index += 1
                continue
            }
            skeleton.append(literalPlaceholder)
            index += 1
            while index < characters.count {
                if characters[index] == "\\" {
                    index += 2
                    continue
                }
                if characters[index] == "'" {
                    index += 1
                    break
                }
                index += 1
            }
        }
        characters = []

        guard skeleton.hasPrefix(skeletonPrefix), skeleton.hasSuffix(skeletonSuffix) else {
            return nil
        }
        let joining = String(
            skeleton.dropFirst(skeletonPrefix.count).dropLast(skeletonSuffix.count)
        )
        guard !joining.isEmpty, !joining.contains(" ") else { return nil }
        return Shape(
            nameLiteral: literals[0],
            fullTextLiteral: literals[1],
            joiningOperator: joining
        )
    }
}
