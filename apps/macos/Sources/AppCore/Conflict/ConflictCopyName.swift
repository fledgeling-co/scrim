import Foundation

/// Clauses 6, 6a and 7 — the conflict copy's name, as a pure function.
///
/// The shape is fixed by `finder-conflict-copy.html`:
/// `Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf`, sitting beside the untouched
/// original.
///
/// **The locale pin is not a nicety.** Without it, locale is a hidden fifth input: `d MMM` under
/// `fr_FR` renders `14 août`, so the function is not pure, AC3's literal expectation fails on any
/// non-English machine, and — worse — the same file conflicting on two differently-configured Macs
/// produces two different names for the same event. `en_US_POSIX` with the host's own time zone is
/// the standard fix, and the time zone stays local because the date the user reads has to be the
/// date they were working.
public enum ConflictCopyName {
    /// What a machine name that sanitises away to nothing becomes. A conflict copy still needs a
    /// name, and `this Mac` is what `DESIGN.md` calls the local machine everywhere else in the
    /// product's copy.
    public static let fallbackMachineName = "this Mac"

    /// Most filesystems and Drive itself accept far more than this on a single component; 255
    /// UTF-8 bytes is the conservative floor every path in play satisfies. A5's recovery — truncate
    /// the base from the middle, keep the suffix intact — is applied here rather than waiting for a
    /// rejection we cannot observe off a device.
    public static let maximumUTF8Bytes = 255

    /// `(originalName, machineName, date, disambiguator) → String`, and nothing else.
    public static func name(
        originalName: String,
        machineName: String,
        date: Date,
        disambiguator: Int? = nil,
        timeZone: TimeZone = .current
    ) -> String {
        let (stem, ext) = NameDisambiguator.split(originalName)
        let machine = sanitisedMachineName(machineName)
        let day = dayMonth(date, timeZone: timeZone)
        let counter = disambiguator.map { " \($0)" } ?? ""
        let suffix = " (conflicted copy — \(machine) — \(day)\(counter))"
        return truncating(stem: stem, suffix: suffix, ext: ext)
    }

    /// Clause 7 — the same name, made unique against the parent's existing children.
    ///
    /// The comparison is **case-insensitive**, using SCR-0005's own folding predicate rather than a
    /// second rule: File Provider compares names case-insensitively even on a case-sensitive
    /// volume, so a copy that differs from a sibling only in case would be reported as a
    /// `filenameCollision` rather than accepted.
    ///
    /// The date carries no year, so two conflicts on one file on the same calendar day of different
    /// years collide too and are separated by the same counter. That is accepted: the record
    /// (clause 14) carries the full timestamp.
    public static func uniqueName(
        originalName: String,
        machineName: String,
        date: Date,
        takenNames: [String],
        timeZone: TimeZone = .current
    ) -> String {
        let taken = Set(takenNames.map(NameDisambiguator.foldedKey))
        var disambiguator: Int?
        while true {
            let candidate = name(
                originalName: originalName,
                machineName: machineName,
                date: date,
                disambiguator: disambiguator,
                timeZone: timeZone
            )
            if !taken.contains(NameDisambiguator.foldedKey(candidate)) { return candidate }
            disambiguator = (disambiguator ?? 1) + 1
        }
    }

    // MARK: - Clause 6a

    /// A machine name is user-settable free text and arrives here unvalidated. A "pure function"
    /// that can emit `Luke/work.pdf` is a correctness bug rather than a naming preference: `/` is a
    /// path separator, `:` is one to the Finder layer, and a control character in a filename is a
    /// display hazard wherever the name is later echoed.
    public static func sanitisedMachineName(_ raw: String, maximumCharacters: Int = 64) -> String {
        var cleaned = ""
        for scalar in raw.unicodeScalars {
            if scalar == "/" || scalar == ":" || scalar == "\\" { continue }
            if CharacterSet.controlCharacters.contains(scalar) { continue }
            cleaned.unicodeScalars.append(scalar)
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count > maximumCharacters {
            cleaned = String(cleaned.prefix(maximumCharacters))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.isEmpty ? fallbackMachineName : cleaned
    }

    // MARK: - Clause 6's date

    /// `d MMM`, pinned. A formatter per call rather than a shared one: `DateFormatter` is not
    /// thread-safe and this is called from the extension's callbacks, and the cost is nothing
    /// against the Drive upload it precedes.
    public static func dayMonth(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMM"
        return formatter.string(from: date)
    }

    // MARK: - A5

    /// The suffix and the extension are preserved intact; the base loses its middle.
    ///
    /// Truncating the tail instead would make two long names that differ only near their end
    /// collide, which is exactly the situation a conflict copy is already in.
    static func truncating(stem: String, suffix: String, ext: String) -> String {
        let composed = stem + suffix + ext
        let overflow = composed.utf8.count - maximumUTF8Bytes
        guard overflow > 0 else { return composed }

        let ellipsis = "…"
        var budget = maximumUTF8Bytes - suffix.utf8.count - ext.utf8.count - ellipsis.utf8.count
        // A suffix and extension that on their own exhaust the budget leave nothing to keep; the
        // name is still emitted rather than dropped, because a long name is recoverable and a
        // missing conflict copy is not.
        if budget < 2 { budget = 2 }
        // Nothing left to cut — the overflow is the suffix, not the base. Emitting the composed
        // name is honest; halving a stem that already fits would repeat characters at the join.
        guard stem.utf8.count > budget else { return composed }

        let head = budget / 2
        let tail = budget - head
        let characters = Array(stem)
        var front = ""
        var back = ""
        for character in characters {
            if front.utf8.count + String(character).utf8.count > head { break }
            front.append(character)
        }
        for character in characters.reversed() {
            if back.utf8.count + String(character).utf8.count > tail { break }
            back.insert(character, at: back.startIndex)
        }
        return front + ellipsis + back + suffix + ext
    }
}
