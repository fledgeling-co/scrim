import FileProvider
import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// AC1 — the retention half.
///
/// The content policy is the only mechanism that prevents eviction:
/// `NSFileProviderItemCapabilitiesAllowsEvicting` is
/// `API_DEPRECATED("use NSFileProviderContentPolicy instead", macos(11.0, 13.0))`, so if these
/// values are wrong the marketed row does nothing whatever else ships.
///
/// Every assertion runs through `DriveEnumerator.decorated` rather than against the resolver
/// alone, because the resolver being right and the item never being told about the pin are
/// indistinguishable from Finder.
final class ContentPolicyTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private let domainId = PinFixtures.domainId

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try PinFixtures.makeStore()
        store = made.store
        directory = made.directory
    }

    override func tearDownWithError() throws {
        store?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
        store = nil
        directory = nil
        try super.tearDownWithError()
    }

    /// R5's three cases, and that they are three **different** answers. A resolver that returned
    /// one constant passes any test that checks a single case.
    func testTheThreeCasesAreThreeDistinctPolicies() {
        let table: [(role: PinPolicyRole, expected: NSFileProviderContentPolicy)] = [
            (.domainRoot, .downloadLazily),
            (.pinRoot, .downloadEagerlyAndKeepDownloaded),
            (.other, .inherited),
        ]
        for row in table {
            XCTAssertEqual(
                ContentPolicyResolver.policy(for: row.role),
                row.expected,
                "\(row.role) must answer \(row.expected)"
            )
        }
        XCTAssertEqual(
            Set(table.map { ContentPolicyResolver.policy(for: $0.role).rawValue }).count,
            3,
            "a resolver answering one constant would satisfy any single-case assertion"
        )
        // The domain root is lazy on purpose: eager at the root would mean "download this Google
        // Drive", which is the opposite of the product.
        XCTAssertEqual(
            ContentPolicyResolver.policy(isDomainRoot: true, isPinRoot: true),
            .downloadLazily,
            "the domain root is never eager, even if something managed to pin it"
        )
    }

    /// The table AC1 names, through the emit path, before and after an unpin.
    func testAPinRootAnswersEagerlyAndStopsWhenUnpinned() async throws {
        try store.upsertItems([
            PinFixtures.folder("root-folder"),
            PinFixtures.blob("child", parentId: "root-folder"),
            PinFixtures.blob("unrelated"),
        ])
        let signaller = RecordingSignaller()
        let engine = makeEngine(signaller: signaller)
        _ = try await engine.pinRoot(fileId: "root-folder", confirmation: .confirmed)

        var policies = try emittedPolicies(for: ["root-folder", "child", "unrelated"])
        XCTAssertEqual(policies["root-folder"], .downloadEagerlyAndKeepDownloaded)
        // R5 — a descendant is never written individually. `.inherited` is the framework default
        // and the resolution is nearest-ancestor-wins, so marking 10,000 children eager would be a
        // metadata burst for a decision the system already makes.
        XCTAssertEqual(policies["child"], .inherited)
        XCTAssertEqual(policies["unrelated"], .inherited)

        _ = try await engine.unpinRoot(fileId: "root-folder")

        policies = try emittedPolicies(for: ["root-folder", "child", "unrelated"])
        XCTAssertEqual(
            policies["root-folder"],
            .inherited,
            "the eager value must come from the pin set, not from a constant"
        )
    }

    /// SCR-0010's activation predicate reads `app.scrim.isPinned.inherited` off the item, and the
    /// framework's `resolvedUserInfo` merge is what makes a descendant read it — nearest ancestor
    /// wins. It was published on nothing until this feature wrote a pin set, so Keep Offline stayed
    /// offered on a folder that was already pinned.
    ///
    /// The key is emitted **only** on a root, which is the same rule as the content policy and for
    /// the same reason: publishing a flattened bit on every descendant would make pinning a
    /// 10,000-child folder a 10,000-item metadata burst.
    func testThePinKeyIsPublishedOnTheRootAndNowhereElse() async throws {
        try store.upsertItems([
            PinFixtures.folder("pinned"),
            PinFixtures.blob("inside", parentId: "pinned"),
            PinFixtures.blob("plain"),
        ])
        let engine = makeEngine()
        _ = try await engine.pinRoot(fileId: "pinned", confirmation: .confirmed)

        let items = try emittedItems(for: ["pinned", "inside", "plain"])
        XCTAssertEqual(
            items["pinned"]?.userInfo?[ItemUserInfoKey.isPinned] as? Bool,
            true
        )
        XCTAssertNil(
            items["inside"]?.userInfo?[ItemUserInfoKey.isPinned],
            "a descendant reads the ancestor's key through resolvedUserInfo, never its own"
        )
        XCTAssertNil(
            items["plain"]?.userInfo?[ItemUserInfoKey.isPinned],
            "the positive control: an unrelated item publishes no pin key at all"
        )
    }

    // MARK: - Helpers

    private func makeEngine(signaller: RecordingSignaller = RecordingSignaller()) -> PinEngine {
        PinEngine(
            domainId: domainId,
            domainIdentifier: PinFixtures.domainIdentifier,
            accountId: PinFixtures.accountId,
            store: store,
            signalling: signaller,
            requester: RecordingRequester(),
            freeSpace: SettableFreeSpace(1_000_000_000_000),
            sizing: FixedSizing(
                result: PinnableSizeResult(
                    byteCount: 1_024,
                    itemCount: 1,
                    workspaceDocCount: 0,
                    isExact: true
                )
            )
        )
    }

    private func emittedItems(for fileIds: [String]) throws -> [String: EnumeratedItem] {
        let enumerator = DriveEnumerator(
            container: .root,
            domainId: domainId,
            domainIdentifier: PinFixtures.domainIdentifier,
            store: store,
            client: RecordingDriveClient()
        )
        let rows = try fileIds.compactMap { try store.item(domainId: domainId, fileId: $0) }
        XCTAssertEqual(rows.count, fileIds.count, "every fixture row must exist")
        return Dictionary(
            uniqueKeysWithValues: zip(fileIds, enumerator.decorated(rows))
        )
    }

    private func emittedPolicies(
        for fileIds: [String]
    ) throws -> [String: NSFileProviderContentPolicy] {
        try emittedItems(for: fileIds).mapValues(\.contentPolicy)
    }
}
