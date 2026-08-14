import Foundation
import XCTest

@testable import AppCore

/// Clause 4's memory rule, and acceptance 2's grep gate — two rules a type system cannot express,
/// asserted over the sources.
///
/// **Structural rather than measured, on purpose.** A byte-count assertion passes just as happily
/// on an implementation that buffers the whole body; it is the *absence* of a buffering API on
/// this path that makes the footprint flat in file size. Each scan carries a positive control,
/// because the failure mode of a grep gate is that it reads nothing and reports a clean tree.
final class FetchSourceScanTests: XCTestCase {
    private var sourcesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Fetch
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Sources", isDirectory: true)
    }

    private var fetchSources: [URL] {
        get throws {
            let directory = sourcesDirectory
                .appendingPathComponent("AppCore", isDirectory: true)
                .appendingPathComponent("Fetch", isDirectory: true)
            return try FileManager.default
                .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    private var extensionSources: [URL] {
        get throws {
            let directory = sourcesDirectory
                .appendingPathComponent("FileProviderExtension", isDirectory: true)
            return try FileManager.default
                .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
        }
    }

    /// Comments stripped before matching. Every one of these files *documents* the APIs it must
    /// not use, so a scan over raw text would fail on its own explanation of why it passes — and
    /// the way anyone would fix that is by deleting the explanation.
    static func code(in source: String) -> String {
        var output = ""
        var inLineComment = false
        var blockDepth = 0
        var index = source.startIndex
        while index < source.endIndex {
            let character = source[index]
            let next = source.index(after: index)
            let pair = next < source.endIndex ? String([character, source[next]]) : ""

            if inLineComment {
                if character == "\n" {
                    inLineComment = false
                    output.append(character)
                }
                index = next
                continue
            }
            if blockDepth > 0 {
                if pair == "*/" {
                    blockDepth -= 1
                    index = source.index(after: next)
                    continue
                }
                if pair == "/*" {
                    blockDepth += 1
                    index = source.index(after: next)
                    continue
                }
                index = next
                continue
            }
            if pair == "//" {
                inLineComment = true
                index = source.index(after: next)
                continue
            }
            if pair == "/*" {
                blockDepth += 1
                index = source.index(after: next)
                continue
            }
            output.append(character)
            index = next
        }
        return output
    }

    /// Clause 4 — nothing on this path can hold a body in memory.
    func testTheFetchPathUsesNoBufferingTransferAPI() throws {
        let forbidden = [
            "URLSessionDataTask",
            "Data(contentsOf:",
            "session.data(",
            "URLSession.shared.data(",
            "readDataToEndOfFile",
        ]
        var scanned = 0
        var sawDownloadTask = false
        for url in try fetchSources {
            let source = Self.code(in: try String(contentsOf: url, encoding: .utf8))
            scanned += 1
            if source.contains("URLSessionDownloadTask") || source.contains("downloadTask(with:") {
                sawDownloadTask = true
            }
            for needle in forbidden {
                XCTAssertFalse(
                    source.contains(needle),
                    "\(url.lastPathComponent) uses \(needle), which buffers the response body"
                )
            }
        }

        // **Positive control.** A scan that found no files would pass every assertion above.
        XCTAssertGreaterThanOrEqual(scanned, 6, "the fetch sources were not found at all")
        XCTAssertTrue(
            sawDownloadTask,
            """
            the scan did not see a URLSessionDownloadTask anywhere on this path, so its verdict \
            that nothing buffers says nothing — the download implementation moved.
            """
        )
        // **Second control**, on the stripper itself: a comment-only mention must be invisible and
        // a real call must not be, or the whole gate is a formatting accident away from vacuous.
        XCTAssertFalse(Self.code(in: "// uses URLSessionDataTask here").contains("URLSessionDataTask"))
        XCTAssertTrue(Self.code(in: "let t = URLSessionDataTask()").contains("URLSessionDataTask"))
        XCTAssertFalse(Self.code(in: "/* URLSessionDataTask */ let x = 1").contains("URLSessionDataTask"))
    }

    /// Acceptance 2's grep gate. `NSTemporaryDirectory()` works on a single-volume Mac and fails
    /// on an external-volume domain — a bug that passes every developer machine.
    func testNeitherTheFetchPathNorTheExtensionNamesAProcessTemporaryDirectory() throws {
        let forbidden = ["NSTemporaryDirectory", "FileManager.default.temporaryDirectory"]
        var scanned = 0
        for url in try fetchSources + extensionSources {
            let source = Self.code(in: try String(contentsOf: url, encoding: .utf8))
            scanned += 1
            for needle in forbidden {
                XCTAssertFalse(
                    source.contains(needle),
                    "\(url.lastPathComponent) stages through \(needle) — the same-volume trap"
                )
            }
        }
        XCTAssertGreaterThanOrEqual(scanned, 7, "the scanned tree is smaller than it should be")

        // **Positive control**, on the matcher rather than on the tree: a real call site must
        // still be seen after comments are stripped, or a clean verdict above means nothing.
        XCTAssertTrue(
            Self.code(in: "let dir = NSTemporaryDirectory()").contains("NSTemporaryDirectory")
        )
        XCTAssertTrue(
            Self.code(in: "let d = FileManager.default.temporaryDirectory")
                .contains("FileManager.default.temporaryDirectory")
        )
    }

    /// Clause 13 — the pipeline depth ships in the extension's own `Info.plist`, inside the
    /// header's documented 1–128 range.
    func testTheExtensionPlistDeclaresTheDownloadPipelineDepth() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Signing/Info-Extension.plist")
        let data = try Data(contentsOf: url)
        let plist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        let extensionDictionary = try XCTUnwrap(plist["NSExtension"] as? [String: Any])
        let depth = try XCTUnwrap(
            extensionDictionary["NSExtensionFileProviderDownloadPipelineDepth"] as? Int
        )
        XCTAssertEqual(depth, 4)
        XCTAssertTrue((1...128).contains(depth), "the header documents the range as 1–128")
    }
}
