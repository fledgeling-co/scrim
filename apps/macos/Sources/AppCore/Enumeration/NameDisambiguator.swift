import Foundation

/// Clause 6 — deterministic disambiguation of siblings whose names differ only by case.
///
/// Drive permits `Report.pdf` and `report.pdf` in one folder; File Provider compares names
/// case-insensitively **even on a case-sensitive volume**, and raises `filenameCollision` if two
/// siblings collide. So the enumerator has to rename one of them, and whatever it emits becomes
/// the name people and their tools reference — changing the scheme later renames files under
/// them. That is why the scheme is pinned here rather than deferred.
///
/// The scheme: within a parent, order the colliding siblings by **ascending Drive `fileId`,
/// byte-wise**; the first keeps its name, and each subsequent one becomes `<stem> (2)<ext>`,
/// `<stem> (3)<ext>`, … The ordering key is the `fileId` — never `createdTime`, never enumeration
/// order — because the `fileId` is the one input that is identical on every run and every
/// machine.
///
/// One thing the naive version gets wrong and this one does not: a generated name can collide
/// with a **real** sibling. A folder holding `Report.pdf`, `report.pdf` and a genuine
/// `Report (2).pdf` would have the second file renamed onto the third. Every generated candidate
/// is therefore checked against the whole parent's taken-name set, including names generated
/// earlier in the same pass, and the counter advances until it lands somewhere free.
public enum NameDisambiguator {
    public struct Sibling: Sendable, Equatable {
        public let fileId: String
        public let name: String

        public init(fileId: String, name: String) {
            self.fileId = fileId
            self.name = name
        }
    }

    /// The comparison File Provider makes. Case folding is locale-independent (`locale: nil`) and
    /// the string is canonically precomposed first, because APFS normalises and two spellings of
    /// the same accented name would otherwise be treated as distinct here and identical there.
    public static func foldedKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    /// `fileId` → emitted filename, for every sibling in one parent.
    public static func assign(_ siblings: [Sibling]) -> [String: String] {
        // Deterministic input order regardless of how the caller enumerated them.
        let ordered = siblings.sorted { ByteWiseOrder.lessThan($0.fileId, $1.fileId) }

        var groups: [String: [Sibling]] = [:]
        for sibling in ordered {
            groups[foldedKey(sibling.name), default: []].append(sibling)
        }

        var assignments: [String: String] = [:]
        var taken: Set<String> = []

        // The keeper of every group claims its name first, so a later group's generated candidate
        // cannot be handed a name a real file is about to take.
        for (_, group) in groups {
            guard let keeper = group.first else { continue }
            assignments[keeper.fileId] = keeper.name
            taken.insert(foldedKey(keeper.name))
        }

        // Groups are walked in a fixed order so two runs generate the same names even when two
        // different groups compete for the same candidate.
        for key in groups.keys.sorted(by: ByteWiseOrder.lessThan) {
            guard let group = groups[key], group.count > 1 else { continue }
            for sibling in group.dropFirst() {
                let (stem, ext) = split(sibling.name)
                var suffix = 2
                var candidate = "\(stem) (\(suffix))\(ext)"
                while taken.contains(foldedKey(candidate)) {
                    suffix += 1
                    candidate = "\(stem) (\(suffix))\(ext)"
                }
                assignments[sibling.fileId] = candidate
                taken.insert(foldedKey(candidate))
            }
        }

        return assignments
    }

    /// Splits at the **last** dot, and never at position zero: `.gitignore` is a stem with no
    /// extension, not an empty stem, and `archive.tar.gz` keeps `.gz`.
    static func split(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else {
            return (name, "")
        }
        return (String(name[name.startIndex..<dot]), String(name[dot...]))
    }
}

/// Clause 7 — a file with several parents is emitted under exactly one of them.
///
/// The choice is the **lowest-sorting parent id, byte-wise**, and it has to be a pure function of
/// the parent set: a canonical parent derived from enumeration order or from `createdTime` makes
/// the item move between folders on successive enumerations, which is the oscillation named in
/// the spec's Risks.
///
/// The research recommends canonical parent *plus symlinks for the remainder*; the symlink half is
/// deliberately not taken here, so a legacy multi-parent file is reachable from exactly one place.
public enum CanonicalParent {
    public static func choose(from parents: [String]) -> String? {
        parents.min(by: ByteWiseOrder.lessThan)
    }
}
