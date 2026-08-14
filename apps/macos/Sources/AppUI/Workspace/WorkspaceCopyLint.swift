import Foundation

/// The acceptance criterion's copy gate: **no string reachable from a Workspace-native item may
/// promise a local copy.**
///
/// **It bans the promise, not the word**, and that distinction is the whole design. An earlier
/// draft of this criterion banned the substring "offline", which would have made the shipped menu
/// fail its own lint — clause 13 shows Keep Offline on a Workspace-only selection precisely so the
/// product can explain itself. The same trap sits under "download": *"A Google Doc has no file to
/// download"* is the truest sentence in the feature, and a substring ban would delete it.
///
/// So a string is a violation when it contains a promise term **and** the sentence carrying that
/// term has no negation before it. That is a narrow rule with a real failure mode on both sides,
/// which is what makes it a gate rather than a formality — `WorkspaceDocsCopyTests` drives it with
/// strings that must fail as well as the catalogue that must pass.
public enum WorkspaceCopyLint {
    /// Claims about a Workspace item that cannot be true. `DESIGN.md`: the interface must never
    /// imply "that a Google Doc is a file you can edit offline".
    public static let promiseTerms = [
        // "work offline" rather than "works offline", so it catches both conjugations.
        "download", "available offline", "work offline", "edit locally", "edit it offline",
        "offline copy", "keep a copy on this mac",
    ]

    /// Whatever turns the claim into its denial. Written with trailing spaces where the bare form
    /// is a prefix of an ordinary word — "no " must not match "nothing", or the lint would pass
    /// anything with the word "nothing" in it.
    public static let negations = [
        "no ", "not ", "never", "won't", "will not", "cannot", "can't", "isn't", "does not",
        "doesn't", "instead of", "rather than", "without",
    ]

    /// Action names that are allowed verbatim wherever they appear.
    ///
    /// "Keep Offline" is here by name because clause 13 ships it on a Workspace selection so
    /// SCR-0010 R11 can explain it. It is not in `promiseTerms` at all — it names an action, not
    /// a state — and it is listed anyway so the intent is on the page rather than in the absence
    /// of an entry.
    public static let allowedActionNames = ["keep offline", "export copy"]

    public struct Violation: Equatable, CustomStringConvertible {
        public let name: String
        public let value: String
        public let term: String

        public var description: String { "\(name) promises “\(term)”: \(value)" }
    }

    public static func violations(in strings: [(name: String, value: String)]) -> [Violation] {
        strings.compactMap { entry -> Violation? in
            guard let term = offendingTerm(in: entry.value) else { return nil }
            return Violation(name: entry.name, value: entry.value, term: term)
        }
    }

    /// The first promise this string makes without denying it, or nil.
    ///
    /// Matching is case-insensitive but the **original case is kept**, because one distinction
    /// depends on it: capital-D "Downloads" is the macOS folder, a place a file goes, while
    /// lowercase "download" is the verb this feature must never use about a Google Doc. Losing
    /// the case would make "Downloads is the default" a violation, and the fix a reader would
    /// reach for is deleting the sentence that tells them where their export went.
    public static func offendingTerm(in value: String) -> String? {
        for sentence in sentences(of: value) {
            let lowered = sentence.lowercased()
            for term in promiseTerms {
                guard let range = lowered.range(of: term) else { continue }
                if isNamedFolder(term: term, sentence: sentence, lowered: lowered, at: range) {
                    continue
                }
                let preceding = String(lowered[lowered.startIndex..<range.lowerBound])
                if negations.contains(where: preceding.contains) { continue }
                if allowedActionNames.contains(where: lowered.contains) { continue }
                return term
            }
        }
        return nil
    }

    /// True when the match is the capitalised folder name rather than the verb.
    static func isNamedFolder(
        term: String,
        sentence: String,
        lowered: String,
        at range: Range<String.Index>
    ) -> Bool {
        guard term == "download" else { return false }
        let offset = lowered.distance(from: lowered.startIndex, to: range.lowerBound)
        guard offset < sentence.count else { return false }
        let start = sentence.index(sentence.startIndex, offsetBy: offset)
        return sentence[start...].hasPrefix("Downloads")
    }

    /// Sentence-scoped, not string-scoped. A negation three sentences away does not deny a promise
    /// — "Scrim never deletes anything. Download the document to this Mac." is two claims and only
    /// one of them is true.
    static func sentences(of text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ".!?;\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
