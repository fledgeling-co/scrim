import Foundation

/// Reads `Resources/Localizable.xcstrings` — the String Catalog clause 27 requires — at runtime.
///
/// **Why a loader rather than `String(localized:)`.** Measured on this toolchain (Swift 6.3.3,
/// 2026-08-15): SwiftPM copies an `.xcstrings` into the resource bundle verbatim and does not
/// compile it into `.strings`, so `String(localized:bundle: .module)` resolves every key to
/// itself under `swift test`. Resolving through the file keeps one artefact for the app and the
/// gate, and makes a missing key visible (it comes back as its own key, which
/// `MenuBarCopyTests` fails on) rather than silently shipping a key as UI text.
public enum StringCatalog {
    /// Key → English value. Parsed once.
    public static let values: [String: String] = load()

    /// The catalog resolved, with `key` returned unchanged when it is absent — the state the
    /// positive control in `MenuBarCopyTests` exists to detect.
    public static func string(_ key: String) -> String {
        if let val = values[key] { return val }
        let fallback = Bundle.module.localizedString(forKey: key, value: key, table: "Localizable")
        return fallback
    }

    public static func string(_ key: String, _ arguments: CVarArg...) -> String {
        let format = values[key] ?? Bundle.module.localizedString(forKey: key, value: key, table: "Localizable")
        return String(format: format, arguments: arguments)
    }

    private static func load() -> [String: String] {
        if let url = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings"),
            let data = try? Data(contentsOf: url),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = root["strings"] as? [String: Any]
        {
            var values: [String: String] = [:]
            for (key, entry) in strings {
                guard let entry = entry as? [String: Any],
                    let localizations = entry["localizations"] as? [String: Any],
                    let english = localizations["en"] as? [String: Any],
                    let unit = english["stringUnit"] as? [String: Any],
                    let value = unit["value"] as? String
                else { continue }
                values[key] = value
            }
            return values
        }

        if let url = Bundle.module.url(forResource: "Localizable", withExtension: "strings", subdirectory: "en.lproj")
            ?? Bundle.module.url(forResource: "Localizable", withExtension: "strings"),
           let data = try? Data(contentsOf: url),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
        {
            return plist
        }

        return [:]
    }
}

/// AC16 — a substring guard over the catalog.
///
/// This catches regression and nothing more: a claim that no copy *implies* quitting stops sync is
/// a `design-review` judgement recorded there, not something a substring can decide.
public enum CopyLint {
    /// A string that pairs one of these with one of `syncVerbs` claims the app has to be running
    /// for sync to happen. It does not (`DESIGN.md`, clause 2, clause 25).
    public static let quitTerms = ["quit", "quitting", "close the app", "turn off"]
    public static let syncTerms = ["sync", "syncing", "transfer", "upload", "download"]
    /// Clause 25 — Free Up Space and Keep Offline are not opposites and must never be styled as a
    /// pair. Eviction recurses in one call; filling is a tracked commitment with progress and
    /// durable resume.
    public static let evictionTerm = "free up space"
    public static let pinningTerms = ["keep offline", "make available offline"]

    /// SCR-0017 AC12 — nothing on a conflict surface may state or imply that choosing resolved the
    /// conflict by discarding a version. `DESIGN.md`: "Both versions survive; the user deletes one."
    ///
    /// **Phrases, not words.** A bare "resolved" or "replaced" would fire on ordinary copy that has
    /// nothing to do with a conflict, and a lint that has to be suppressed stops being read. Each
    /// entry here is a claim rather than a vocabulary item.
    ///
    /// It runs over `Localizable.xcstrings` **values** only, which is what keeps clause 15's own
    /// required call — `signalErrorResolved(_:)` — out of scope by construction rather than by an
    /// allowlist that would have to be maintained.
    public static let preservationClaims = [
        "conflict resolved",
        "resolved the conflict",
        "resolved this conflict",
        "was discarded",
        "were discarded",
        "we discarded",
        "overwrote",
        "replaced your version",
        "replaced their version",
        "chose the",
        "picked the newer",
        "kept only",
    ]

    /// `overwritten` is the one word this surface has to be able to say, because the sentence the
    /// whole feature exists to write is "Nothing was overwritten". So it is banned **affirmatively**
    /// and cleared by a negation: a lint that fired on its own product promise is a lint that gets
    /// suppressed, and a suppressed lint stops being read.
    public static let overwriteClaim = "overwritten"
    public static let overwriteNegations = ["nothing was overwritten", "not overwritten", "never overwritten", "nothing is overwritten"]

    /// A button that says nothing about what it does. `DESIGN.md`: buttons say the outcome.
    ///
    /// Scoped to keys that name an action, because a bare `ok` is a perfectly good **state** word —
    /// the sync checklist uses one — and a rule that could not tell the two apart would have to be
    /// exempted rather than obeyed.
    public static let emptyButtonLabels = ["ok", "okay"]
    public static let actionKeyMarkers = [".action.", ".button", "action."]

    public struct Violation: Equatable, CustomStringConvertible {
        public let key: String
        public let value: String
        public let rule: String

        public var description: String { "\(key) [\(rule)]: \(value)" }
    }

    public static func violations(in catalog: [String: String]) -> [Violation] {
        catalog.keys.sorted().compactMap { key -> Violation? in
            guard let value = catalog[key] else { return nil }
            let text = value.lowercased()
            if quitTerms.contains(where: text.contains), syncTerms.contains(where: text.contains) {
                return Violation(key: key, value: value, rule: "implies quitting stops sync")
            }
            if text.contains(evictionTerm), pinningTerms.contains(where: text.contains) {
                return Violation(
                    key: key,
                    value: value,
                    rule: "styles Free Up Space and Keep Offline as a pair"
                )
            }
            if let claim = preservationClaims.first(where: text.contains) {
                return Violation(
                    key: key,
                    value: value,
                    rule: "claims a version was chosen or lost (\(claim))"
                )
            }
            if text.contains(overwriteClaim), !overwriteNegations.contains(where: text.contains) {
                return Violation(
                    key: key,
                    value: value,
                    rule: "says something was overwritten without denying it"
                )
            }
            let isActionKey = actionKeyMarkers.contains { key.lowercased().contains($0) }
            if isActionKey,
                emptyButtonLabels.contains(
                    text.trimmingCharacters(
                        in: .whitespacesAndNewlines.union(.punctuationCharacters)
                    )
                )
            {
                return Violation(key: key, value: value, rule: "a button that names no outcome")
            }
            return nil
        }
    }
}
