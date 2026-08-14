import Foundation
import XCTest

@testable import AppUI

/// The acceptance criterion's copy gate, over the file set the plan names: this feature's string
/// constants, the `workspace.*` entries in the String Catalog, and the `Info.plist` UTI
/// descriptions and action names.
///
/// **The denylist bans the promise, not the word.** The spec already corrected one draft that
/// banned the substring "offline" — which would have made the shipped menu fail its own lint,
/// because clause 13 shows Keep Offline on a Workspace-only selection so the product can explain
/// itself. "download" carries the same trap: *"A Google Doc has no file to download"* is the
/// truest sentence in the feature.
final class WorkspaceDocsCopyTests: XCTestCase {
    private var macosDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Workspace
            .deletingLastPathComponent()  // AppUITests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
    }

    // MARK: - The lint itself

    /// **The positive control on the matcher**, first, because a lint that matches nothing reports
    /// a clean tree. Each of these is a sentence this feature must never ship.
    func testTheLintCatchesThePromisesItExistsToCatch() {
        let mustFail = [
            "Download this Google Doc to your Mac.",
            "Keep this document available offline.",
            "You can edit locally and Scrim will sync it back.",
            "Scrim keeps an offline copy of every Doc.",
            "Docs work offline once they are pinned.",
            // A negation in a *different* sentence does not deny this one.
            "Scrim never deletes anything. Download the document to this Mac.",
        ]
        for candidate in mustFail {
            XCTAssertNotNil(
                WorkspaceCopyLint.offendingTerm(in: candidate),
                "the lint let a promise through: \(candidate)"
            )
        }

        let mustPass = [
            "A Google Doc has no file to download.",
            "Docs, Sheets and Slides are not available offline — they live in Drive.",
            "Scrim will not download a Google Doc, because there is nothing to download.",
            "Keep Offline",
            "Export Copy…",
            "The copy is a snapshot. Editing it does not change the document in Drive.",
            // Capital-D Downloads is the folder, not the verb. Losing that distinction would make
            // the sentence telling a user where their export went a lint violation.
            "Choose where to put the copy. Downloads is the default.",
        ]
        for candidate in mustPass {
            XCTAssertNil(
                WorkspaceCopyLint.offendingTerm(in: candidate),
                "the lint rejected a true sentence: \(candidate)"
            )
        }
    }

    // MARK: - The audited set

    /// Every string this feature ships passes, and the audited list is **complete**.
    ///
    /// The completeness half is what stops the lint quietly shrinking: a constant added to
    /// `WorkspaceDocsCopy` and left out of `auditedStrings` would never be scanned, and a gate
    /// that skips whatever was added last is not a gate.
    func testEveryShippedStringIsAuditedAndClean() throws {
        XCTAssertTrue(
            WorkspaceCopyLint.violations(in: WorkspaceDocsCopy.auditedStrings).isEmpty,
            "\(WorkspaceCopyLint.violations(in: WorkspaceDocsCopy.auditedStrings))"
        )
        XCTAssertGreaterThanOrEqual(
            WorkspaceDocsCopy.auditedStrings.count,
            18,
            "the audited set is smaller than the copy this feature ships"
        )

        let source = try String(
            contentsOf: macosDirectory
                .appendingPathComponent("Sources/AppUI/Workspace/WorkspaceDocsCopy.swift"),
            encoding: .utf8
        )
        let declared = Self.publicStaticNames(in: source)
        XCTAssertGreaterThanOrEqual(declared.count, 18, "the source scan found nothing to check")

        let audited = Set(WorkspaceDocsCopy.auditedStrings.map(\.name))
        let missing = declared.subtracting(audited).subtracting(["auditedStrings"])
        XCTAssertTrue(
            missing.isEmpty,
            "these strings ship but are never linted: \(missing.sorted().joined(separator: ", "))"
        )
    }

    /// Every `public static let <name>` and `public static func <name>` in the file, by name.
    static func publicStaticNames(in source: String) -> Set<String> {
        var names: Set<String> = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            for keyword in ["public static let ", "public static func "] {
                guard trimmed.hasPrefix(keyword) else { continue }
                let rest = trimmed.dropFirst(keyword.count)
                let name = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                if !name.isEmpty { names.insert(String(name)) }
            }
        }
        return names
    }

    // MARK: - The catalogue and the plist

    /// The `workspace.*` entries in the String Catalog, with the positive control
    /// `docs/TESTING.md` requires: SwiftPM ships an `.xcstrings` uncompiled, so a loader that
    /// found nothing would resolve every key to itself and the lint would scan key names.
    func testTheStringCatalogueEntriesLoadAndAreClean() {
        let workspaceKeys = StringCatalog.values.keys.filter { $0.hasPrefix("workspace.") }.sorted()
        XCTAssertGreaterThanOrEqual(
            workspaceKeys.count,
            9,
            "the catalogue was not parsed — every key would resolve to itself"
        )
        XCTAssertNotEqual(
            StringCatalog.string("workspace.keepOffline.title"),
            "workspace.keepOffline.title",
            "the positive control: a key resolving to itself means the catalogue was not read"
        )

        let entries = workspaceKeys.map { (name: $0, value: StringCatalog.string($0)) }
        XCTAssertTrue(
            WorkspaceCopyLint.violations(in: entries).isEmpty,
            "\(WorkspaceCopyLint.violations(in: entries))"
        )
    }

    /// Clause 5's UTI descriptions go through the same lint as everything else — they are the
    /// strings Finder's Kind column shows.
    func testThePlistDescriptionsAndActionNamesAreClean() throws {
        let data = try Data(
            contentsOf: macosDirectory.appendingPathComponent("Signing/Info-App.plist")
        )
        let plist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        let declarations = try XCTUnwrap(plist["UTImportedTypeDeclarations"] as? [[String: Any]])
        let entries = declarations.compactMap { declaration -> (name: String, value: String)? in
            guard
                let identifier = declaration["UTTypeIdentifier"] as? String,
                let description = declaration["UTTypeDescription"] as? String
            else { return nil }
            return (name: identifier, value: description)
        }
        XCTAssertEqual(entries.count, 5, "the plist scan read nothing")
        XCTAssertTrue(WorkspaceCopyLint.violations(in: entries).isEmpty)
        XCTAssertNil(WorkspaceCopyLint.offendingTerm(in: WorkspaceDocsCopy.exportActionName))
    }

    // MARK: - The mocks

    /// `DESIGN.md`'s rule, on the surface a user actually reads: the Settings pane says what these
    /// items are and states the cap, and the export sheet says the copy is a snapshot.
    func testTheSettingsAndSheetCopySayTheThingsTheClausesRequire() {
        XCTAssertTrue(WorkspaceDocsCopy.ceilingHint.contains("snapshot"))
        XCTAssertTrue(WorkspaceDocsCopy.exportSnapshotHint.contains("snapshot"))
        XCTAssertTrue(
            WorkspaceDocsCopy.exportSnapshotHint.contains("does not change the document in Drive"),
            "clause 21"
        )
        XCTAssertTrue(WorkspaceDocsCopy.ceilingLabel.contains("10 MB"), "clause 25")
        XCTAssertTrue(WorkspaceDocsCopy.exportCeilingNote.contains("10 MB"), "clause 18")
        // Clause 18 — the specific message, never the generic transfer error, and it says the
        // browser link still works.
        XCTAssertTrue(WorkspaceDocsCopy.exportTooLarge.contains("10 MB"))
        XCTAssertTrue(WorkspaceDocsCopy.exportTooLarge.contains("browser link still works"))
        // Q3 — the copy lands where the user chooses, defaulting to Downloads, and the old
        // "beside the original" wording is gone.
        XCTAssertTrue(WorkspaceDocsCopy.exportDestinationHint.contains("Downloads"))
        XCTAssertFalse(
            WorkspaceDocsCopy.auditedStrings.contains { $0.value.contains("beside the original") }
        )
        // The size, labelled as Drive's size rather than as a pre-flight against the cap.
        XCTAssertTrue(WorkspaceDocsCopy.driveSizeNote("1.4 MB").contains("Drive lists"))
    }
}
