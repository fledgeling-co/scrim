import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC18 and AC3's structural half — rules the type system cannot express, asserted over the source
/// and through the real principal class.
///
/// Every scan carries a **positive control**, because the failure mode of a grep gate is that it
/// reads nothing and reports a clean tree.
final class ThumbnailSourceScanTests: XCTestCase {
    private var sourcesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Thumbnails
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Sources", isDirectory: true)
    }

    private func read(_ relativePath: String) throws -> String {
        try String(contentsOf: sourcesDirectory.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// The `fetchThumbnails` body in the extension, comments stripped.
    ///
    /// The method body rather than the file: the principal class serves six other features and is
    /// full of branches. R24 is a claim about this method.
    private func thumbnailMethodBody() throws -> String {
        let source = try read("FileProviderExtension/FileProviderExtension.swift")
        let code = FetchSourceScanTests.code(in: source)
        guard let start = code.range(of: "public func fetchThumbnails(") else {
            XCTFail("the extension no longer declares fetchThumbnails")
            return ""
        }
        // To the next declaration at the same indentation.
        let rest = code[start.upperBound...]
        guard let end = rest.range(of: "\n    private static func unavailable(") else {
            XCTFail("could not bound the fetchThumbnails body")
            return ""
        }
        return String(rest[..<end.lowerBound])
    }

    /// R24 / AC18 — the extension-side conformance contains **no branch on HTTP status, size, host,
    /// cache state or concurrency**. It forwards four parameters and forwards results back.
    func testTheExtensionConformanceHoldsNoThumbnailPolicy() throws {
        let body = try thumbnailMethodBody()
        XCTAssertFalse(body.isEmpty, "positive control: the scan read nothing")
        XCTAssertTrue(
            body.contains("thumbnails.fetchThumbnails("),
            "positive control: the scan is not looking at the forwarding call"
        )

        let forbidden = [
            "200", "401", "403", "404", "429", "statusCode", "HTTPURLResponse",
            "maxThumbnailBytes", "byteCap", "chunkBytes",
            "googleusercontent", "ThumbnailHostPolicy", "allowedHosts",
            "openForReading", "ThumbnailCach", "ThumbnailKey",
            "DispatchQueue", "NSLock", "TaskGroup", "maxInFlight", "Semaphore",
        ]
        for token in forbidden {
            XCTAssertFalse(
                body.contains(token),
                "the extension's fetchThumbnails branches on \(token) — that policy belongs in AppCore"
            )
        }
    }

    /// AC3's structural half, and the one that cannot be faked: **nothing in the thumbnail module
    /// takes, stores or forwards a size.** A behavioural assertion that two sizes produce one
    /// request is satisfied by a cache that happens to hit; a module that cannot express a size
    /// cannot vary by one on any path.
    func testNoThumbnailSourceMentionsARequestedSize() throws {
        let directory = sourcesDirectory
            .appendingPathComponent("AppCore", isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)
        let files = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 8, "positive control: the scan found almost no sources")

        for file in files {
            let code = FetchSourceScanTests.code(
                in: try String(contentsOf: file, encoding: .utf8)
            )
            for token in ["CGSize", "requestedSize", "NSSize"] {
                XCTAssertFalse(
                    code.contains(token),
                    "\(file.lastPathComponent) mentions \(token) — the size is not a key or a "
                        + "parameter, because no documented Drive parameter requests one"
                )
            }
        }

        // The one named site where a future documented size parameter lands says so.
        let key = try read("AppCore/Thumbnails/ThumbnailKey.swift")
        XCTAssertTrue(
            key.contains("requestedSize"),
            "ThumbnailKey no longer records where a size would return"
        )
        XCTAssertFalse(
            FetchSourceScanTests.code(in: key).contains("requestedSize"),
            "the mention must be a comment, not code"
        )
    }

    /// AC18 — the whole suite runs against `AppCore`. Only this file and the wiring test reach for
    /// the extension target at all.
    func testTheThumbnailSuiteDoesNotDependOnTheExtensionTarget() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 5, "positive control: the scan found almost no tests")

        var importers: [String] = []
        for file in files where file.lastPathComponent != "ThumbnailSourceScanTests.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.contains("import FileProviderExtension") {
                importers.append(file.lastPathComponent)
            }
        }
        XCTAssertEqual(
            importers.sorted(),
            ["ThumbnailExtensionWiringTests.swift"],
            "a criterion moved into the extension target"
        )
    }
}
