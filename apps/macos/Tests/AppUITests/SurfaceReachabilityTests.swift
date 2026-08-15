import Foundation
import XCTest

/// Every public surface is either shown by something, or listed as not shown.
///
/// `AppCompositionTests.ReachabilityTests` does this for `public actor` declarations and cannot see
/// a **view**: a `View` is a struct, so an unreachable one is invisible to a gate that scans for
/// actors. That is not hypothetical — `AdvancedSettingsView` was found by hand, and looking properly
/// afterwards found **fifteen** public views that nothing in `Sources/` constructs, including three
/// whole Settings panes, the Remove Account dialog and all four of SCR-0018's cause surfaces.
///
/// A view nothing builds is the same defect SCR-0020 exists to fix, one layer up: it compiles, it
/// has tests, its copy is linted, and a person can never see it. The tests below cannot tell
/// whether a surface is *good*, only whether anything can show it — which is the question that was
/// never being asked.
final class SurfaceReachabilityTests: XCTestCase {
    private static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // AppUITests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .deletingLastPathComponent()  // apps
            .deletingLastPathComponent()  // repo root
    }

    /// Public views that nothing constructs, each with what it is waiting on.
    ///
    /// Explicit rather than derived, so it can only shrink by someone deleting a line, and a
    /// sixteenth fails `testNoUnlistedSurfaceIsUnreachable` rather than quietly joining a category.
    /// Each of these is a feature to finish, not a wiring line: they need data, a preference or a
    /// coordinator that does not exist yet.
    static let knownUnreachable: Set<String> = [
        // The Settings window contains only `AuthSurface`. These three panes are the rest of it.
        "AccountsSettingsView",
        "AdvancedSettingsView",
        "WorkspaceDocsSettingsView",
        // Reached from `AdvancedSettingsView`, so unreachable for the same reason, and blocked
        // besides on there being no production `RebuildConditionProbing` at all.
        "RebuildConfirmationView",
        // SCR-0018's four cause surfaces. The menu bar groups error rows with `AttentionGrouping`;
        // nothing presents the per-cause surface that explains one.
        "AutomaticEvictionSurface",
        "DriveFullSurface",
        "OfflineSurface",
        "RateLimitedSurface",
        "SyncChecklistView",
        // SCR-0016's result surfaces: the engine reports a count and a blocker list, and nothing
        // draws the report.
        "EvictionResultView",
        "PinnedExceedsCeilingView",
        // SCR-0011's export accessory and its explanation.
        "ExportCopyAccessoryView",
        "KeepOfflineExplanationView",
        // The remove-account flow, and the row it draws.
        "RemoveAccountDialog",
        "PreservedLocationRow",
    ]

    // MARK: - The assertions

    func testNoUnlistedSurfaceIsUnreachable() throws {
        let unreachable = try Self.unreachableSurfaces()
        XCTAssertTrue(
            unreachable.subtracting(Self.knownUnreachable).isEmpty,
            """
            these public views are constructed nowhere in `Sources/` and are not on the known list: \
            \(unreachable.subtracting(Self.knownUnreachable).sorted()). A surface nothing builds \
            compiles, tests and lints exactly like one that ships, and a person can never see it.
            """
        )
    }

    /// The list cannot rot. Anything on it that has since been wired up must come off, or the list
    /// slowly becomes a description of the past that suppresses real findings.
    func testTheKnownListHasNoSurfaceThatIsNowReachable() throws {
        let unreachable = try Self.unreachableSurfaces()
        XCTAssertTrue(
            Self.knownUnreachable.subtracting(unreachable).isEmpty,
            """
            these are listed as unreachable but something now constructs them: \
            \(Self.knownUnreachable.subtracting(unreachable).sorted()). Delete them from the list.
            """
        )
    }

    /// The positive control. A scan that silently found nothing would make both assertions above
    /// pass forever, which is the failure mode every gate in this project has been written against.
    func testTheScanSeesTheSurfacesThatAreActuallyShown() throws {
        let all = try Self.publicViews()
        XCTAssertGreaterThan(all.count, 30, "the view scan found almost nothing")
        for shown in ["MenuBarPopover", "AuthSurface", "TransfersWindow", "StatusItemGlyph"] {
            XCTAssertTrue(all.contains(shown), "\(shown) is not in the scanned set")
            XCTAssertFalse(
                try Self.unreachableSurfaces().contains(shown),
                "\(shown) ships and must not read as unreachable"
            )
        }
    }

    // MARK: - The scan

    static func publicViews() throws -> Set<String> {
        var found: Set<String> = []
        let declaration = try NSRegularExpression(
            pattern: #"^public struct ([A-Za-z_][A-Za-z0-9_]*)\s*(?:<[^>]*>)?\s*:\s*View"#,
            options: [.anchorsMatchLines]
        )
        for file in swiftFiles(under: "apps/macos/Sources/AppUI") {
            let text = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in declaration.matches(in: text, range: range) {
                if let r = Range(match.range(at: 1), in: text) { found.insert(String(text[r])) }
            }
        }
        return found
    }

    /// Memoised. The naive form re-read every source file once per view and took 92 seconds for
    /// three assertions, which is how a gate comes to be skipped or deleted rather than fixed.
    private static var cachedUnreachable: Set<String>?

    static func unreachableSurfaces() throws -> Set<String> {
        if let cachedUnreachable { return cachedUnreachable }
        let views = try publicViews()
        // One pass over the sources, reduced to the set of names anything constructs, rather than
        // a scan per view.
        var constructed: Set<String> = []
        let call = try NSRegularExpression(pattern: #"\b([A-Z][A-Za-z0-9_]*)\s*\("#)
        for file in swiftFiles(under: "apps/macos/Sources") {
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("public struct"), !trimmed.hasPrefix("struct"),
                    !trimmed.hasPrefix("//"), !trimmed.hasPrefix("///")
                else { continue }
                let text = String(line)
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                for m in call.matches(in: text, range: range) {
                    if let r = Range(m.range(at: 1), in: text) { constructed.insert(String(text[r])) }
                }
            }
        }
        let result = views.subtracting(constructed)
        cachedUnreachable = result
        return result
    }

    private static func swiftFiles(under relative: String) -> [URL] {
        let root = repositoryRoot.appendingPathComponent(relative, isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }
}
