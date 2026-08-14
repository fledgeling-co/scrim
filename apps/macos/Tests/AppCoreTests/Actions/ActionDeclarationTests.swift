import Foundation
import PredicateExceptionShim
import XCTest

@testable import AppCore

/// AC1, AC2, AC4, AC13 — the artifacts the compiler never reads.
///
/// **The menu is decided by strings in two bundles that `swift build` does not open.** Every way
/// one of those strings can be wrong is silence: a missing predicate hides the action, a malformed
/// one hides the action, a key nobody published makes the comparison nil and hides the action, and
/// the wrong plist nesting hides all seven at once. So `ActionCatalog` is the source of truth and
/// both committed plists are checked against it in *both* directions.
final class ActionDeclarationTests: XCTestCase {
    // MARK: - Reading the committed artifacts

    private func signingDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Actions
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
            .appendingPathComponent("Signing", isDirectory: true)
    }

    private struct DeclaredAction {
        let identifier: String
        let name: String?
        let rule: String?
    }

    /// The actions a bundle declares, read the way the system would: `NSExtension` →
    /// `NSExtensionFileProviderActions`.
    private func declaredActions(in plistName: String) throws -> [DeclaredAction] {
        let url = signingDirectory().appendingPathComponent(plistName)
        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            "\(plistName) is not a plist dictionary"
        )
        let extensionDict = try XCTUnwrap(
            root["NSExtension"] as? [String: Any],
            "\(plistName) has no NSExtension dictionary"
        )
        let actions = try XCTUnwrap(
            extensionDict["NSExtensionFileProviderActions"] as? [[String: Any]],
            """
            \(plistName) declares no NSExtensionFileProviderActions under NSExtension. \
            This is the wrong-nesting failure: it hides every action at once and looks \
            identical to a build problem.
            """
        )
        return actions.map {
            DeclaredAction(
                identifier: $0["NSExtensionFileProviderActionIdentifier"] as? String ?? "",
                name: $0["NSExtensionFileProviderActionName"] as? String,
                rule: $0["NSExtensionFileProviderActionActivationRule"] as? String
            )
        }
    }

    private func plistDictionary(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: signingDirectory().appendingPathComponent(name))
        return try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
    }

    private static let bundles: [(plist: String, receiver: ActionReceiver)] = [
        ("Info-Extension.plist", .fileProviderExtension),
        ("Info-ExtensionUI.plist", .fileProviderUIExtension),
    ]

    // MARK: - AC1 / AC4

    /// The parser has to be able to *find* actions before its clean result means anything: a
    /// parser looking at the wrong key, the wrong nesting or the wrong file reports a tidy empty
    /// tree, and every assertion below would then pass against a bundle declaring nothing.
    func testBothBundlesDeclareActionsAtAll() throws {
        for bundle in Self.bundles {
            let actions = try declaredActions(in: bundle.plist)
            XCTAssertFalse(
                actions.isEmpty,
                "\(bundle.plist) yielded zero actions — the parser or the nesting is wrong"
            )
        }
    }

    /// AC4 — no orphan declaration and no orphan handler, per bundle. Set equality in both
    /// directions, so an action added to the catalog and forgotten in a plist fails here rather
    /// than becoming a handler nothing can reach.
    func testEveryDeclarationMatchesTheCatalogInBothDirections() throws {
        for bundle in Self.bundles {
            let declared = Set(try declaredActions(in: bundle.plist).map(\.identifier))
            let expected = Set(
                ActionCatalog.declarations(for: bundle.receiver).map(\.identifier.rawValue)
            )
            XCTAssertEqual(
                declared,
                expected,
                """
                \(bundle.plist) and ActionCatalog disagree. \
                Declared but unhandled: \(declared.subtracting(expected).sorted()). \
                Handled but undeclared: \(expected.subtracting(declared).sorted()).
                """
            )
        }
    }

    /// R5 — an action is declared exactly once, in the target whose process receives it. The
    /// declaring target *is* the receiver, so a duplicate declaration is not redundancy, it is
    /// two different processes claiming one identifier.
    func testNoActionIsDeclaredInBothBundles() throws {
        let nonUI = Set(try declaredActions(in: "Info-Extension.plist").map(\.identifier))
        let ui = Set(try declaredActions(in: "Info-ExtensionUI.plist").map(\.identifier))
        XCTAssertTrue(
            nonUI.isDisjoint(with: ui),
            "declared in both bundles: \(nonUI.intersection(ui).sorted())"
        )
        XCTAssertEqual(
            nonUI.union(ui).count,
            ActionIdentifier.allCases.count,
            "every identifier in the enum is declared somewhere, and nothing else is"
        )
    }

    /// AC1 — a non-empty activation rule on every declared action, and a name key.
    ///
    /// An action with no predicate never appears in the menu. R2 is why "always show" is spelled
    /// `TRUEPREDICATE` rather than left out.
    func testEveryDeclaredActionCarriesANonEmptyRuleAndName() throws {
        for bundle in Self.bundles {
            for action in try declaredActions(in: bundle.plist) {
                let rule = action.rule ?? ""
                XCTAssertFalse(
                    rule.isEmpty,
                    "\(action.identifier) in \(bundle.plist) has no activation rule — it would never appear"
                )
                XCTAssertFalse((action.name ?? "").isEmpty, "\(action.identifier) has no name")
            }
        }
    }

    /// The rule strings in the plists are byte-identical to the ones the catalog generates, so
    /// the two cannot drift into agreeing about which actions exist while disagreeing about when.
    func testDeclaredRulesAreTheOnesTheCatalogGenerates() throws {
        for bundle in Self.bundles {
            let declared = try declaredActions(in: bundle.plist)
            for expected in ActionCatalog.declarations(for: bundle.receiver) {
                let match = declared.first { $0.identifier == expected.identifier.rawValue }
                let actual = try XCTUnwrap(match, "\(expected.identifier.rawValue) missing")
                XCTAssertEqual(actual.rule, expected.rule.format, "rule drift on \(expected.identifier.rawValue)")
                XCTAssertEqual(actual.name, expected.nameKey, "name drift on \(expected.identifier.rawValue)")
            }
        }
    }

    /// R3 — rules test `userInfo` keys only. Referencing a path or a filename would tie the menu
    /// to something that is not the item's identity: File Provider compares filenames
    /// case-insensitively and Drive does not, and a Drive item's identity is its `fileId`.
    func testNoRuleReferencesAPathOrFilename() {
        for declaration in ActionCatalog.all {
            let format = declaration.rule.format
            for forbidden in ["filename", "path", "displayName", "contentType"] {
                XCTAssertFalse(
                    format.contains(forbidden),
                    "\(declaration.identifier.rawValue) references \(forbidden)"
                )
            }
        }
    }

    /// The trap the whole feature is arranged around: an unpublished `userInfo` key is nil, and
    /// `nil == NO` is false, so a rule spelled `== NO` hides its action on every item the pin
    /// engine has not reached. `ActivationRule` cannot express it — this asserts none reached the
    /// artifacts by another route.
    func testNoRuleComparesAgainstNO() throws {
        for declaration in ActionCatalog.all {
            XCTAssertFalse(
                declaration.rule.format.contains("== NO"),
                "\(declaration.identifier.rawValue) uses `== NO`, which is false for an absent key"
            )
        }
        for bundle in Self.bundles {
            for action in try declaredActions(in: bundle.plist) {
                XCTAssertFalse((action.rule ?? "").contains("== NO"), action.identifier)
            }
        }
    }

    /// R5a — the system's own "Download Now" item is suppressed, so it cannot sit beside Keep
    /// Offline meaning something different.
    func testTheSystemDownloadEntryIsSuppressed() throws {
        let root = try plistDictionary("Info-Extension.plist")
        let extensionDict = try XCTUnwrap(root["NSExtension"] as? [String: Any])
        let value = extensionDict["NSExtensionFileProviderAllowsContextualMenuDownloadEntry"]
        XCTAssertEqual(
            value as? Bool,
            false,
            "left at its default the system draws its own Download Now beside Keep Offline"
        )
    }

    /// R4 — the plist carries a key, and the declaring target's `InfoPlist.strings` resolves it.
    /// A key with no entry renders as the key itself in the menu, which is a visible defect.
    func testEveryNameKeyResolvesInTheDeclaringTargetsStringsFile() throws {
        let resources = signingDirectory()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources", isDirectory: true)
        let files: [(ActionReceiver, URL)] = [
            (
                .fileProviderExtension,
                resources.appendingPathComponent("Extension/en.lproj/InfoPlist.strings")
            ),
            (
                .fileProviderUIExtension,
                resources.appendingPathComponent("ExtensionUI/en.lproj/InfoPlist.strings")
            ),
        ]
        for (receiver, url) in files {
            let data = try Data(contentsOf: url)
            let table = try XCTUnwrap(
                try PropertyListSerialization.propertyList(from: data, format: nil)
                    as? [String: String],
                "\(url.lastPathComponent) did not parse as a strings table"
            )
            let expected = Set(ActionCatalog.declarations(for: receiver).map(\.nameKey))
            XCTAssertEqual(
                Set(table.keys),
                expected,
                "\(url.lastPathComponent) and the catalog disagree about which names it supplies"
            )
            for value in table.values {
                XCTAssertFalse(value.isEmpty)
                XCTAssertFalse(
                    value.hasPrefix("app.scrim."),
                    "a name resolving to its own key would render as “\(value)” in the menu"
                )
            }
        }
    }

    // MARK: - AC2 — every rule parses

    /// `NSPredicate(format:)` raises `NSInvalidArgumentException` on a malformed format string,
    /// and Swift cannot catch an `NSException` — so this runs through the Objective-C shim.
    func testEveryRuleParsesAsAPredicate() throws {
        for declaration in ActionCatalog.all {
            let format = declaration.rule.format
            if let reason = ScrimPredicateShim.parseFailureReason(forFormat: format) {
                XCTFail("\(declaration.identifier.rawValue) does not parse: \(reason)\n\(format)")
            }
            XCTAssertNotNil(ScrimPredicateShim.predicate(withFormatOrNil: format))
        }
    }

    /// The positive control. Without it the check above passes on anything: if the shim were
    /// unwired, or `@try` silently succeeded, every rule would "parse" including a broken one.
    func testTheShimActuallyCatchesAMalformedRule() {
        let malformed = "SUBQUERY(fileproviderItems, $fileproviderItem, ==== YES).@count > 0"
        XCTAssertNil(
            ScrimPredicateShim.predicate(withFormatOrNil: malformed),
            "the shim let a malformed format through — AC2 would be a no-op"
        )
        XCTAssertNotNil(ScrimPredicateShim.parseFailureReason(forFormat: malformed))
    }

    /// Each rule is `TRUEPREDICATE` or the `fileproviderItems` SUBQUERY form (AC2's second half).
    func testEveryRuleIsTruePredicateOrASubquery() {
        for declaration in ActionCatalog.all {
            let format = declaration.rule.format
            XCTAssertTrue(
                format == "TRUEPREDICATE" || format.contains("SUBQUERY(fileproviderItems,"),
                "\(declaration.identifier.rawValue): \(format)"
            )
        }
    }

    // MARK: - AC13 — the release entitlements

    /// The third bundle joins the pair SCR-0004 already asserts: Apple requires the testing-mode
    /// entitlement removed before submission, and a file that failed to parse fails rather than
    /// passing for want of a key it never read.
    func testTheUIExtensionReleaseEntitlementsCarryNoTestingMode() throws {
        let release = try plistDictionary("ExtensionUI.entitlements")
        XCTAssertNil(
            release["com.apple.developer.fileprovider.testing-mode"],
            "the Release entitlements must not carry testing-mode"
        )
        // Two positive keys, so a file that parsed as an empty dictionary cannot pass.
        XCTAssertEqual(release["com.apple.security.app-sandbox"] as? Bool, true)
        XCTAssertEqual(
            release["com.apple.security.application-groups"] as? [String],
            [SharedIdentifiers.appGroup]
        )
        XCTAssertEqual(
            release["keychain-access-groups"] as? [String],
            [SharedIdentifiers.keychainAccessGroup]
        )
    }

    /// And the Debug file *does* carry it — otherwise the assertion above is about a key that
    /// exists nowhere, and would keep passing after the split was accidentally removed.
    func testTheUIExtensionDebugEntitlementsCarryTestingMode() throws {
        let debug = try plistDictionary("ExtensionUI-Debug.entitlements")
        XCTAssertEqual(
            debug["com.apple.developer.fileprovider.testing-mode"] as? Bool,
            true,
            "the Debug file is the only place testing-mode appears; if it is absent here the "
                + "Release assertion proves nothing"
        )
    }

    /// R30 — the two extensions share the App Group and the keychain access group. A mismatch
    /// does not crash: it hands the UI process a different container URL and every sheet reports
    /// an empty selection.
    func testBothExtensionsShareTheSameGroups() throws {
        let fileProvider = try plistDictionary("Extension.entitlements")
        let ui = try plistDictionary("ExtensionUI.entitlements")
        XCTAssertEqual(
            ui["com.apple.security.application-groups"] as? [String],
            fileProvider["com.apple.security.application-groups"] as? [String]
        )
        XCTAssertEqual(
            ui["keychain-access-groups"] as? [String],
            fileProvider["keychain-access-groups"] as? [String]
        )

        let uiExtension = try XCTUnwrap(
            try plistDictionary("Info-ExtensionUI.plist")["NSExtension"] as? [String: Any]
        )
        XCTAssertEqual(
            uiExtension["NSExtensionPointIdentifier"] as? String,
            ActionReceiver.fileProviderUIExtension.extensionPointIdentifier
        )
        XCTAssertEqual(
            uiExtension["NSExtensionFileProviderDocumentGroup"] as? String,
            SharedIdentifiers.appGroup
        )
    }
}
