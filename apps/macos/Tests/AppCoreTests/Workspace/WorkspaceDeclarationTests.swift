import Foundation
import XCTest

@testable import AppCore

/// The two gates a type system cannot express: the export path must not buffer, and the UTI
/// declarations must be in the shipped `Info.plist` as *imported* types.
///
/// Each scan carries a positive control, because the failure mode of a grep gate is that it reads
/// nothing and reports a clean tree.
final class WorkspaceDeclarationTests: XCTestCase {
    private var macosDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Workspace
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
    }

    private var workspaceSources: [URL] {
        get throws {
            try FileManager.default
                .contentsOfDirectory(
                    at: macosDirectory
                        .appendingPathComponent("Sources/AppCore/Workspace", isDirectory: true),
                    includingPropertiesForKeys: nil
                )
                .filter { $0.pathExtension == "swift" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    /// Clause 18's streaming discipline. Buffering a near-10 MB export in the extension process
    /// risks an unattributable crash: no documented macOS memory limit exists for a File Provider
    /// extension. Structural rather than measured, for the same reason SCR-0006's is — a
    /// byte-count assertion passes just as happily on an implementation that buffers.
    func testTheExportPathHoldsNoResponseBodyInMemory() throws {
        let forbidden = [
            "URLSessionDataTask",
            "Data(contentsOf:",
            "session.data(",
            "URLSession.shared.data(",
            "readDataToEndOfFile",
            "readToEnd(",
        ]
        var scanned = 0
        var sawTheStreamingSeam = false
        for url in try workspaceSources {
            let source = FetchSourceScanTests.code(
                in: try String(contentsOf: url, encoding: .utf8)
            )
            scanned += 1
            if source.contains("ContentDownloading") { sawTheStreamingSeam = true }
            for needle in forbidden {
                XCTAssertFalse(
                    source.contains(needle),
                    "\(url.lastPathComponent) uses \(needle), which buffers the response body"
                )
            }
        }

        // **Positive control.** A scan that found no files passes every assertion above.
        XCTAssertGreaterThanOrEqual(scanned, 10, "the Workspace sources were not found at all")
        XCTAssertTrue(
            sawTheStreamingSeam,
            """
            the scan saw no `ContentDownloading` anywhere in this feature, so its verdict that \
            nothing buffers says nothing — the export transport moved.
            """
        )
        // Second control, on the comment stripper: a mention in prose must be invisible and a real
        // call must not be, or the gate is one reformat away from vacuous.
        XCTAssertFalse(
            FetchSourceScanTests.code(in: "// Data(contentsOf: url)").contains("Data(contentsOf:")
        )
        XCTAssertTrue(
            FetchSourceScanTests.code(in: "let d = Data(contentsOf: url)")
                .contains("Data(contentsOf:")
        )
    }

    /// Clause 5 and Q7 — five types, declared as **imported**, conforming to `public.data`, with
    /// nothing exported. Nothing in the tree greps this today, and an exported declaration is how
    /// Scrim would end up claiming a family Google owns.
    func testTheAppPlistDeclaresFiveImportedTypesAndExportsNone() throws {
        let data = try Data(
            contentsOf: macosDirectory.appendingPathComponent("Signing/Info-App.plist")
        )
        let plist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        XCTAssertNil(
            plist["UTExportedTypeDeclarations"],
            """
            Scrim does not own the .gdoc family — Google does. An exported declaration would put \
            Scrim in front of the real owner in LaunchServices, which clause 5 exists to prevent.
            """
        )

        let declarations = try XCTUnwrap(
            plist["UTImportedTypeDeclarations"] as? [[String: Any]]
        )
        XCTAssertEqual(declarations.count, WorkspaceKind.allCases.count)

        for kind in WorkspaceKind.allCases {
            let declaration = try XCTUnwrap(
                declarations.first { $0["UTTypeIdentifier"] as? String == kind.typeIdentifier },
                "no imported declaration for \(kind.rawValue)"
            )
            XCTAssertEqual(
                declaration["UTTypeDescription"] as? String,
                kind.kindDescription,
                "the Finder Kind column and `WorkspaceKind` must not drift"
            )
            XCTAssertEqual(
                declaration["UTTypeConformsTo"] as? [String],
                ["public.data"],
                "clause 5 — conforming to public.data"
            )
            let tags = try XCTUnwrap(declaration["UTTypeTagSpecification"] as? [String: Any])
            XCTAssertEqual(
                tags["public.filename-extension"] as? [String],
                [kind.fileExtension],
                "clause 4's extension and the declaration must name the same one"
            )
        }

        // Nothing forces Scrim to the front of LaunchServices. `LSHandlerRank` and a
        // `CFBundleDocumentTypes` claim on these extensions are both ways to do that by accident.
        XCTAssertNil(plist["CFBundleDocumentTypes"])
        let rendered = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(rendered.contains("LSHandlerRank"))
    }
}
