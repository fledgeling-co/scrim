import FileProvider
import Foundation
import XCTest

@testable import AppCore

/// AC13b and AC21 — the two decisions that gate whether this feature exists at all on a host, and
/// whether the system ever asks for it.
///
/// Both are the same shape of failure: nothing observable goes wrong when they are missed. An
/// extension that conforms to `NSFileProviderSearching` on a domain registered without
/// `supportsStringSearchRequest` is simply never called, and search reports what Drive having no
/// matches reports.
final class SearchAvailabilityTests: XCTestCase {
    // MARK: - AC13b

    func testSearchIsUnavailableBelowMacOS26AndAvailableAtIt() {
        let cases: [(major: Int, minor: Int, expected: Bool)] = [
            (14, 0, false),
            (14, 7, false),
            (15, 0, false),
            (15, 6, false),
            (26, 0, true),
            (26, 6, true),
            (27, 0, true),
        ]
        for entry in cases {
            XCTAssertEqual(
                SearchAvailability.isAvailable(
                    hostVersion: OperatingSystemVersion(
                        majorVersion: entry.major,
                        minorVersion: entry.minor,
                        patchVersion: 0
                    )
                ),
                entry.expected,
                """
                macOS \(entry.major).\(entry.minor) must report search \
                \(entry.expected ? "available" : "unavailable"). The framework is \
                API_AVAILABLE(macos(26.0)); the deployment target is 14.0, so a wrong answer here \
                is either a launch-time crash or a permanently dead feature.
                """
            )
        }
    }

    func testTheMinimumIsTwentySixRatherThanSixteen() {
        XCTAssertEqual(
            SearchAvailability.minimumMajorVersion,
            26,
            """
            Tahoe is macOS 26. The research corpus called the same release "macOS 16" from a forum \
            post, and a 16 here would make the guard pass on every supported host.
            """
        )
    }

    // MARK: - AC21 — the domain flag

    /// The registration path must set `supportsStringSearchRequest`, and it must set it on the
    /// object it hands `add`.
    ///
    /// This asserts the object rather than a registered domain because the property cannot be read
    /// back off one: `NSFileProviderDomain` is an immutable snapshot after registration and
    /// `addDomain` documents itself as updating "the display name and hidden state" on a re-add,
    /// which does not include this. The device half of AC21 is the rest.
    func testTheDomainFactorySetsTheSearchOptIn() throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip(
                """
                `supportsStringSearchRequest` is macOS 26+. On this host the property does not \
                exist to be read, and the factory's `#available` branch is not taken — which is \
                the behaviour AC13's device half checks by hand on a 14/15 machine.
                """
            )
        }
        let identifier = try XCTUnwrap(DomainIdentifier(rawValue: UUID().uuidString))
        let domain = FileProviderDomainManager.makeDomain(
            identifier: identifier,
            displayName: "luke@rhodes.gg",
            useTestingMode: false
        )

        XCTAssertTrue(
            domain.supportsStringSearchRequest,
            """
            The domain the factory hands `NSFileProviderManager.add` must opt into search. The \
            property defaults to NO, there is no manager setter, and a re-add does not migrate it \
            — so an unset flag here is a feature that is never invoked, with every other criterion \
            in this spec green.
            """
        )
        // The control: a bare domain built the way the framework builds one does *not* carry the
        // flag, so the assertion above is the factory's doing rather than a framework default.
        let bare = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: identifier.rawValue),
            displayName: "luke@rhodes.gg"
        )
        XCTAssertFalse(
            bare.supportsStringSearchRequest,
            "the framework default is NO; if this ever became YES the assertion above stops proving anything"
        )
    }

    /// R20's testing-mode rule is on the same object and the same "set at construction or not at
    /// all" footing, so the factory extraction must not have moved it.
    func testTheFactoryLeavesTestingModeAloneUnlessAsked() throws {
        let identifier = try XCTUnwrap(DomainIdentifier(rawValue: UUID().uuidString))
        let plain = FileProviderDomainManager.makeDomain(
            identifier: identifier,
            displayName: "luke@rhodes.gg",
            useTestingMode: false
        )
        XCTAssertEqual(plain.testingModes, [], "testing mode is opt-in, per R20")
        XCTAssertEqual(plain.identifier.rawValue, identifier.rawValue)
        XCTAssertEqual(plain.displayName, "luke@rhodes.gg")

        #if DEBUG
            let testing = FileProviderDomainManager.makeDomain(
                identifier: identifier,
                displayName: "luke@rhodes.gg",
                useTestingMode: true
            )
            XCTAssertEqual(testing.testingModes, [.alwaysEnabled])
        #endif
    }
}

/// AC13a's automatable half — the gate itself.
///
/// The runtime half (a macOS 14 or 15 host launching and behaving normally) cannot be run here:
/// this machine is macOS 26.6. What *can* be checked is that the build gate is still pointed at
/// 14.0 and that no search symbol is reachable outside an availability guard, which is what makes
/// the conformance safe to ship at that target.
final class SearchGatingScanTests: XCTestCase {
    private var packageRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Search
            .deletingLastPathComponent()  // AppCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // apps/macos
    }

    func testThePackageStillDeploysToMacOS14() throws {
        let manifest = try String(
            contentsOf: packageRoot.appendingPathComponent("Package.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(
            manifest.contains("platforms: [.macOS(.v14)]"),
            """
            `swift build` is this repo's 14.0 gate: it compiles every source at the deployment \
            target, so an ungated macOS 26 symbol fails the build rather than the device. Raising \
            the target would remove that gate silently.
            """
        )
    }

    /// Every declaration naming a search type must sit behind `@available(macOS 26.0, *)`.
    ///
    /// The compiler already enforces this — that is why the gate above matters — but the scan
    /// names the rule, and it catches the shape where someone widens a guard to
    /// `@available(macOS 14.0, *)` to silence an error.
    func testEveryDeclarationNamingASearchTypeIsGatedToMacOS26() throws {
        let searchTypes = [
            "NSFileProviderSearching",
            "NSFileProviderSearchEnumerator",
            "NSFileProviderSearchResult",
            "NSFileProviderSearchEnumerationObserver",
            "NSFileProviderStringSearchRequest",
        ]
        let sources = packageRoot.appendingPathComponent(
            "Sources/FileProviderExtension",
            isDirectory: true
        )
        let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        var checked = 0

        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                let isDeclaration =
                    line.contains("class ") || line.contains("extension ")
                    || line.contains("struct ")
                guard isDeclaration, searchTypes.contains(where: line.contains) else { continue }
                checked += 1
                let preceding = lines[max(0, index - 6)..<index].joined(separator: "\n")
                XCTAssertTrue(
                    preceding.contains("@available(macOS 26.0, *)"),
                    """
                    \(url.lastPathComponent):\(index + 1) declares against a search type without \
                    an @available(macOS 26.0, *) guard above it. The framework is \
                    API_AVAILABLE(macos(26.0)) and this product deploys to 14.
                    """
                )
            }
        }

        XCTAssertGreaterThanOrEqual(
            checked,
            4,
            """
            The scan must have found the search declarations — the result conformer, the observer \
            adapter, the enumerator and the principal class's conformance. A scan that reads \
            nothing reports a clean tree, which is the failure mode of every grep gate.
            """
        )
    }
}
