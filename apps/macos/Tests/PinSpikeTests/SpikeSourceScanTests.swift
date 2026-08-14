import Foundation
import XCTest

@testable import PinSpike

#if SCRIM_PIN_SPIKE

    /// Rules a type system cannot express, asserted over the tree.
    ///
    /// Every scan here carries a **positive control**, because the failure mode of a scan is that it
    /// reads nothing and reports a clean tree — and a scan over a spike is exactly where nobody
    /// would notice.
    ///
    /// Comments are stripped before matching, following `FetchSourceScanTests`: several of these
    /// files *document* the API they must not use, and a raw-text scan would fail on its own
    /// explanation of why it passes. The way anyone would fix that is by deleting the explanation.
    final class SpikeSourceScanTests: XCTestCase {
        private var macosDirectory: URL {
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()  // PinSpikeTests
                .deletingLastPathComponent()  // Tests
                .deletingLastPathComponent()  // apps/macos
        }

        private var sourcesDirectory: URL {
            macosDirectory.appendingPathComponent("Sources", isDirectory: true)
        }

        private func swiftFiles(under directory: URL) throws -> [URL] {
            guard
                let walker = FileManager.default.enumerator(
                    at: directory,
                    includingPropertiesForKeys: nil
                )
            else { return [] }
            return walker.compactMap { $0 as? URL }
                .filter { $0.pathExtension == "swift" }
                .sorted { $0.path < $1.path }
        }

        private func code(at url: URL) throws -> String {
            Self.stripComments(try String(contentsOf: url, encoding: .utf8))
        }

        // MARK: - The spike cannot ship (R1, R22, AC14)

        /// Every source under `Sources/PinSpike/` opens `#if SCRIM_PIN_SPIKE`. A file that forgot
        /// would compile in Release, which is what "nothing ships" has to mean at the file level.
        func testEveryPinSpikeSourceIsGated() throws {
            let files = try swiftFiles(
                under: sourcesDirectory.appendingPathComponent("PinSpike", isDirectory: true)
            )
            XCTAssertGreaterThanOrEqual(files.count, 12, "the scan found nothing to scan")
            for url in files {
                let text = try String(contentsOf: url, encoding: .utf8)
                let firstDirective =
                    text.split(separator: "\n")
                    .first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#if") }?
                    .trimmingCharacters(in: .whitespaces)
                XCTAssertEqual(
                    firstDirective,
                    "#if SCRIM_PIN_SPIKE",
                    "\(url.lastPathComponent) is not gated"
                )
            }
        }

        /// **No shipping target references the spike.** This is the guarantee, and it is stronger
        /// than the build-configuration define: a target that cannot see `PinSpike` cannot ship a
        /// spike symbol however the conditions are set.
        ///
        /// It is also a deliberate, stated divergence from one line of the plan, which wired
        /// `PinSpike` into `ScrimFileProvider`. Linking it would put a spike dependency on the
        /// shipping extension in *both* configurations and trade this property for a device hook
        /// nothing in this change can exercise. The hook is device-lane work, recorded as such in
        /// `docs/decisions/recursive-offline.md`.
        func testNoShippingSourceImportsPinSpike() throws {
            for module in ["AppCore", "AppUI", "AppMain", "FileProviderExtension", "SyncStore"] {
                let directory = sourcesDirectory.appendingPathComponent(module, isDirectory: true)
                for url in try swiftFiles(under: directory) {
                    XCTAssertFalse(
                        try code(at: url).contains("import PinSpike"),
                        "\(module)/\(url.lastPathComponent) imports the spike"
                    )
                }
            }
        }

        /// `Package.swift` keeps `PinSpike` out of every shipping target's dependency list, and out
        /// of the products a consumer could link.
        func testPackageManifestKeepsTheSpikeOutOfShippingTargets() throws {
            let manifest = try String(
                contentsOf: macosDirectory.appendingPathComponent("Package.swift"),
                encoding: .utf8
            )
            XCTAssertTrue(manifest.contains("name: \"PinSpike\""), "the scan found no spike target")
            // The shipping products are the three libraries; a `PinSpike` product would let an
            // Xcode target link it.
            XCTAssertFalse(
                manifest.contains(".library(name: \"PinSpike\""),
                "PinSpike is exposed as a product, which makes it linkable by a shipping target"
            )
            for shipping in ["AppCore", "AppUI", "SyncStore", "FileProviderExtension"] {
                let pattern = "name: \"\(shipping)\""
                guard let range = manifest.range(of: pattern) else {
                    return XCTFail("no \(shipping) target in Package.swift")
                }
                // The dependency list follows the name within the same target literal.
                let tail = manifest[range.upperBound...].prefix(400)
                XCTAssertFalse(
                    tail.contains("\"PinSpike\""),
                    "\(shipping) depends on PinSpike"
                )
            }
        }

        /// `project.yml` carries `SCRIM_PIN_SPIKE` under `Debug` and **never** under `Release` or
        /// `base`, for both Xcode targets. Same evidence shape as SCR-0002's entitlement test,
        /// which already asserts AC14's file half.
        func testProjectYmlDefinesTheSpikeOnlyUnderDebug() throws {
            let text = try String(
                contentsOf: macosDirectory.appendingPathComponent("project.yml"),
                encoding: .utf8
            )
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            var occurrences = 0
            for (index, line) in lines.enumerated() where line.contains("SCRIM_PIN_SPIKE") {
                occurrences += 1
                // Walk back to the nearest configuration key at a shallower indent.
                var configuration: String?
                var cursor = index - 1
                while cursor >= 0, configuration == nil {
                    let candidate = lines[cursor].trimmingCharacters(in: .whitespaces)
                    if candidate == "Debug:" || candidate == "Release:" || candidate == "base:" {
                        configuration = String(candidate.dropLast())
                    }
                    cursor -= 1
                }
                XCTAssertEqual(
                    configuration,
                    "Debug",
                    "SCRIM_PIN_SPIKE appears under \(configuration ?? "no configuration")"
                )
            }
            XCTAssertEqual(
                occurrences,
                2,
                "expected the define on both Xcode targets, found \(occurrences)"
            )
            XCTAssertFalse(
                text.contains("product: PinSpike"),
                "an Xcode target links PinSpike"
            )
        }

        /// AC14's file half, restated for this feature: the Release entitlement files carry no
        /// testing-mode key. SCR-0002 owns the general assertion; this one exists so that a change
        /// made *for the spike* cannot quietly add it.
        func testReleaseEntitlementsCarryNoTestingModeKey() throws {
            let signing = macosDirectory.appendingPathComponent("Signing", isDirectory: true)
            for name in ["App.entitlements", "Extension.entitlements"] {
                let text = try String(
                    contentsOf: signing.appendingPathComponent(name),
                    encoding: .utf8
                )
                XCTAssertFalse(
                    text.contains("com.apple.developer.fileprovider.testing-mode"),
                    "\(name) carries the testing-mode entitlement"
                )
            }
            // Positive control: the Debug files are where it does appear, so a scan that matched
            // nothing anywhere would be caught here.
            let debugText = try String(
                contentsOf: signing.appendingPathComponent("Extension-Debug.entitlements"),
                encoding: .utf8
            )
            XCTAssertTrue(
                debugText.contains("com.apple.developer.fileprovider.testing-mode"),
                "the scan reads no entitlement files at all"
            )
        }

        // MARK: - Corpus independence (R3)

        /// `ScrimPinCorpus` imports Foundation and nothing of ours. The independence *is* the
        /// evidence behind AC6: a manifest written by the code under test is the self-computed
        /// floor the out-of-family review found.
        func testTheCorpusGeneratorImportsNothingUnderTest() throws {
            let files = try swiftFiles(
                under: sourcesDirectory.appendingPathComponent("ScrimPinCorpus", isDirectory: true)
            )
            XCTAssertFalse(files.isEmpty, "the scan found no corpus generator")
            for url in files {
                let source = try code(at: url)
                for forbidden in ["import PinSpike", "import AppCore", "import SyncStore",
                    "import AppUI", "import GRDB",
                ] {
                    XCTAssertFalse(
                        source.contains(forbidden),
                        "\(url.lastPathComponent) has \(forbidden) — the manifest would no longer "
                            + "be recorded independently of the code under test"
                    )
                }
                // Positive control: it does import something, so the scan is reading the file.
                XCTAssertTrue(source.contains("import Foundation"))
            }
        }

        // MARK: - R16 / AC12's structural half

        /// Nothing on either arm's byte path buffers a body. A regression guard, not the proof —
        /// the 64 MB measurement in `SpikeArmTests` is the evidence, because a scan passes just as
        /// happily on a path that never runs.
        func testNoSpikeSourceBuffersABody() throws {
            let files = try swiftFiles(
                under: sourcesDirectory.appendingPathComponent("PinSpike", isDirectory: true)
            )
            var sawDownloadAPI = false
            for url in files {
                let source = try code(at: url)
                if source.contains("session.download(") || source.contains("URLSessionDownloadTask")
                {
                    sawDownloadAPI = true
                }
                for forbidden in [
                    "URLSessionDataTask", "session.data(", "URLSession.shared.data(",
                    "readDataToEndOfFile",
                ] {
                    XCTAssertFalse(
                        source.contains(forbidden),
                        "\(url.lastPathComponent) uses \(forbidden), which buffers the body"
                    )
                }
                // `Data(contentsOf:` is allowed only with `.mappedIfSafe`, which is a mapping
                // rather than a resident read.
                var searchRange = source.startIndex..<source.endIndex
                while let hit = source.range(of: "Data(contentsOf:", range: searchRange) {
                    let window = source[hit.lowerBound..<source.index(
                        hit.lowerBound,
                        offsetBy: min(140, source.distance(from: hit.lowerBound, to: source.endIndex))
                    )]
                    XCTAssertTrue(
                        window.contains(".mappedIfSafe"),
                        "\(url.lastPathComponent) reads a file resident: \(window.prefix(90))"
                    )
                    searchRange = hit.upperBound..<source.endIndex
                }
            }
            XCTAssertTrue(
                sawDownloadAPI,
                "the scan matched this feature's files but saw no streaming download API — the "
                    + "absence it asserts would then be the absence of a path, not of buffering"
            )
        }

        /// Arm A issues no download request, asserted in the file as well as in the type. The type
        /// half (`SpikeArmTests`) proves it holds no seam; this half proves nobody reached around
        /// it.
        func testArmASourceRequestsNoDownload() throws {
            let source = try code(
                at: sourcesDirectory
                    .appendingPathComponent("PinSpike", isDirectory: true)
                    .appendingPathComponent("SpikeArmA.swift")
            )
            XCTAssertFalse(source.contains("requestDownload"))
            XCTAssertFalse(source.contains("SpikeDownloadRequesting"))
            // Positive control — the file is being read, and it is the arm.
            XCTAssertTrue(source.contains("downloadEagerlyAndKeepDownloaded"))
        }

        /// R14 — no source **reads** a per-item `isDownloading` / `isDownloaded` flag. They are
        /// ignored on a replicated extension, so an arm measured through them reports the same
        /// non-signal whatever it did, and a measurement that cannot distinguish the arms is worse
        /// than none because it looks like data.
        ///
        /// String literals are stripped as well as comments here, because the files that must not
        /// read the flags are exactly the files that *record why* — `SpikeProgressSignals` carries
        /// the reason as its value, and a raw scan would fail on the sentence explaining the rule.
        func testNoSpikeSourceMeasuresIsDownloadingOrIsDownloaded() throws {
            var scanned = 0
            for url in try swiftFiles(
                under: sourcesDirectory.appendingPathComponent("PinSpike", isDirectory: true)
            ) {
                let source = Self.stripStringLiterals(try code(at: url))
                scanned += 1
                XCTAssertFalse(
                    source.contains("isDownloading") || source.contains("isDownloaded"),
                    "\(url.lastPathComponent) reads a per-item download flag"
                )
            }
            XCTAssertGreaterThanOrEqual(scanned, 12, "the scan found nothing to scan")
            // Positive control: the reason IS recorded, in the value the record carries.
            XCTAssertTrue(
                SpikeRunRecord.standingCaveats.contains {
                    $0.contains("isDownloading/isDownloaded")
                }
            )
        }

        // MARK: - Comment stripping

        static func stripComments(_ source: String) -> String {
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

        /// Removes the contents of `"…"` and `"""…"""` literals, leaving the quotes. Used only by
        /// the R14 scan, where the rule's own explanation lives in a value rather than a comment.
        static func stripStringLiterals(_ source: String) -> String {
            var output = ""
            var index = source.startIndex
            var inMultiline = false
            var inSingle = false
            while index < source.endIndex {
                let remainder = source[index...]
                if !inSingle, remainder.hasPrefix("\"\"\"") {
                    inMultiline.toggle()
                    output.append("\"\"\"")
                    index = source.index(index, offsetBy: 3)
                    continue
                }
                let character = source[index]
                if inMultiline {
                    if character == "\n" { output.append(character) }
                    index = source.index(after: index)
                    continue
                }
                if character == "\\", inSingle, source.index(after: index) < source.endIndex {
                    index = source.index(index, offsetBy: 2)
                    continue
                }
                if character == "\"" {
                    inSingle.toggle()
                    output.append(character)
                    index = source.index(after: index)
                    continue
                }
                if !inSingle { output.append(character) }
                index = source.index(after: index)
            }
            return output
        }

        /// The stripper itself, because every scan above rests on it and a stripper that ate
        /// everything would make all of them pass.
        func testTheCommentStripperKeepsCodeAndDropsComments() {
            let source = """
                // requestDownload in a line comment
                let kept = 1
                /* requestDownload in a block */
                let alsoKept = 2
                """
            let stripped = Self.stripComments(source)
            XCTAssertFalse(stripped.contains("requestDownload"))
            XCTAssertTrue(stripped.contains("let kept = 1"))
            XCTAssertTrue(stripped.contains("let alsoKept = 2"))
        }

        func testTheLiteralStripperKeepsCodeAndDropsLiteralText() {
            let source = "let note = \"isDownloading is ignored\"\nlet read = item.isDownloading"
            let stripped = Self.stripStringLiterals(source)
            XCTAssertTrue(stripped.contains("item.isDownloading"), "code must survive")
            XCTAssertFalse(stripped.contains("is ignored"), "literal text must not")
            XCTAssertTrue(stripped.contains("let note ="))
        }
    }

#endif
