import Foundation
import XCTest

@testable import AppCore

/// The artwork, checked where nothing else in the repo can reach it.
///
/// `docs/TESTING.md`'s no-colour-literal source scan reads `.swift` files. An asset catalog is
/// JSON and SVG, so without this test the one place in the repo that is *allowed* to carry a
/// brand colour would be the one place nothing checks — and a badge drawn in the wrong hue is
/// only visible on a device, months later, to someone who already knows what it should look like.
///
/// It also holds the shape rule. `DESIGN.md`: "Every state glyph must be identifiable from its
/// silhouette alone, in greyscale, at 16px." That is a rule because the mock set broke it twice,
/// and because `--lamp` and `--bad` reduce to near-identical greys — so a test that only checked
/// colour would pass a set that is unreadable in exactly the accessibility modes it matters in.
/// AC9's contact sheet is the human gate; this is the part a machine can hold.
final class DecorationArtworkTests: XCTestCase {
    private var catalog: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Decorations
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Resources/FileProviderDecorations.xcassets", isDirectory: true)
    }

    /// The `UTTypeIconFile` in the extension's plist is what binds a UTI to an asset. An imageset
    /// whose name does not match is artwork nothing looks up.
    private func iconFileNames() throws -> [String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Signing/Info-Extension.plist")
        let plist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
                as? [String: Any]
        )
        let exported = plist["UTExportedTypeDeclarations"] as? [[String: Any]] ?? []
        return exported.compactMap { $0["UTTypeIconFile"] as? String }
    }

    private func svg(_ imageset: String, _ file: String) throws -> String {
        try String(
            contentsOf: catalog
                .appendingPathComponent("\(imageset).imageset", isDirectory: true)
                .appendingPathComponent(file),
            encoding: .utf8
        )
    }

    private func fills(in source: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: "fill=\"(#[0-9A-Fa-f]{6})\"")
        let range = NSRange(source.startIndex..., in: source)
        return pattern.matches(in: source, range: range).compactMap {
            Range($0.range(at: 1), in: source).map { r in String(source[r]).uppercased() }
        }
    }

    // MARK: - Binding

    func testEveryIconFileNamedByAUTIExistsInTheCatalog() throws {
        let names = try iconFileNames()
        XCTAssertEqual(names.count, 2, "one artwork per Badge decoration")
        for name in names {
            var isDirectory: ObjCBool = false
            XCTAssertTrue(
                FileManager.default.fileExists(
                    atPath: catalog.appendingPathComponent("\(name).imageset").path,
                    isDirectory: &isDirectory
                ) && isDirectory.boolValue,
                "\(name) is named by a UTI and has no imageset — macOS would look up nothing"
            )
        }
    }

    /// The catalog has to reach the extension bundle, and `project.yml` is where that is decided.
    /// A catalog nobody compiles is the same failure as no catalog at all.
    func testTheCatalogIsBuiltIntoTheExtensionTargetAndNotTheApp() throws {
        let yml = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("project.yml"),
            encoding: .utf8
        )
        let extensionTarget = try XCTUnwrap(yml.range(of: "\n  ScrimFileProvider:"))
        XCTAssertTrue(
            String(yml[extensionTarget.upperBound...])
                .contains("Resources/FileProviderDecorations.xcassets"),
            "the artwork must be a source of the extension target"
        )
        XCTAssertFalse(
            String(yml[..<extensionTarget.lowerBound])
                .contains("Resources/FileProviderDecorations.xcassets"),
            "artwork in the host app is R4's silent failure wearing a different filename"
        )
    }

    // MARK: - Colour

    /// Every fill traces to `packages/design-tokens`, through the generated Swift the rest of the
    /// repo reads. A hand-picked hex here would be undetectable: the source scan does not read
    /// `.svg`, and nothing else in the repo has an opinion about this file.
    func testEveryFillIsADesignTokenValue() throws {
        let expected: [(imageset: String, light: String, dark: String, token: String)] = [
            ("DecorationKeptOffline", ScrimTokenHex.lamp, ScrimTokenHex.Dark.lamp, "--lamp"),
            ("DecorationNeedsAttention", ScrimTokenHex.bad, ScrimTokenHex.Dark.bad, "--bad"),
        ]
        for case let (imageset, light, dark, token) in expected {
            let lightFills = fills(in: try svg(imageset, fileName(imageset, dark: false)))
            let darkFills = fills(in: try svg(imageset, fileName(imageset, dark: true)))

            XCTAssertEqual(
                lightFills,
                [light.uppercased()],
                "\(imageset) light must be \(token)"
            )
            XCTAssertEqual(
                darkFills,
                [dark.uppercased()],
                """
                \(imageset) dark must be \(token)'s dark value. The palette flips, and DESIGN.md \
                records that shipping the light value into dark once already failed the contrast \
                floor.
                """
            )
            XCTAssertNotEqual(light, dark, "if these ever converge this test proves nothing")
        }
    }

    /// The two badges must differ in **hue** as well as shape — colour may reinforce a
    /// distinction even though it may never carry one.
    func testTheTwoBadgesAreNotTheSameColour() throws {
        XCTAssertNotEqual(ScrimTokenHex.lamp, ScrimTokenHex.bad)
        XCTAssertNotEqual(ScrimTokenHex.Dark.lamp, ScrimTokenHex.Dark.bad)
    }

    // MARK: - Shape

    /// The rule DESIGN.md exists to enforce, as far as a test can hold it: the two badges are
    /// different primitives, not one primitive in two colours. This is what the mock set got
    /// wrong twice — Shared and Needs-attention were the same filled circle differing only by
    /// `--cool` and `--bad`, which cannot pass AC9(a).
    ///
    /// A geometry parse is not a legibility judgement, and this does not claim to be one: AC9's
    /// greyscale contact sheet is the gate, and it is a human one. What this catches is the
    /// regression that produced the rule — someone changing a fill and leaving the outline.
    func testTheTwoBadgesAreDifferentSilhouettes() throws {
        let keptOffline = try svg("DecorationKeptOffline", "kept-offline.svg")
        let needsAttention = try svg("DecorationNeedsAttention", "needs-attention.svg")

        XCTAssertTrue(keptOffline.contains("<rect"), "kept-offline is a rounded square")
        XCTAssertFalse(keptOffline.contains("<path"))
        XCTAssertTrue(needsAttention.contains("<path"), "needs-attention is a triangle")
        XCTAssertFalse(needsAttention.contains("<rect"))

        // Strip the colours and what is left must still differ — the whole of the rule.
        func geometry(_ source: String) -> String {
            source.replacingOccurrences(
                of: "#[0-9A-Fa-f]{6}",
                with: "",
                options: .regularExpression
            )
        }
        XCTAssertNotEqual(
            geometry(keptOffline),
            geometry(needsAttention),
            "colour may reinforce a distinction; it may never carry it"
        )
    }

    /// Both appearances of one badge are the same shape — the flip is a colour flip, and a
    /// silhouette that changed with the theme would be two states wearing one name.
    func testAnAppearanceVariantChangesOnlyTheColour() throws {
        for imageset in ["DecorationKeptOffline", "DecorationNeedsAttention"] {
            func geometry(_ file: String) throws -> String {
                try svg(imageset, file)
                    .replacingOccurrences(of: "#[0-9A-Fa-f]{6}", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            XCTAssertEqual(
                try geometry(fileName(imageset, dark: false)),
                try geometry(fileName(imageset, dark: true)),
                "\(imageset)'s two appearances must be one shape"
            )
        }
    }

    /// The catalog declares both appearances. Without the dark entry macOS draws the light
    /// artwork on a dark Finder background, which is the contrast failure DESIGN.md already
    /// records shipping once.
    func testEachImagesetDeclaresBothAppearances() throws {
        for imageset in ["DecorationKeptOffline", "DecorationNeedsAttention"] {
            let contents = try JSONSerialization.jsonObject(
                with: Data(
                    contentsOf: catalog
                        .appendingPathComponent("\(imageset).imageset")
                        .appendingPathComponent("Contents.json")
                )
            )
            let images = try XCTUnwrap(
                (contents as? [String: Any])?["images"] as? [[String: Any]]
            )
            XCTAssertEqual(images.count, 2, "\(imageset) needs a light and a dark entry")
            let darkEntries = images.filter { image in
                let appearances = image["appearances"] as? [[String: Any]] ?? []
                return appearances.contains { $0["value"] as? String == "dark" }
            }
            XCTAssertEqual(darkEntries.count, 1)
            // Vector data preserved, so 16pt and 512pt are the same drawing rather than a
            // resampled one — AC9 renders at three sizes and the smallest is where it shows.
            let properties = (contents as? [String: Any])?["properties"] as? [String: Any]
            XCTAssertEqual(properties?["preserves-vector-representation"] as? Bool, true)
        }
    }

    private func fileName(_ imageset: String, dark: Bool) -> String {
        let stem = imageset == "DecorationKeptOffline" ? "kept-offline" : "needs-attention"
        return dark ? "\(stem)-dark.svg" : "\(stem).svg"
    }
}
