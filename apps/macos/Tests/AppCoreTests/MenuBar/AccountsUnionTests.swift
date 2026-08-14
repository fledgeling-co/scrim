import SyncStore
import XCTest

@testable import AppCore

/// AC5b — the union, and the two rows that only a union can show.
///
/// Reading only `getDomainsWithCompletionHandler` hides the repair row in exactly the case that
/// needs it: `NSFileWriteFileExistsError` is the state where the domain is *not* registered.
final class AccountsUnionTests: XCTestCase {
    func testAnAccountRowWithNoRegisteredDomainStillAppears() throws {
        let links = AccountDomainMatching.match(
            accounts: [MenuBarFixtures.account("a")],
            domains: []
        )
        XCTAssertEqual(links.links.count, 1)
        let row = try XCTUnwrap(links.links.first)
        XCTAssertTrue(row.isUnregisteredAccount)
        XCTAssertFalse(row.isOrphanDomain)
    }

    func testARegisteredDomainWithNoAccountRowAppearsAsTheOrphan() {
        let links = AccountDomainMatching.match(
            accounts: [],
            domains: [MenuBarFixtures.domain("stray")]
        )
        XCTAssertEqual(links.links.count, 1)
        XCTAssertEqual(links.links.first?.isOrphanDomain, true)
    }

    func testAMatchedPairIsOneRowNotTwo() {
        let links = AccountDomainMatching.match(
            accounts: [MenuBarFixtures.account("a")],
            domains: [MenuBarFixtures.domain("a")]
        )
        XCTAssertEqual(links.links.count, 1)
        XCTAssertEqual(links.links.first?.isOrphanDomain, false)
        XCTAssertEqual(links.links.first?.isUnregisteredAccount, false)
        XCTAssertEqual(links.connectionState(forDomain: MenuBarFixtures.identifier("a")), .connected)
    }

    func testTheAccountsListRendersTheUnionWithNoActiveAccountMode() {
        let links = AccountDomainMatching.match(
            accounts: [
                MenuBarFixtures.account("a"),
                MenuBarFixtures.account("out", state: .signedOut),
            ],
            domains: [MenuBarFixtures.domain("a"), MenuBarFixtures.domain("stray")]
        )
        let rows = MenuBarAccountsModel.rows(
            links: links,
            activities: ["a": .syncing],
            itemCounts: ["a": 18_402],
            quota: FixedDriveQuota(
                snapshot: DriveQuotaSnapshot(
                    limitBytes: 200_000_000_000,
                    usageBytes: 41_200_000_000,
                    usageInDriveBytes: 38_400_000_000,
                    fetchedAt: Date()
                )
            )
        )

        XCTAssertEqual(rows.count, 3, "two accounts and one orphan domain, all mounted at once")
        XCTAssertEqual(rows[0].pill, .syncing)
        XCTAssertEqual(rows[0].itemCount, 18_402)
        XCTAssertEqual(rows[1].pill, .signedOut)
        XCTAssertTrue(rows[2].isOrphanDomain)
        XCTAssertEqual(rows[2].pill, .needsAction)
    }

    /// Usage is omitted, never zeroed — first launch and a cold cache as much as sign-out.
    func testUsageIsOmittedWhenTheQuotaCacheIsEmpty() {
        let links = AccountDomainMatching.match(
            accounts: [MenuBarFixtures.account("a")],
            domains: [MenuBarFixtures.domain("a")]
        )
        let rows = MenuBarAccountsModel.rows(
            links: links,
            activities: ["a": .idle],
            itemCounts: ["a": 10],
            quota: UnavailableDriveQuota()
        )
        XCTAssertNil(rows.first?.usageBytes, "a missing figure is omitted, not rendered as zero")
    }
}
