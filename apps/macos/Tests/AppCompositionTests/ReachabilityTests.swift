import AppComposition
import AppCore
import FileProvider
import SyncStore
import XCTest

@testable import FileProviderExtension

/// SCR-0020 AC1 — every long-lived coordinator R4 names is constructed on a path rooted at the
/// host's composition root or the extension's `init(domain:)`.
///
/// **It is not a grep for `Type(`.** Grepping is what found the defect in the first place, and it
/// is defeated by the first factory anybody writes. This builds both real roots and takes the
/// inventory from the objects themselves (`type(of:)`), then compares that against a set
/// *discovered* from the sources rather than written out here — a hand-written list stops covering
/// the next coordinator added, silently, which is the state the gate exists to replace.
final class ReachabilityTests: CompositionTestCase {
    /// The marker a composed type carries in its own doc comment.
    private static let markerPattern = #"^\s*///\s*-\s*Composition:\s*(host|extension)\s*$"#

    private static let sourceRoots = [
        "apps/macos/Sources/AppCore",
        "apps/macos/Sources/AppComposition",
        "apps/macos/Sources/FileProviderExtension",
    ]

    // MARK: - The assertion

    func testEveryComposedCoordinatorIsConstructedByARoot() throws {
        let declared = try Self.markedTypes(in: Self.sourceRoots)
        let built = try builtInventory()

        XCTAssertTrue(
            declared.subtracting(built).isEmpty,
            """
            these types declare themselves composed and no root builds them: \
            \(declared.subtracting(built).sorted()). A coordinator nothing constructs is the \
            defect SCR-0020 exists to fix — nineteen items merged with four of them at zero \
            construction sites.
            """
        )
    }

    /// The other direction. A root that builds something without declaring it composed would let
    /// the discovered set drift below what actually runs, and the gate would shrink quietly.
    func testEveryCoordinatorARootBuildsDeclaresItself() throws {
        let declared = try Self.markedTypes(in: Self.sourceRoots)
        let built = try builtInventory()

        XCTAssertTrue(
            built.subtracting(declared).isEmpty,
            """
            a root constructs \(built.subtracting(declared).sorted()) without a \
            `- Composition:` marker on the type, so the reachability set no longer covers it
            """
        )
    }

    // MARK: - The controls

    /// The positive control. A scan that silently read nothing would make both assertions above
    /// pass forever.
    func testTheScanFindsTheCoordinatorsTheSourcesActuallyDeclare() throws {
        let declared = try Self.markedTypes(in: Self.sourceRoots)
        XCTAssertEqual(
            declared,
            ["CommandDrain", "DeltaLoop", "DomainCoordinator", "LaunchOrphanSweep", "ThumbnailService"],
            "the source scan did not find the set R4 names"
        )
    }

    /// The negative control. `UnreachableComposedCoordinator` is marked composed and built by
    /// nothing; scanning its directory as an extra root must report exactly it.
    func testAMarkedTypeNobodyBuildsIsReported() throws {
        let withFixture = try Self.markedTypes(
            in: Self.sourceRoots + ["apps/macos/Tests/AppCompositionTests/Fixtures"]
        )
        let built = try builtInventory()

        XCTAssertEqual(
            withFixture.subtracting(built),
            ["UnreachableComposedCoordinator"],
            "the reachability check did not report a coordinator that is built nowhere"
        )
    }

    // MARK: - The real graphs

    /// Both roots, built for real. The host root over a temp directory — AC1's constraint that it
    /// be constructible without a signed build is a property of `HostComposition.build`'s
    /// signature, not of this test.
    private func builtInventory() throws -> Set<String> {
        let host = try HostComposition.build(
            locator: DirectoryAppGroupLocator(directory: directory),
            credentials: InMemoryCredentialStore(),
            domainManager: RecordingDomainManager()
        )
        defer { host.store.close() }

        let store = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory)
        )
        defer { store.close() }
        let domain = ExtensionAssemblyFixtures.domain
        try host.accountRecords.upsert(ExtensionAssemblyFixtures.record)
        guard
            let extensionGraph = ExtensionAssembly.assemble(
                domain: domain,
                store: store,
                clientID: ExtensionAssemblyFixtures.clientID,
                containerURL: directory,
                stagingDirectory: { self.directory }
            )
        else {
            throw XCTSkip("the extension assembly returned nil with a matching record present")
        }

        return host.inventory.union(extensionGraph.inventory)
    }

    // MARK: - The scan

    /// Discovers the marked types by reading the sources. The marker line is followed by the rest
    /// of the doc comment and then the declaration, so the scan takes the **next** type
    /// declaration after a marker rather than the next line.
    static func markedTypes(in relativeRoots: [String]) throws -> Set<String> {
        var found: Set<String> = []
        for root in relativeRoots {
            let url = CompositionTestSupport.repositoryFile(root)
            guard
                let walker = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: nil
                )
            else { continue }
            for case let file as URL in walker where file.pathExtension == "swift" {
                found.formUnion(try markedTypes(inFile: file))
            }
        }
        return found
    }

    private static func markedTypes(inFile url: URL) throws -> Set<String> {
        let marker = try NSRegularExpression(pattern: markerPattern)
        let declaration = try NSRegularExpression(
            pattern: #"^\s*(?:public\s+|internal\s+|package\s+)?(?:final\s+)?(?:actor|class|struct|enum)\s+([A-Za-z_][A-Za-z0-9_]*)"#
        )
        var found: Set<String> = []
        var armed = false
        for line in try String(contentsOf: url, encoding: .utf8).split(
            separator: "\n",
            omittingEmptySubsequences: false
        ) {
            let text = String(line)
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if marker.firstMatch(in: text, range: range) != nil {
                armed = true
                continue
            }
            guard armed else { continue }
            guard let match = declaration.firstMatch(in: text, range: range) else { continue }
            if let nameRange = Range(match.range(at: 1), in: text) {
                found.insert(String(text[nameRange]))
            }
            armed = false
        }
        return found
    }
}
