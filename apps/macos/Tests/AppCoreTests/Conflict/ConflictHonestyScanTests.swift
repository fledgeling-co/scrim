import AppCore
import SyncStore
import XCTest

/// AC15 — clause 21's honesty gate, as a repo-wide scan rather than a review note.
///
/// **What it defends.** Drive documents no conditional write (`openai-gpt56.md` §1.12), so clause 1
/// is read-then-write detection with a residual race window (R1). Describing it as a
/// compare-and-swap in a comment, a log line or a marketing page would turn a bounded, honest
/// mechanism into a guarantee the product cannot keep — and R1 records Drive's own revision history
/// as *not* a reliable recovery path for large or frequently edited files.
///
/// AC12 covers user-facing strings only and cannot see a comment or a marketing page, which is why
/// this is a second gate rather than a widening of the first.
final class ConflictHonestyScanTests: XCTestCase {
    /// The claims, and the shapes each is usually written in.
    static let bannedPhrases = [
        "compare-and-swap",
        "compare and swap",
        "atomic update",
        "atomically update",
        "conditional write",
        "conditional update",
    ]

    /// Checked with word boundaries, because `CAS` is a substring of `case`, `cascade` and
    /// `staircase` — a naive `contains` here would fire on ordinary Swift and be suppressed within
    /// a week, and a lint that gets suppressed is not a lint.
    static let bannedAcronym = "CAS"

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Conflict
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .deletingLastPathComponent()  // apps
            .deletingLastPathComponent()  // repo root
    }

    /// Source, comments and log format strings of the conflict modules; the marketing feature table;
    /// and the public web copy. Exactly AC15's stated scope.
    private var scannedRoots: [URL] {
        [
            repositoryRoot.appendingPathComponent("apps/macos/Sources/AppCore/Conflict"),
            repositoryRoot.appendingPathComponent("apps/macos/Sources/AppUI/MenuBar"),
            repositoryRoot.appendingPathComponent("docs/MARKETING-FEATURES.md"),
            repositoryRoot.appendingPathComponent("apps/web/app"),
            repositoryRoot.appendingPathComponent("apps/web/components"),
        ]
    }

    private static let scannedExtensions: Set<String> = ["swift", "md", "ts", "tsx", "css"]

    private func scannableFiles() -> [URL] {
        var files: [URL] = []
        for root in scannedRoots {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
                continue
            }
            if !isDirectory.boolValue {
                files.append(root)
                continue
            }
            let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            while let url = walker?.nextObject() as? URL {
                guard Self.scannedExtensions.contains(url.pathExtension) else { continue }
                files.append(url)
            }
        }
        return files
    }

    static func findings(in text: String) -> [String] {
        var hits: [String] = []
        let lowered = text.lowercased()
        for phrase in bannedPhrases where lowered.contains(phrase) {
            hits.append(phrase)
        }
        // `\bCAS\b`, case-sensitive: the acronym is written in capitals wherever it is meant.
        if text.range(of: "\\b\(bannedAcronym)\\b", options: .regularExpression) != nil {
            hits.append(bannedAcronym)
        }
        return hits
    }

    // MARK: - The gate

    func testNoConflictSourceOrPublicClaimDescribesThisAsAConditionalWrite() throws {
        let files = scannableFiles()
        // **The positive control the house scans carry.** A scan that reads nothing reports a clean
        // tree, which is indistinguishable from a clean tree that was actually read.
        XCTAssertGreaterThan(
            files.count,
            5,
            "the scan found almost no files — the paths are wrong and the gate is inert"
        )
        XCTAssertTrue(
            files.contains { $0.lastPathComponent == "ConflictSequencer.swift" },
            "the conflict modules must be inside the scanned set"
        )

        var violations: [String] = []
        for url in files {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for hit in Self.findings(in: text) {
                violations.append("\(url.lastPathComponent): \(hit)")
            }
        }
        XCTAssertEqual(violations, [], violations.joined(separator: "\n"))
    }

    /// The lint's own control: it fires on each seeded claim, and does **not** fire on ordinary
    /// Swift that merely contains the letters.
    func testTheScanFiresOnEverySeededClaimAndOnNothingOrdinary() {
        for phrase in Self.bannedPhrases {
            XCTAssertEqual(
                Self.findings(in: "// this is a \(phrase) against Drive"),
                [phrase],
                phrase
            )
        }
        XCTAssertEqual(Self.findings(in: "we use CAS here"), ["CAS"])
        XCTAssertEqual(Self.findings(in: "Compare-And-Swap"), ["compare-and-swap"])

        for innocent in [
            "switch verdict { case .proceedNormally: break }",
            "a staircase of retries",
            "onDelete: .cascade",
            "Compare",
            "the casing of the name",
        ] {
            XCTAssertEqual(Self.findings(in: innocent), [], innocent)
        }
    }

    /// Clause 21 is about how the mechanism is *described*, and the description that matters most
    /// is the one on the type that implements it. This asserts the honest words are present rather
    /// than merely that the dishonest ones are absent — an empty comment passes the gate above.
    func testTheDetectionIsDescribedAsReadThenWriteWhereItIsImplemented() throws {
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "apps/macos/Sources/AppCore/Conflict/ConflictGate.swift"
            ),
            encoding: .utf8
        )
        XCTAssertTrue(
            source.contains("pre-commit read"),
            "the mechanism names itself as a read followed by a write"
        )
    }

    // MARK: - AC7 — disambiguation issues zero `files.update`

    /// Clause 12: disambiguation shall **never** rename the file in Drive. The strongest form of
    /// that assertion is structural rather than behavioural — the two types that do the work cannot
    /// issue a Drive write because neither can name one.
    ///
    /// *Passes while broken:* counting requests in one scenario. A scheme that renamed only on a
    /// three-way collision, or only on a second enumeration, would go green on a two-file fixture.
    /// A type that has no writer cannot write in any scenario.
    func testTheDisambiguationPathCannotIssueADriveWriteAtAll() throws {
        let files = [
            "apps/macos/Sources/AppCore/Enumeration/NameDisambiguator.swift",
            "apps/macos/Sources/AppCore/Enumeration/ChangeApplication.swift",
            "apps/macos/Sources/AppCore/Conflict/ConflictCopyName.swift",
        ]
        var scanned = 0
        for path in files {
            let source = try String(
                contentsOf: repositoryRoot.appendingPathComponent(path),
                encoding: .utf8
            )
            scanned += 1
            for writer in [
                "DriveWriting", "updateMetadata", "createMetadata", "uploadWholeFile",
                "startResumableSession", "deleteFile",
            ] {
                XCTAssertFalse(
                    source.contains(writer),
                    "\(path) names \(writer); clause 12 forbids a Drive write on this path"
                )
            }
        }
        XCTAssertEqual(scanned, files.count, "the scan read every file it claims to")
    }
}
