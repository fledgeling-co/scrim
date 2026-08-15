import Foundation
import XCTest

@testable import AppCore

/// AC10a, AC11, AC12 and AC13 — the criteria that are properties of the committed source rather
/// than of a running program.
///
/// **Every one of them is a negative assertion, and every one carries a positive control**, for
/// the reason AC10 and AC11 both spell out: a scan of a tree it failed to find, or a parse of a
/// file that was not there, reports exactly the same clean result as a codebase that is correct.
/// The controls are what separate "we looked and it is not there" from "we did not look".
final class DomainSourceScanTests: XCTestCase {
    // MARK: - Locating the tree

    private static var macAppRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Domains
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
    }

    /// **Product source only** — the test target is excluded by construction, because clause 15's
    /// sanctioned `.removeAll` is a fixture-teardown call in a test.
    private static let productSourceDirectories = [
        "Sources/AppCore", "Sources/AppUI", "Sources/AppMain", "Sources/SyncStore",
        "Sources/FileProviderExtension",
    ]

    private struct SourceFile {
        let path: String
        /// Comment- and string-free code. A doc comment explaining why `.removeAll` is banned
        /// must not read as a call site, and neither must a message mentioning it.
        let code: String
    }

    private func productSources() throws -> [SourceFile] {
        var files: [SourceFile] = []
        for directory in Self.productSourceDirectories {
            let root = Self.macAppRoot.appendingPathComponent(directory, isDirectory: true)
            guard
                let enumerator = FileManager.default.enumerator(
                    at: root,
                    includingPropertiesForKeys: nil
                )
            else { continue }
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let source = try String(contentsOf: url, encoding: .utf8)
                files.append(
                    SourceFile(
                        path: url.path.replacingOccurrences(
                            of: Self.macAppRoot.path + "/",
                            with: ""
                        ),
                        code: Self.strippingCommentsAndStrings(source)
                    )
                )
            }
        }
        return files
    }

    /// A single pass that removes `//` comments, `/* */` comments and string literals. Crude, and
    /// deliberately so: it errs toward removing too much, which can only ever make a negative
    /// assertion weaker in ways the positive controls then catch.
    private static func strippingCommentsAndStrings(_ source: String) -> String {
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
                } else if character == "\"" {
                    state = .string
                } else {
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
                if character == "\\" {
                    index = next
                } else if character == "\"" {
                    state = .code
                }
            }
            index = source.index(after: index)
        }
        return output
    }

    private enum ScanState { case code, lineComment, blockComment, string }

    // MARK: - The shared positive control

    /// The control every negative assertion below leans on: the scan must **find** the two
    /// preserve-mode call sites it expects. A grep over a tree with no Swift in it — a moved
    /// directory, a renamed target, a `#filePath` that no longer resolves — otherwise passes
    /// clean and proves nothing at all.
    func testTheScanFindsTheSourceItIntendedTo() throws {
        let files = try productSources()
        XCTAssertGreaterThan(files.count, 20, "the product source scan found almost nothing")

        let code = files.map(\.code).joined(separator: "\n")
        XCTAssertTrue(
            code.contains(".preserveDownloadedUserData"),
            "the scan did not find the keep-downloads call site it is calibrated against"
        )
        XCTAssertTrue(
            code.contains(".preserveDirtyUserData"),
            "the scan did not find the remove-downloads call site it is calibrated against"
        )
        XCTAssertTrue(
            files.contains { $0.path.hasSuffix("Sources/AppCore/Domains/DomainCoordinator.swift") },
            "the scan did not reach the file that issues both removals"
        )
    }

    /// The comment stripper is load-bearing for AC11 and AC12 — this file's own subject matter
    /// appears in prose all over the product source — so it gets its own check rather than being
    /// trusted.
    func testTheCommentStripperRemovesProseAndKeepsCode() {
        let stripped = Self.strippingCommentsAndStrings(
            """
            // mode: .removeAll is banned
            /* and .removeAll here too */
            let message = "never .removeAll"
            call(mode: .preserveDirtyUserData)
            """
        )
        XCTAssertFalse(stripped.contains(".removeAll"))
        XCTAssertTrue(stripped.contains(".preserveDirtyUserData"))
    }

    // MARK: - AC11

    func testNoProductCallSitePassesRemoveAllOrCallsRemoveAllDomains() throws {
        for file in try productSources() {
            XCTAssertFalse(
                file.code.contains("removeAllDomains"),
                "\(file.path) calls removeAllDomains — it would deregister every Scrim domain (R15)"
            )
            // `.removeAll(` is `Array.removeAll()`, a different thing spelled the same way. The
            // banned form is the removal mode: `.removeAll` used as a value.
            let pattern = try NSRegularExpression(pattern: #"\.removeAll(?!\s*\()"#)
            let range = NSRange(file.code.startIndex..., in: file.code)
            XCTAssertEqual(
                pattern.numberOfMatches(in: file.code, range: range),
                0,
                "\(file.path) passes .removeAll — items with unsynced local changes must survive both removal choices (R14)"
            )
        }
    }

    /// The stronger half, and the reason AC11 can be asserted at all rather than merely grepped:
    /// `DomainRemovalMode` has two cases where the framework enum has three, so a product call
    /// site *cannot* name the banned mode.
    func testTheProductRemovalModeTypeCannotExpressRemoveAll() throws {
        let source = try String(
            contentsOf: Self.macAppRoot.appendingPathComponent(
                "Sources/AppCore/Domains/DomainManaging.swift"
            ),
            encoding: .utf8
        )
        let code = Self.strippingCommentsAndStrings(source)
        XCTAssertTrue(code.contains("case preserveDownloadedUserData"))
        XCTAssertTrue(code.contains("case preserveDirtyUserData"))
        XCTAssertFalse(
            code.contains("case removeAll"),
            "adding the case would make the ban a convention again"
        )
    }

    // MARK: - AC12

    func testEveryTestingModesAssignmentIsInsideADebugGuard() throws {
        var found = 0
        for file in try productSources() {
            let lines = file.code.components(separatedBy: .newlines)
            var debugDepth = 0
            var conditionalStack: [Bool] = []

            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#if") {
                    let isDebug = trimmed.contains("DEBUG")
                    conditionalStack.append(isDebug)
                    if isDebug { debugDepth += 1 }
                } else if trimmed.hasPrefix("#endif") {
                    if let wasDebug = conditionalStack.popLast(), wasDebug { debugDepth -= 1 }
                } else if trimmed.contains("testingModes") {
                    found += 1
                    XCTAssertGreaterThan(
                        debugDepth,
                        0,
                        """
                        \(file.path) assigns testingModes outside a #if DEBUG block. Apple: \
                        "you must remove it before you submit your app to TestFlight or the Mac \
                        App Store" (R20).
                        """
                    )
                }
            }
        }
        // The positive control for this scan specifically: there **is** an assignment, and the
        // scan saw it. Zero would mean the guard is protecting nothing.
        XCTAssertGreaterThan(found, 0, "no testingModes assignment found — the scan is broken")
    }

    // MARK: - AC13

    /// No `try!`, `as!` or force-unwrap on the path between launch and the completion handlers.
    ///
    /// Scoped to the files on that path rather than the whole product, so the assertion is about
    /// what R9 is about — a launch that crashes because a domain would not register.
    func testNoForceUnwrapOnTheDomainRegistrationPath() throws {
        let onThePath = try productSources().filter {
            $0.path.contains("Sources/AppCore/Domains/")
                || $0.path.contains("Sources/FileProviderExtension/")
        }
        XCTAssertGreaterThan(onThePath.count, 5, "the registration-path scan found almost nothing")

        // `!=` and `!x` are not force-unwraps; `try!`, `as!` and `something!` are.
        let forbidden = try [
            NSRegularExpression(pattern: #"\btry!"#),
            NSRegularExpression(pattern: #"\bas!"#),
            NSRegularExpression(pattern: #"[A-Za-z0-9_\)\]]!(?![=!])"#),
        ]
        for file in onThePath {
            for pattern in forbidden {
                let range = NSRange(file.code.startIndex..., in: file.code)
                let matches = pattern.matches(in: file.code, range: range).map {
                    String(file.code[Range($0.range, in: file.code)!])
                }
                XCTAssertTrue(
                    matches.isEmpty,
                    "\(file.path) force-unwraps on the domain registration path: \(matches) (R9/AC13)"
                )
            }
        }
    }

    /// The control for AC13: the scan must be able to see a force-unwrap. Without this, a broken
    /// regex reports every file clean.
    func testTheForceUnwrapScanDetectsOneWhereItExists() throws {
        let pattern = try NSRegularExpression(pattern: #"[A-Za-z0-9_\)\]]!(?![=!])"#)
        let sample = "let value = optional!"
        XCTAssertEqual(
            pattern.numberOfMatches(in: sample, range: NSRange(sample.startIndex..., in: sample)),
            1
        )
        let notAForceUnwrap = "if a != b, !flag { }"
        XCTAssertEqual(
            pattern.numberOfMatches(
                in: notAForceUnwrap,
                range: NSRange(notAForceUnwrap.startIndex..., in: notAForceUnwrap)
            ),
            0
        )
    }
}

/// AC10a — the entitlements files, read as committed artifacts.
///
/// Two reads, because the negative assertion alone passes vacuously: an unsigned or
/// ad-hoc-signed binary has no entitlements at all, and this repo injects `DEVELOPMENT_TEAM` from
/// the environment, so a machine without credentials produces exactly that. The positive keys are
/// the control — their absence means the file was not found or not parsed, and the test fails
/// rather than passing on an empty read.
///
/// AC10b (`codesign -d --entitlements -` on the Release binaries) needs signing credentials and
/// is on the device checklist.
final class DomainEntitlementsTests: XCTestCase {
    private func signingDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Domains
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Signing", isDirectory: true)
    }

    private func plist(_ name: String) throws -> [String: Any] {
        let url = signingDirectory().appendingPathComponent(name)
        let data = try Data(contentsOf: url)
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try XCTUnwrap(object as? [String: Any], "\(name) is not a plist dictionary")
    }

    private static let testingModeKey = "com.apple.developer.fileprovider.testing-mode"

    func testBothReleaseEntitlementsFilesAreSandboxedAndCarryNoTestingMode() throws {
        for name in ["App.entitlements", "Extension.entitlements"] {
            let entitlements = try plist(name)
            // The positive control.
            XCTAssertEqual(
                entitlements["com.apple.security.app-sandbox"] as? Bool,
                true,
                "\(name) parsed but has no sandbox key — the read found the wrong file"
            )
            XCTAssertEqual(
                entitlements["com.apple.security.application-groups"] as? [String],
                [SharedIdentifiers.appGroup],
                "\(name) must share the store container the other process uses"
            )
            XCTAssertEqual(
                entitlements["keychain-access-groups"] as? [String],
                [SharedIdentifiers.keychainAccessGroup]
            )
            // The negative one.
            XCTAssertNil(
                entitlements[Self.testingModeKey],
                """
                \(name) carries the File Provider testing-mode entitlement. Apple: "you must \
                remove it before you submit your app to TestFlight or the Mac App Store" (R20).
                """
            )
        }
    }

    /// The other half of AC10a's control: the testing-mode key exists *somewhere*, in the
    /// Debug-only files. If it existed nowhere, the assertion above would be true of a repo that
    /// simply never wrote it, and the device lane would be silently unrunnable.
    func testTheDebugEntitlementsCarryTestingModeAndNothingElseDoes() throws {
        for name in ["App-Debug.entitlements", "Extension-Debug.entitlements"] {
            let entitlements = try plist(name)
            XCTAssertEqual(entitlements["com.apple.security.app-sandbox"] as? Bool, true)
            XCTAssertEqual(
                entitlements[Self.testingModeKey] as? Bool,
                true,
                "\(name) is the file that makes the device suite runnable"
            )
        }
    }

    /// R1 — the extension's Info.plist declares the non-UI File Provider extension point and the
    /// principal class the target builds, and joins the same App Group. A mismatch here does not
    /// crash: it hands the two processes different container URLs, and the symptom is a
    /// registered location that looks empty.
    func testTheExtensionInfoPlistDeclaresTheFileProviderExtensionPoint() throws {
        let info = try plist("Info-Extension.plist")
        let extensionDictionary = try XCTUnwrap(info["NSExtension"] as? [String: Any])
        XCTAssertEqual(
            extensionDictionary["NSExtensionPointIdentifier"] as? String,
            "com.apple.fileprovider-nonui"
        )
        XCTAssertEqual(
            extensionDictionary["NSExtensionPrincipalClass"] as? String,
            "$(PRODUCT_MODULE_NAME).FileProviderExtension"
        )
        XCTAssertEqual(
            extensionDictionary["NSExtensionFileProviderDocumentGroup"] as? String,
            SharedIdentifiers.appGroup
        )
    }

    /// R1 — the target exists, is embedded in the app, and carries the bundle id the spec names.
    /// Asserted against `project.yml`, which is the source of truth; the `.xcodeproj` is
    /// generated and gitignored.
    func testProjectYamlDeclaresTheEmbeddedExtensionTarget() throws {
        let url = signingDirectory()
            .deletingLastPathComponent()
            .appendingPathComponent("project.yml")
        let contents = try String(contentsOf: url, encoding: .utf8)

        XCTAssertTrue(contents.contains("ScrimFileProvider:"), "the extension target must exist")
        XCTAssertTrue(contents.contains("type: app-extension"))
        XCTAssertTrue(contents.contains("PRODUCT_BUNDLE_IDENTIFIER: scrim.fledgeling.app.fileprovider"))
        XCTAssertTrue(
            contents.contains("- target: ScrimFileProvider"),
            "the extension must be embedded in the app, or the system cannot find the provider"
        )
        XCTAssertTrue(
            contents.contains("CODE_SIGN_ENTITLEMENTS: Signing/App-Debug.entitlements"),
            "Debug must use the testing-mode file"
        )
        XCTAssertTrue(
            contents.contains("CODE_SIGN_ENTITLEMENTS: Signing/App.entitlements"),
            "Release must use the file with no testing-mode key"
        )
        XCTAssertTrue(contents.contains("macOS: \"14.0\""), "R1 keeps the 14.0 floor")
    }
}
