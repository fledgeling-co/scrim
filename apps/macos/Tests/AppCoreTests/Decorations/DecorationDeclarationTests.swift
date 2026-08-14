import Foundation
import XCTest

@testable import AppCore

/// **AC5** — the declaration half of the feature, asserted against the files that actually ship.
///
/// This is the only part of SCR-0009 whose failure mode is silent: a malformed UTI, or a correct
/// one declared in the wrong bundle, produces no badge and no error, at runtime, on a device,
/// months later (spec R4). Nothing in the resolver's test suite can see it.
///
/// Three assertions carry the weight, and two of them are the ones a bundle-agnostic parse would
/// have missed:
///
/// - the decorations and the UTIs are in the **extension's** plist;
/// - `project.yml` binds that file as `ScrimFileProvider`'s `INFOPLIST_FILE`, so "the extension's
///   plist" is a fact about the build and not about a filename;
/// - `Signing/Info-App.plist` declares neither UTI, which is R4's failure exactly.
final class DecorationDeclarationTests: XCTestCase {
    private var macosDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Decorations
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
    }

    private func plist(_ relativePath: String) throws -> [String: Any] {
        let url = macosDirectory.appendingPathComponent(relativePath)
        let data = try Data(contentsOf: url)
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try XCTUnwrap(object as? [String: Any], "\(relativePath) is not a plist dictionary")
    }

    private func extensionPlist() throws -> [String: Any] {
        try plist("Signing/Info-Extension.plist")
    }

    private func decorations() throws -> [[String: Any]] {
        let nsExtension = try XCTUnwrap(
            try extensionPlist()["NSExtension"] as? [String: Any],
            "the extension plist must carry an NSExtension dictionary"
        )
        return try XCTUnwrap(
            nsExtension["NSFileProviderDecorations"] as? [[String: Any]],
            "NSFileProviderDecorations must live under NSExtension (clause 2)"
        )
    }

    private func exportedTypes(in plist: [String: Any]) -> [[String: Any]] {
        plist["UTExportedTypeDeclarations"] as? [[String: Any]] ?? []
    }

    // MARK: - The entries

    func testThreeDecorationsShipInTheTwoCategoriesClause2Declares() throws {
        let entries = try decorations()
        XCTAssertEqual(entries.count, 3, "clause 2 ships three decorations (Q1 decided)")

        let categories = entries.compactMap { $0["Category"] as? String }.sorted()
        XCTAssertEqual(
            categories,
            ["Badge", "Badge", "Sharing"],
            "the category multiset is {Badge, Badge, Sharing}"
        )
    }

    /// Both `Badge` entries carry every key the header names, plus `LocalizedTitle`.
    ///
    /// `Label` is the load-bearing one and it is the one the corpus got wrong: the header's key
    /// table names it, and states that "regardless of the dictionary key used for the visual
    /// decoration, the Label key will be used for mouse over / voice over". A `Badge` entry with
    /// only `LocalizedTitle` renders its picture and has no accessible name.
    func testBadgeEntriesCarryEveryKeyIncludingTheVoiceOverLabel() throws {
        let badges = try decorations().filter { $0["Category"] as? String == "Badge" }
        XCTAssertEqual(badges.count, 2)

        for entry in badges {
            let identifier = (entry["Identifier"] as? String) ?? "<missing Identifier>"
            for key in ["Identifier", "BadgeImageType", "Category", "Label", "LocalizedTitle"] {
                let value = entry[key] as? String
                XCTAssertFalse(
                    (value ?? "").isEmpty,
                    "\(identifier) must carry a non-empty \(key)"
                )
            }
            XCTAssertEqual(
                entry["Label"] as? String,
                entry["LocalizedTitle"] as? String,
                """
                \(identifier): the two keys are the same literal — the sources disagree about \
                which is read, so they must not be allowed to disagree about what it says
                """
            )
        }
    }

    /// The `Sharing` entry carries `Label` and **no** `BadgeImageType`.
    ///
    /// Asserting a badge UTI on it would be asserting a requirement the header does not have: the
    /// category table says the decoration "is a string, taken from the Label key". Apple's
    /// published web page describes it as a badge image below the icon, which is what the mock was
    /// originally drawn from; the shipping header contradicts the page and the header is the
    /// contract.
    func testSharingEntryIsAStringAndDeclaresNoArtwork() throws {
        let sharing = try XCTUnwrap(
            try decorations().first { $0["Category"] as? String == "Sharing" }
        )
        for key in ["Identifier", "Category", "Label", "LocalizedTitle"] {
            XCTAssertFalse(
                ((sharing[key] as? String) ?? "").isEmpty,
                "the Sharing entry must carry a non-empty \(key)"
            )
        }
        XCTAssertNil(
            sharing["BadgeImageType"],
            "Sharing renders as a string; a BadgeImageType on it would be artwork nothing draws"
        )
    }

    // MARK: - The UTIs

    func testEveryBadgeUTIIsExportedFromTheExtensionAndConformsToTheBadgeType() throws {
        let plist = try extensionPlist()
        let declared = exportedTypes(in: plist)
        XCTAssertFalse(declared.isEmpty, "the extension must export its badge UTIs (clause 3)")

        let badgeTypes = try decorations().compactMap { $0["BadgeImageType"] as? String }
        XCTAssertEqual(badgeTypes.count, 2)

        for uti in badgeTypes {
            let exported = try XCTUnwrap(
                declared.first { $0["UTTypeIdentifier"] as? String == uti },
                "\(uti) is referenced by a decoration but exported by no target"
            )
            let conformsTo = exported["UTTypeConformsTo"] as? [String] ?? []
            XCTAssertTrue(
                conformsTo.contains(ShippedDecorations.badgeConformsTo),
                """
                \(uti) must conform to \(ShippedDecorations.badgeConformsTo) — without it macOS \
                looks up no icon and draws nothing, with no error anywhere (R4)
                """
            )
            XCTAssertFalse(
                ((exported["UTTypeIconFile"] as? String) ?? "").isEmpty,
                "\(uti) must name the artwork macOS looks up"
            )
        }
    }

    /// R4's other half. A UTI declared in the host app rather than the extension passes a
    /// bundle-agnostic parse and produces no badge on a device.
    func testTheHostAppDeclaresNeitherBadgeUTI() throws {
        let app = try plist("Signing/Info-App.plist")
        let appTypes = Set(exportedTypes(in: app).compactMap { $0["UTTypeIdentifier"] as? String })
        let badgeTypes = Set(try decorations().compactMap { $0["BadgeImageType"] as? String })

        XCTAssertTrue(
            appTypes.isDisjoint(with: badgeTypes),
            """
            a badge UTI exported by the host app instead of the extension is R4's silent failure: \
            found \(appTypes.intersection(badgeTypes).sorted())
            """
        )
        XCTAssertNil(
            (app["NSExtension"] as? [String: Any])?["NSFileProviderDecorations"],
            "the decorations belong to the extension point, not to the app"
        )
    }

    /// "The extension's plist" has to be a fact about the build. Without this, renaming the file
    /// or repointing the target leaves every assertion above passing against a file nothing
    /// compiles into a bundle.
    func testProjectYMLBindsThatFileAsTheExtensionTargetsInfoPlist() throws {
        let yml = try String(
            contentsOf: macosDirectory.appendingPathComponent("project.yml"),
            encoding: .utf8
        )
        let target = try XCTUnwrap(
            yml.range(of: "\n  ScrimFileProvider:"),
            "project.yml must still declare the ScrimFileProvider target"
        )
        let tail = String(yml[target.upperBound...])
        XCTAssertTrue(
            tail.contains("INFOPLIST_FILE: Signing/Info-Extension.plist"),
            "ScrimFileProvider must build Signing/Info-Extension.plist as its Info.plist"
        )
        // And the app target must not: the two files are what keeps the UTIs in the right bundle.
        let appSection = String(yml[..<target.lowerBound])
        XCTAssertTrue(appSection.contains("INFOPLIST_FILE: Signing/Info-App.plist"))
    }

    // MARK: - Swift and the bundle agree

    /// The single Swift-side statement of the declaration must be the one that shipped. AC6 reads
    /// the resolver's emittable set against the plist; this is what stops the two agreeing with
    /// each other while both disagree with the bundle.
    func testTheSwiftDeclarationMatchesTheShippedPlistEntryForEntry() throws {
        let entries = try decorations()
        XCTAssertEqual(entries.count, ShippedDecorations.all.count)

        for declaration in ShippedDecorations.all {
            let entry = try XCTUnwrap(
                entries.first { $0["Identifier"] as? String == declaration.identifier },
                "\(declaration.identifier) is declared in Swift and absent from the plist"
            )
            XCTAssertEqual(entry["Category"] as? String, declaration.category.rawValue)
            XCTAssertEqual(entry["Label"] as? String, declaration.title)
            XCTAssertEqual(entry["LocalizedTitle"] as? String, declaration.title)
            XCTAssertEqual(entry["BadgeImageType"] as? String, declaration.badgeImageType)
        }
    }
}
