import Foundation
import XCTest

@testable import AppCore

/// AC2, AC3 and the refusals behind AC8.
///
/// This is the second-most-consequential file in the feature and the one whose failure is entirely
/// silent: a wrong boolean, a dropped quote or an over-eager refusal all present as "Drive had no
/// matches", which is also what a correct search of an empty Drive looks like.
final class SearchQueryTests: XCTestCase {
    // MARK: - AC2 — the boolean, asserted rather than implied

    func testTheEmittedExpressionUnionsNameAndFullTextAndExcludesTrash() {
        XCTAssertEqual(
            SearchQuery.translate("report q3").expressionValue,
            "(name contains 'report q3' or fullText contains 'report q3') and trashed = false"
        )
    }

    func testTheTwoContainsClausesAreJoinedByOrAndTheCheckerCanTellTheDifference() {
        let expression = try? XCTUnwrap(SearchQuery.translate("report q3").expressionValue)
        let shape = SearchQuery.shape(of: expression ?? "")
        XCTAssertEqual(
            shape?.joiningOperator,
            "or",
            """
            The AND form is a silent empty search for every file matching only one side — most of \
            them, since `name contains` matches the name token and `fullText contains` the body. A \
            criterion phrased as "contains a name match, a full-text match and a non-trashed \
            constraint" is satisfied by both forms, which is why the operator is asserted.
            """
        )
        XCTAssertEqual(shape?.nameLiteral, "report q3")
        XCTAssertEqual(shape?.fullTextLiteral, "report q3")

        // The control. The defect form is a real string, and the checker must report it as `and`
        // — otherwise the assertion above passes on an implementation that emits either.
        let andForm =
            "(name contains 'report q3' and fullText contains 'report q3') and trashed = false"
        XCTAssertEqual(
            SearchQuery.shape(of: andForm)?.joiningOperator,
            "and",
            "the shape checker must be able to fail; if it read every expression as `or` it would prove nothing"
        )
    }

    func testAnExpressionWithoutTheNonTrashedConstraintIsNotThisGrammar() {
        XCTAssertNil(
            SearchQuery.shape(of: "(name contains 'a' or fullText contains 'a')"),
            "`files.list` returns all files by default, including trashed ones, so the constraint is load-bearing"
        )
        XCTAssertNil(SearchQuery.shape(of: "name contains 'a' and trashed = false"))
    }

    // MARK: - AC3 — the round trip

    func testTheAwkwardQueryRoundTripsToTheIdenticalString() throws {
        let query = #"it's a "test" \ file"#
        let expression = try XCTUnwrap(SearchQuery.translate(query).expressionValue)
        XCTAssertEqual(
            SearchQuery.literals(in: expression),
            [query, query],
            """
            The emitted expression, read back by the translator's own tokenizer, must be exactly \
            what the user typed. A translator that silently dropped every query containing a quote \
            would pass a "never emits an unescaped q=" assertion while finding nothing.
            """
        )
        XCTAssertTrue(
            expression.contains(#"it\'s a "test" \\ file"#),
            "the two characters Drive documents as needing escapes are the two that are escaped"
        )
    }

    func testAFuzzSetEitherRoundTripsOrRefusesToZeroResults() {
        let queries = [
            "abc",
            "a'b'c",
            #"a\b\c"#,
            #"\\\\"#,
            "'''",
            #"'\"#,
            "quarterly report — final (v2)",
            "日本語のファイル",
            "emoji 🙂 name",
            String(repeating: "x", count: 500),
            "  padded query  ",
            "a\u{0}b",
            "line\nbreak",
            "tab\there",
            "",
            "ab",
        ]
        for query in queries {
            switch SearchQuery.translate(query) {
            case let .expression(expression):
                let literal = SearchQuery.normalise(query)
                XCTAssertEqual(
                    SearchQuery.literals(in: expression),
                    [literal, literal],
                    "«\(query)» produced an expression that does not read back as itself"
                )
                XCTAssertNotNil(
                    SearchQuery.shape(of: expression),
                    "«\(query)» produced something that is not this grammar"
                )
            case .refused:
                // A refusal is a legitimate answer — zero results — and is never an expression
                // that means something other than what the user typed.
                continue
            }
        }
    }

    func testTheRoundTripIsCheckedOverEveryEmittedExpressionRatherThanACharacterDenylist() {
        // Both of these contain the characters Drive documents as special, and both must survive
        // rather than be refused for containing them: the refusal is decided by the round trip.
        XCTAssertNotNil(SearchQuery.translate(#"back\slash"#).expressionValue)
        XCTAssertNotNil(SearchQuery.translate("apostrophe's").expressionValue)
    }

    // MARK: - R7 / AC8 — the refusals

    func testAQueryBelowTheMinimumLengthIsRefusedAsTooShort() {
        XCTAssertEqual(SearchQuery.translate(""), .refused(.tooShort))
        XCTAssertEqual(SearchQuery.translate("a"), .refused(.tooShort))
        XCTAssertEqual(SearchQuery.translate("ab"), .refused(.tooShort))
        XCTAssertEqual(SearchQuery.translate("   "), .refused(.tooShort))
        XCTAssertNotNil(
            SearchQuery.translate("abc").expressionValue,
            "three characters is the boundary, and it is inclusive"
        )
    }

    func testControlCharactersAreRefusedRatherThanEscapedIntoAGrammarThatDoesNotDefineThem() {
        XCTAssertEqual(SearchQuery.translate("a\u{0}bc"), .refused(.unrepresentable))
        XCTAssertEqual(SearchQuery.translate("ab\u{7}c"), .refused(.unrepresentable))
    }

    // MARK: - The tokenizer itself

    func testTheTokenizerRejectsAnUnterminatedLiteral() {
        XCTAssertNil(SearchQuery.literals(in: "name contains 'unterminated"))
        XCTAssertNil(
            SearchQuery.literals(in: #"name contains 'trailing escape\"#),
            "a trailing backslash consumes the closing quote and leaves the literal open"
        )
    }

    func testTheTokenizerUnescapesBothDocumentedEscapes() {
        XCTAssertEqual(SearchQuery.literals(in: #"'a\'b'"#), ["a'b"])
        XCTAssertEqual(SearchQuery.literals(in: #"'a\\b'"#), [#"a\b"#])
        XCTAssertEqual(SearchQuery.literals(in: "no literals here"), [])
    }

    func testEscapingIsBackslashFirstSoTheQuoteEscapeIsNotEscapedTwice() {
        XCTAssertEqual(SearchQuery.escape(#"a\'b"#), #"a\\\'b"#)
        XCTAssertEqual(SearchQuery.literals(in: "'\(SearchQuery.escape(#"a\'b"#))'"), [#"a\'b"#])
    }
}
