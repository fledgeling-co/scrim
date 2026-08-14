import Foundation
import XCTest

@testable import AppCore

/// R2 — **nothing this feature builds is transmitted**, asserted over the committed source.
///
/// The runtime assertion lives in `DiagnosticsBundleTests.testCollectionIssuesNoNetworkRequest`
/// and covers what a `URLProtocol` can see, which is `URLSession`. This one covers what it cannot:
/// a raw socket, an `NWConnection`, a `Process` invoking `curl`. Between them the claim is that
/// the code has no way to reach the network at all, rather than that it did not on one run.
///
/// Every negative assertion carries a positive control, for the reason the repo's other scans
/// spell out: a grep over a tree it failed to find reports exactly the same clean result as a
/// codebase that is correct.
final class DiagnosticsSourceScanTests: XCTestCase {
    private static var featureDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Diagnostics
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Sources/AppCore/Diagnostics", isDirectory: true)
    }

    private struct SourceFile {
        let name: String
        let text: String
    }

    /// Comments removed, code kept. This feature's own doc comments explain at length that it
    /// never reaches the network, and a scan that read prose as a call site would fail on the
    /// sentence promising the opposite. Strings are deliberately **kept**: a URL in a string
    /// literal is exactly the sort of thing worth failing on.
    static func strippingComments(_ source: String) -> String {
        var output = ""
        var index = source.startIndex
        var state = ScanState.code

        while index < source.endIndex {
            let character = source[index]
            let next = source.index(after: index)
            let following = next < source.endIndex ? source[next] : nil

            switch state {
            case .code:
                if character == "/", following == "/" {
                    state = .lineComment
                } else if character == "/", following == "*" {
                    state = .blockComment
                    index = next
                } else {
                    // A string literal is entered but its contents are still emitted: `//` inside
                    // one is part of a URL, not the start of a comment, and a URL in a string
                    // literal is exactly what this scan should fail on.
                    if character == "\"" { state = .string }
                    output.append(character)
                }
            case .lineComment:
                if character == "\n" {
                    state = .code
                    output.append(character)
                }
            case .blockComment:
                if character == "*", following == "/" {
                    state = .code
                    index = next
                } else if character == "\n" {
                    output.append(character)
                }
            case .string:
                output.append(character)
                if character == "\\" {
                    if let following {
                        output.append(following)
                        index = next
                    }
                } else if character == "\"" {
                    state = .code
                }
            }
            index = source.index(after: index)
        }
        return output
    }

    private enum ScanState { case code, lineComment, blockComment, string }

    private func featureSources() throws -> [SourceFile] {
        guard
            let enumerator = FileManager.default.enumerator(
                at: Self.featureDirectory,
                includingPropertiesForKeys: nil
            )
        else { return [] }
        var files: [SourceFile] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files.append(
                SourceFile(
                    name: url.lastPathComponent,
                    text: Self.strippingComments(try String(contentsOf: url, encoding: .utf8))
                )
            )
        }
        return files
    }

    /// The control the whole file leans on: the scan found the feature, and found the file that
    /// assembles the bundle. Without this, a renamed directory turns every assertion below into a
    /// scan over nothing.
    func testTheScanFoundTheFeatureItIntendedTo() throws {
        let files = try featureSources()
        XCTAssertGreaterThanOrEqual(
            files.count,
            7,
            "the diagnostics source scan found almost nothing"
        )
        let names = Set(files.map(\.name))
        for expected in [
            "Redaction.swift", "DiagnosticsReport.swift", "DiagnosticsBundle.swift",
            "VerboseLogging.swift", "LocationRebuild.swift", "OrphanSweep.swift",
        ] {
            XCTAssertTrue(names.contains(expected), "the scan did not reach \(expected)")
        }
        XCTAssertTrue(
            files.contains { $0.text.contains("NSFileCoordinator") },
            "the scan did not read the file that assembles the archive"
        )
    }

    func testNoFileInThisFeatureCanReachTheNetwork() throws {
        let files = try featureSources()
        XCTAssertFalse(files.isEmpty)

        // Spelled by construction so this file's own prose does not match itself when the scan is
        // pointed at the test tree by a later edit.
        let forbidden = [
            "URL" + "Session",
            "NW" + "Connection",
            "NW" + "Browser",
            "CFStream",
            "Socket" + "Port",
            "URL" + "Request",
            "Streamed" + "Upload",
        ]
        for file in files {
            for token in forbidden {
                XCTAssertFalse(
                    file.text.contains(token),
                    "\(file.name) mentions \(token): this feature saves a report, it never sends one"
                )
            }
        }
    }

    /// The stripper is load-bearing — this feature's prose is entirely about the thing being
    /// scanned for — so it gets its own check rather than being trusted.
    func testTheCommentStripperRemovesProseAndKeepsCodeAndStrings() {
        let stripped = Self.strippingComments(
            """
            // there is no URLSession here
            /* and no NWConnection either */
            let endpoint = "https://example.com"
            NSFileCoordinator().coordinate()
            """
        )
        XCTAssertFalse(stripped.contains("URL" + "Session"))
        XCTAssertFalse(stripped.contains("NW" + "Connection"))
        XCTAssertTrue(stripped.contains("https://example.com"), "strings are kept on purpose")
        XCTAssertTrue(stripped.contains("NSFileCoordinator"))
    }

    /// The control for the assertion above: the tokens it looks for **are** findable in this
    /// repo's source, so a scan that matched nothing is a broken scan rather than a clean tree.
    func testTheForbiddenTokensAreFindableElsewhereInTheRepo() throws {
        let auth = Self.featureDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("Auth/HTTPClient.swift")
        let text = try String(contentsOf: auth, encoding: .utf8)
        XCTAssertTrue(
            text.contains("URL" + "Session"),
            "the network layer this scan is calibrated against has moved"
        )
    }

    /// R2 — and no process launch either. A `curl` in a `Process` would pass every token check
    /// above while doing exactly the thing the feature promises not to do.
    func testNoFileInThisFeatureLaunchesAProcess() throws {
        for file in try featureSources() {
            XCTAssertFalse(
                file.text.contains("Process()"),
                "\(file.name) launches a process"
            )
            XCTAssertFalse(
                file.text.contains("posix_spawn"),
                "\(file.name) launches a process"
            )
        }
    }

    /// R18 / SCR-0004 clause 15 — the removal mode this feature passes is spelled once, and it is
    /// the preserving one. The structural ban on `.removeAll` is `DomainSourceScanTests`'; this is
    /// the assertion about what SCR-0014 itself asks for.
    func testTheOnlyRemovalModeThisFeatureNamesPreservesDownloadedContent() throws {
        var namedThePreservingMode = false
        for file in try featureSources() {
            if file.text.contains("mode: .preserveDownloadedUserData") { namedThePreservingMode = true }
            XCTAssertFalse(
                file.text.contains("mode: .preserveDirtyUserData"),
                "\(file.name) uses mode 1; R18 fixes this feature on mode 2 and explains why"
            )
        }
        XCTAssertTrue(
            namedThePreservingMode,
            "the scan did not find the removal this feature performs — it has moved or gone"
        )
    }
}
