import XCTest

@testable import AppCore

/// AC18 and AC5a's source half. Two rules a type system cannot express, asserted over the tree.
///
/// Both carry a **positive control**: an unscanned tree must fail rather than pass, which is the
/// failure mode a grep gate has when someone moves a directory.
final class SourceScanTests: XCTestCase {
    private var sourcesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // MenuBar
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Sources", isDirectory: true)
    }

    /// The two files allowed to hold colour literals: both are generated from
    /// `packages/design-tokens/src/tokens.mjs`, the single source (BP §22). One carries the SwiftUI
    /// colours, the other the `#RRGGBB` strings the loopback landing page serves to a browser.
    private let exemptPaths = [
        "AppUI/Generated/DesignTokens.swift",
        "AppCore/Generated/DesignTokenValues.swift",
    ]

    private func swiftFiles() throws -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: sourcesDirectory,
            includingPropertiesForKeys: nil
        )
        var files: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift" { files.append(url) }
        }
        return files
    }

    /// A six- or eight-digit hex value, underscores ignored, plus `#RRGGBB` in a string. Bit masks
    /// like `0xFF` are arithmetic, not colour, and are not matched — and neither is anything
    /// **longer** than eight digits, for the same reason. A colour is `RRGGBB` or `AARRGGBB`; a
    /// 16-digit literal is a 64-bit value. SCR-0007's FNV-1a constants (`0xcbf2_9ce4_8422_2325`
    /// and `0x0000_0100_0000_01b3`) tripped the lower bound alone, and exempting the file would
    /// have exempted a file rather than fixing a rule that was only half stated.
    static func colourLiterals(in source: String) -> [String] {
        var found: [String] = []

        let hexPattern = try! NSRegularExpression(pattern: "0x[0-9A-Fa-f][0-9A-Fa-f_]*")
        let range = NSRange(source.startIndex..., in: source)
        for match in hexPattern.matches(in: source, range: range) {
            guard let matched = Range(match.range, in: source) else { continue }
            let text = String(source[matched])
            let digits = text.dropFirst(2).filter { $0 != "_" }
            if digits.count >= 6 && digits.count <= 8 { found.append(text) }
        }

        let cssPattern = try! NSRegularExpression(pattern: "#[0-9A-Fa-f]{6}\\b")
        for match in cssPattern.matches(in: source, range: range) {
            guard let matched = Range(match.range, in: source) else { continue }
            found.append(String(source[matched]))
        }

        if source.contains("Color(red:") { found.append("Color(red:green:blue:)") }
        return found
    }

    func testNoSwiftSourceCarriesAColourLiteralOutsideTheGeneratedTokenFile() throws {
        let files = try swiftFiles()
        XCTAssertGreaterThan(files.count, 20, "the scan must actually have read the tree")

        var offenders: [String] = []
        for file in files where !exemptPaths.contains(where: { file.path.hasSuffix($0) }) {
            let source = try String(contentsOf: file, encoding: .utf8)
            let literals = Self.colourLiterals(in: source)
            if !literals.isEmpty {
                offenders.append("\(file.lastPathComponent): \(literals.joined(separator: ", "))")
            }
        }
        XCTAssertEqual(
            offenders,
            [],
            "components reference the generated tokens, never a literal (clause 23)"
        )
    }

    /// The positive control: the rule fires on the files that legitimately hold literals, so a
    /// scan that finds nothing anywhere is a broken scan rather than a clean tree.
    func testTheScanDetectsColourLiteralsWhereTheyLegitimatelyExist() throws {
        for path in exemptPaths {
            let generated = sourcesDirectory.appendingPathComponent(path)
            let source = try String(contentsOf: generated, encoding: .utf8)
            XCTAssertFalse(
                Self.colourLiterals(in: source).isEmpty,
                "\(path) is where the literals live"
            )
            XCTAssertTrue(source.contains("GENERATED"), "\(path) is generated, not hand-edited")
        }
    }

    func testTheScanIgnoresBitMasksAndMatchesRealColours() {
        XCTAssertEqual(Self.colourLiterals(in: "(hex >> 16) & 0xFF"), [])
        XCTAssertEqual(Self.colourLiterals(in: "0xFA_F9F7"), ["0xFA_F9F7"])
        XCTAssertEqual(Self.colourLiterals(in: "\"#FAF9F7\""), ["#FAF9F7"])
        XCTAssertEqual(
            Self.colourLiterals(in: "Color(red: 1, green: 0, blue: 0)"),
            ["Color(red:green:blue:)"]
        )
    }

    /// AC5a — pause and resume are not XPC, and the host-legal commands are durable rows. No
    /// `getService` call site exists in this feature at all.
    func testThisFeatureMakesNoGetServiceCall() throws {
        let menuBarFiles = try swiftFiles().filter { $0.path.contains("/MenuBar/") }
        XCTAssertGreaterThan(menuBarFiles.count, 10, "the scan must actually have read the feature")

        for file in menuBarFiles {
            let source = try String(contentsOf: file, encoding: .utf8)
            // The doc comments explain *why* there is no call, so only a real call site counts.
            XCTAssertFalse(
                source.contains("getService(named:"),
                "\(file.lastPathComponent) reaches for XPC; pause is disconnect/reconnect and the "
                    + "commands are durable rows"
            )
        }
    }
}
