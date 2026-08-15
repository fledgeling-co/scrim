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

    /// The same line, widened to every value a classification may take. `host` and `extension` say
    /// a root builds this; `none` says something else builds it, and names what; `unreachable` says
    /// nothing builds it at all.
    private static let classificationPattern =
        #"^\s*///\s*-\s*Composition:\s*(host|extension|none|unreachable)\b"#

    /// Every `public actor` in the source roots, whether or not it is classified. This is the set
    /// the classification requirement is measured against — the marker scan alone can only see
    /// types that already opted in, so on its own it cannot notice the one that never did.
    private static let publicActorPattern = #"^\s*public\s+actor\s+([A-Za-z_][A-Za-z0-9_]*)"#

    /// Actors that exist, are tested, and are constructed by nothing in `Sources/`.
    ///
    /// This list is deliberately explicit rather than derived, so it can only shrink by someone
    /// deleting a line. Adding a sixth unreachable actor fails
    /// `testTheUnreachableSetIsExactlyTheKnownOne` rather than quietly joining a category.
    ///
    /// Every one of these is the defect SCR-0020 was written to fix, found again one layer down:
    /// a feature shipped its coordinator, tested it, and never wired it to anything, so it is
    /// reachable only from its own test. They are recorded rather than marked `host`, because
    /// marking them `host` would fail the build for work that is a feature each, not a label.
    static let knownUnreachable: Set<String> = [
        "CeilingEnforcer",
        "DomainObserver",
        "ExportFormatRefresh",
        "LocationRebuild",
    ]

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
            [
                "CommandDrain", "DeltaLoop", "DomainCoordinator", "LaunchOrphanSweep",
                "RecoveryCoordinator", "ThumbnailService",
            ],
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

    // MARK: - Classification

    /// Every public actor carries a classification, so the gate cannot be dodged by not opting in.
    ///
    /// This is the hole the marker scan left. Both assertions above compare *marked* types against
    /// what the roots build, so a coordinator with no marker is invisible to both: it cannot appear
    /// in `declared`, and if no root builds it it cannot appear in `built` either. It is absent
    /// from a comparison of two sets and everything stays green. That is how five actors reached
    /// `main` constructed by nothing while a reachability gate passed.
    func testEveryPublicActorIsClassified() throws {
        let actors = try Self.publicActors(in: Self.sourceRoots)
        let classified = try Self.classifiedTypes(in: Self.sourceRoots)
        let unclassified = actors.subtracting(classified)

        XCTAssertTrue(
            unclassified.isEmpty,
            """
            these public actors carry no `- Composition:` line: \(unclassified.sorted()). \
            Every one needs a decision, not a default: `host` or `extension` if a root builds it, \
            `none - built by X` if something else does, `unreachable` if nothing does. An actor \
            with no line is invisible to both reachability assertions, which compare marked types \
            against built ones and therefore cannot see a type in neither set.
            """
        )
    }

    /// The known-unreachable list is exact. It may shrink when one is wired up; it may not grow
    /// silently.
    func testTheUnreachableSetIsExactlyTheKnownOne() throws {
        let declaredUnreachable = try Self.types(
            classified: "unreachable", in: Self.sourceRoots)

        XCTAssertEqual(
            declaredUnreachable, Self.knownUnreachable,
            """
            the set of actors nothing constructs has changed. If one was wired up, delete it from \
            `knownUnreachable`. If a new one appeared, it is the SCR-0020 defect happening again \
            and wants a feature, not a marker.
            """
        )
    }

    /// And the list is not a way to hide from the first two assertions: nothing on it may also be
    /// claimed as composed.
    func testNothingIsBothUnreachableAndComposed() throws {
        let declared = try Self.markedTypes(in: Self.sourceRoots)
        XCTAssertTrue(
            declared.intersection(Self.knownUnreachable).isEmpty,
            "a type cannot be both built by a root and built by nothing"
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

    /// Every `public actor` declared under the roots.
    static func publicActors(in relativeRoots: [String]) throws -> Set<String> {
        try scan(relativeRoots) { text, found in
            let re = try NSRegularExpression(pattern: publicActorPattern)
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let m = re.firstMatch(in: text, range: range),
                let r = Range(m.range(at: 1), in: text) {
                found.insert(String(text[r]))
            }
        }
    }

    /// Every type carrying any `- Composition:` line, regardless of which value.
    static func classifiedTypes(in relativeRoots: [String]) throws -> Set<String> {
        try types(classified: nil, in: relativeRoots)
    }

    /// Types whose classification is `value`, or all classified types when `value` is nil.
    static func types(classified value: String?, in relativeRoots: [String]) throws -> Set<String> {
        let classification = try NSRegularExpression(pattern: classificationPattern)
        let declaration = try NSRegularExpression(
            pattern: #"^\s*(?:public\s+|internal\s+|package\s+)?(?:final\s+)?(?:actor|class|struct|enum)\s+([A-Za-z_][A-Za-z0-9_]*)"#
        )
        var found: Set<String> = []
        for root in relativeRoots {
            let url = CompositionTestSupport.repositoryFile(root)
            guard
                let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
            else { continue }
            for case let file as URL in walker where file.pathExtension == "swift" {
                var armed = false
                for line in try String(contentsOf: file, encoding: .utf8).split(
                    separator: "\n", omittingEmptySubsequences: false)
                {
                    let text = String(line)
                    let range = NSRange(text.startIndex..<text.endIndex, in: text)
                    if let m = classification.firstMatch(in: text, range: range) {
                        guard let r = Range(m.range(at: 1), in: text) else { continue }
                        armed = value == nil || String(text[r]) == value
                        continue
                    }
                    guard armed else { continue }
                    guard let m = declaration.firstMatch(in: text, range: range) else { continue }
                    if let r = Range(m.range(at: 1), in: text) { found.insert(String(text[r])) }
                    armed = false
                }
            }
        }
        return found
    }

    private static func scan(
        _ relativeRoots: [String],
        _ body: (String, inout Set<String>) throws -> Void
    ) throws -> Set<String> {
        var found: Set<String> = []
        for root in relativeRoots {
            let url = CompositionTestSupport.repositoryFile(root)
            guard
                let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
            else { continue }
            for case let file as URL in walker where file.pathExtension == "swift" {
                for line in try String(contentsOf: file, encoding: .utf8).split(
                    separator: "\n", omittingEmptySubsequences: false)
                {
                    try body(String(line), &found)
                }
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
