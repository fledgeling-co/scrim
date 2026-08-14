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
        values[key] ?? key
    }

    public static func string(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: values[key] ?? key, arguments: arguments)
    }

    private static func load() -> [String: String] {
        guard let url = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings"),
            let data = try? Data(contentsOf: url),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = root["strings"] as? [String: Any]
        else { return [:] }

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
            return nil
        }
    }
}
