import Foundation
import XCTest

@testable import SyncStore

/// Drive's `fileId` is unique per *resource*, never per account. Two signed-in accounts that can
/// both see one Shared Drive therefore hold rows with the **same `file_id`** under different
/// `domain_id`s, which is why `items` is keyed `(domain_id, file_id)`.
///
/// These tests exist because the schema being right is not the same as every writer using it. Two
/// `ExtensionStoring` members shipped taking a bare `fileId`: `deleteItems` passed it to
/// `Item.deleteAll(db, keys:)` as a single-column key against a composite key, and `setLocalState`
/// issued `UPDATE items ... WHERE file_id = ?` with no domain predicate. Neither had a production
/// caller when SCR-0005's build found them, so nothing failed and no test noticed — the hazard was
/// waiting for SCR-0006 and SCR-0007 to acquire the first callers.
///
/// Each test asserts the *other* domain is untouched, and each carries a positive control that the
/// operation did something in its own domain. Without the control both would pass against a store
/// that had silently stopped writing at all.
final class CrossDomainIsolationTests: StoreTestCase {
    /// The same Drive file, visible to two accounts through one Shared Drive.
    private static let sharedFileId = "shared-drive-file"

    func testDeletingAnItemInOneDomainLeavesTheSameFileIdInAnother() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.extensionStore.upsertItems([
            TestData.item(fileId: Self.sharedFileId, domainId: TestData.domain),
            TestData.item(fileId: Self.sharedFileId, domainId: TestData.otherDomain),
            TestData.item(fileId: "domain-a-only", domainId: TestData.domain),
        ])

        try fixture.extensionStore.deleteItems(
            domainId: TestData.domain,
            fileIds: [Self.sharedFileId]
        )

        // Positive control: the delete did happen in its own domain.
        XCTAssertNil(
            try fixture.extensionStore.item(domainId: TestData.domain, fileId: Self.sharedFileId),
            "the row in the targeted domain should be gone — without this the test passes on a no-op"
        )
        // The point of the test: the other account still sees its own row for the same Drive file.
        XCTAssertNotNil(
            try fixture.extensionStore.item(domainId: TestData.otherDomain, fileId: Self.sharedFileId),
            "deleting one account's row must not delete another account's row for the same fileId"
        )
        XCTAssertNotNil(
            try fixture.extensionStore.item(domainId: TestData.domain, fileId: "domain-a-only"),
            "an unrelated row in the same domain must survive a keyed delete"
        )
    }

    func testSettingLocalStateInOneDomainLeavesTheSameFileIdInAnotherUnchanged() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.extensionStore.upsertItems([
            TestData.item(fileId: Self.sharedFileId, domainId: TestData.domain,
                          isMaterialized: false, localBytes: 0),
            TestData.item(fileId: Self.sharedFileId, domainId: TestData.otherDomain,
                          isMaterialized: false, localBytes: 0),
        ])

        try fixture.extensionStore.setLocalState(
            domainId: TestData.domain,
            fileId: Self.sharedFileId,
            isMaterialized: true,
            localBytes: 4_096
        )

        let targeted = try fixture.extensionStore.item(
            domainId: TestData.domain, fileId: Self.sharedFileId
        )
        let other = try fixture.extensionStore.item(
            domainId: TestData.otherDomain, fileId: Self.sharedFileId
        )

        // Positive control.
        XCTAssertEqual(targeted?.isMaterialized, true)
        XCTAssertEqual(targeted?.localBytes, 4_096)
        // The point of the test. A missing domain predicate updates every row sharing the fileId,
        // so the other account would read as materialized with bytes it does not hold — which is
        // then reported to the user as disk this account is using.
        XCTAssertEqual(other?.isMaterialized, false,
                       "another account's materialization state must not move")
        XCTAssertEqual(other?.localBytes, 0,
                       "another account's byte count must not move")
    }
}
