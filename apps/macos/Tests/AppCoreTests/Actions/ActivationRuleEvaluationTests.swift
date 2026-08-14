import Foundation
import PredicateExceptionShim
import XCTest

@testable import AppCore

/// AC3 — each rule evaluated against synthetic `fileproviderItems` dictionaries.
///
/// **The row that matters is the one whose dictionary omits the key entirely.** A table built only
/// from fully-populated items passes straight over the `== NO` trap, because an item that
/// explicitly says `isPinned = false` and an item that has never been written both need to show
/// Keep Offline and only one of them does under the wrong spelling. Until the pin engine ships,
/// *every* real item is the omitted-key case.
final class ActivationRuleEvaluationTests: XCTestCase {
    // MARK: - Building the context the system builds

    /// One item as the predicate sees it. `resolvedUserInfo` is a separate context key from
    /// `userInfo`, not a merged view of it, so both are supplied independently.
    private static func item(
        userInfo: [String: Any] = [:],
        resolvedUserInfo: [String: Any] = [:]
    ) -> [String: Any] {
        ["userInfo": userInfo, "resolvedUserInfo": resolvedUserInfo]
    }

    /// A cloud-only, unpinned blob, published by the shipping `ItemUserInfo.build`.
    private static func published(_ state: ItemActionState, isPinRoot: Bool = false) -> [String: Any] {
        var state = state
        state.isPinRoot = isPinRoot
        let own = ItemUserInfo.build(state)
        // The framework computes `resolvedUserInfo` from the `.inherited` keys; on a pin root its
        // own key is in there too.
        let resolved = own.filter { $0.key.hasSuffix(".inherited") }
        return item(userInfo: own, resolvedUserInfo: resolved)
    }

    private func matches(_ identifier: ActionIdentifier, _ items: [[String: Any]]) throws -> Bool {
        let format = ActionCatalog.declaration(for: identifier).rule.format
        let predicate = try XCTUnwrap(
            ScrimPredicateShim.predicate(withFormatOrNil: format),
            "\(identifier.rawValue) did not parse: \(format)"
        )
        return predicate.evaluate(with: ["fileproviderItems": items])
    }

    // MARK: - The specimens

    /// **The trap row.** An item carrying no `userInfo` at all — which is every item this product
    /// enumerates until SCR-0019 writes a pin set, and every item it has not reached afterwards.
    ///
    /// Keep Offline must be visible. Written `== NO` it is not, because `nil == NO` is false: a
    /// correct predicate, a correct action, and an empty menu.
    func testKeepOfflineIsVisibleOnAnItemWhosePinKeyWasNeverPublished() throws {
        let bare = Self.item()
        XCTAssertTrue(
            try matches(.keepOffline, [bare]),
            "an unpublished pin key must read as “not pinned”, not as “hide the action”"
        )

        // And the control: the `== NO` spelling really does fail this specimen, so the assertion
        // above is measuring the thing it claims to measure rather than a predicate that would
        // have passed either way.
        let wrongSpelling = try XCTUnwrap(
            ScrimPredicateShim.predicate(
                withFormatOrNil:
                    #"SUBQUERY(fileproviderItems, $fileproviderItem, $fileproviderItem.resolvedUserInfo."app.scrim.isPinned.inherited" == NO).@count > 0"#
            )
        )
        XCTAssertFalse(
            wrongSpelling.evaluate(with: ["fileproviderItems": [bare]]),
            "if `== NO` also matched here, this test could not tell the two spellings apart"
        )
    }

    func testCloudOnlyFolder() throws {
        let folder = Self.published(ItemActionState())
        XCTAssertTrue(try matches(.keepOffline, [folder]), "nothing kept locally yet")
        XCTAssertFalse(
            try matches(.freeUpSpace, [folder]),
            "there is nothing on disk to reclaim — accepted divergence from the mock's greyed item"
        )
        XCTAssertFalse(try matches(.exportCopy, [folder]))
        XCTAssertFalse(try matches(.resolveConflict, [folder]))
        XCTAssertFalse(try matches(.retryFailed, [folder]))
        XCTAssertTrue(try matches(.copyDriveLink, [folder]), "TRUEPREDICATE")
        XCTAssertTrue(try matches(.openInDrive, [folder]))
    }

    func testPinnedFolderCarryingItsOwnKey() throws {
        let pinned = Self.published(ItemActionState(), isPinRoot: true)
        XCTAssertFalse(try matches(.keepOffline, [pinned]), "already covered by a pin")
        XCTAssertTrue(try matches(.freeUpSpace, [pinned]))
    }

    /// A descendant of a pinned folder publishes nothing of its own; the framework merges the
    /// ancestor's `.inherited` key into `resolvedUserInfo`. If the rule read `userInfo` instead,
    /// Keep Offline would be offered inside a folder that is already being kept.
    func testPinnedDescendantResolvesThroughTheInheritedKey() throws {
        let descendant = Self.item(
            userInfo: ItemUserInfo.build(ItemActionState()),
            resolvedUserInfo: [ItemUserInfoKey.isPinned: true]
        )
        XCTAssertFalse(try matches(.keepOffline, [descendant]))
        XCTAssertTrue(try matches(.freeUpSpace, [descendant]))
    }

    /// R11 — Keep Offline is *shown* on a Google Doc and explains itself on invoke. Hiding it
    /// would destroy the correction DESIGN.md asks for: an absent menu item teaches nothing about
    /// why a Doc has no file to download.
    func testWorkspaceDocStillOffersKeepOffline() throws {
        let doc = Self.published(ItemActionState(isWorkspaceDoc: true, canExport: true))
        XCTAssertTrue(try matches(.keepOffline, [doc]))
        XCTAssertTrue(try matches(.exportCopy, [doc]))
    }

    /// R16 — `canExport`, not `isWorkspaceDoc`. A Workspace type Drive reports no export format
    /// for still matches `isWorkspaceDoc`, and offering a conversion that cannot happen is the
    /// failure the old predicate could not have caught.
    func testWorkspaceDocWithNoExportFormatDoesNotOfferExport() throws {
        let doc = Self.published(ItemActionState(isWorkspaceDoc: true, canExport: false))
        XCTAssertFalse(try matches(.exportCopy, [doc]))
    }

    func testConflictedItem() throws {
        let conflicted = Self.published(ItemActionState(hasConflict: true))
        XCTAssertTrue(try matches(.resolveConflict, [conflicted]))
        XCTAssertFalse(try matches(.retryFailed, [conflicted]), "a conflict is not a failed transfer")
    }

    func testItemWithFailedUploads() throws {
        let failed = Self.published(ItemActionState(hasFailedItems: true))
        XCTAssertTrue(try matches(.retryFailed, [failed]))
        XCTAssertFalse(try matches(.resolveConflict, [failed]))
    }

    /// Local content with no pin — the case Free Up Space exists for, and the reason its rule is
    /// an OR rather than a pin test.
    func testMaterialisedButUnpinnedItemOffersFreeUpSpace() throws {
        let materialised = Self.published(ItemActionState(hasLocalContent: true))
        XCTAssertTrue(try matches(.freeUpSpace, [materialised]))
        XCTAssertTrue(try matches(.keepOffline, [materialised]), "materialised is not pinned")
    }

    /// R18 — `@count > 0`, so an action appears when *any* item matches. A mixed selection shows
    /// Keep Offline and Free Up Space together, which is why the copy and the grouping, rather
    /// than the predicates, carry DESIGN.md's "never styled as a pair".
    func testMixedSelectionShowsBoth() throws {
        let cloudOnly = Self.published(ItemActionState())
        let pinned = Self.published(ItemActionState(hasLocalContent: true), isPinRoot: true)
        XCTAssertTrue(try matches(.keepOffline, [cloudOnly, pinned]))
        XCTAssertTrue(try matches(.freeUpSpace, [cloudOnly, pinned]))
    }

    /// An empty selection matches nothing but `TRUEPREDICATE` — `@count > 0` over no items is
    /// zero. Worth pinning down because it is the shape of every SUBQUERY here.
    func testEmptySelectionMatchesOnlyTheAlwaysRules() throws {
        for declaration in ActionCatalog.all {
            let expected = declaration.rule == .always
            XCTAssertEqual(
                try matches(declaration.identifier, []),
                expected,
                declaration.identifier.rawValue
            )
        }
    }

    // MARK: - The published dictionary

    /// R-d — booleans only. A string or a nested payload rides on every enumerated item, and at
    /// 100k items that is a size cost with no documented ceiling.
    func testEveryPublishedValueIsABoolean() {
        let info = ItemUserInfo.build(
            ItemActionState(
                isPinRoot: true,
                isWorkspaceDoc: true,
                hasLocalContent: true,
                hasConflict: true,
                hasFailedItems: true,
                needsPinPreflight: true,
                canExport: true
            )
        )
        XCTAssertEqual(Set(info.keys), Set(ItemUserInfoKey.all))
        for (key, value) in info {
            XCTAssertTrue(value is Bool, "\(key) is not a Bool")
        }
    }

    /// The pin key is omitted on a non-root, which is what lets the framework's nearest-ancestor
    /// merge answer for descendants instead of us republishing every child of a pinned folder.
    func testThePinKeyIsPublishedOnRootsOnly() {
        XCTAssertNil(ItemUserInfo.build(ItemActionState())[ItemUserInfoKey.isPinned])
        XCTAssertEqual(
            ItemUserInfo.build(ItemActionState(isPinRoot: true))[ItemUserInfoKey.isPinned] as? Bool,
            true
        )
    }

    /// A5 — every key is in the `app.scrim.` namespace, and the inherited one carries the suffix
    /// the framework requires. Without the suffix the key is simply not inherited, and Keep
    /// Offline would appear inside every pinned folder.
    func testKeyNamesFollowTheNamespaceAndTheInheritanceSuffix() {
        for key in ItemUserInfoKey.all {
            XCTAssertTrue(key.hasPrefix(ItemUserInfoKey.namespace), key)
        }
        XCTAssertTrue(ItemUserInfoKey.isPinned.hasSuffix(".inherited"))
        XCTAssertEqual(
            ItemUserInfoKey.all.filter { $0.hasSuffix(".inherited") },
            [ItemUserInfoKey.isPinned],
            "only the pin key is inherited; another one would descend silently"
        )
    }
}
