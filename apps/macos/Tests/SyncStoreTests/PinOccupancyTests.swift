import Foundation
import XCTest

@testable import SyncStore

/// AC7 — one query returns every pin root with its item count and summed resident bytes (R17).
final class PinOccupancyTests: StoreTestCase {
    func testOneQueryReturnsEveryPinRootWithCountAndResidentBytes() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        // Root A: three members, two of them resident.
        try fixture.extensionStore.upsertItems([
            TestData.item(fileId: "a-root", isMaterialized: true, localBytes: 100),
            TestData.item(fileId: "a-child-1", isMaterialized: true, localBytes: 250),
            // Present in the pin set but evicted, so it contributes count but no bytes.
            TestData.item(fileId: "a-child-2", isMaterialized: false, localBytes: 999),
            TestData.item(fileId: "b-root", isMaterialized: true, localBytes: 7),
            // Another domain's pin must not leak into this domain's answer.
            TestData.item(fileId: "c-root", domainId: TestData.otherDomain, isMaterialized: true, localBytes: 4_096),
        ])

        try fixture.extensionStore.addPin(
            Pin(fileId: "a-root", domainId: TestData.domain, accountId: TestData.account),
            members: ["a-child-1", "a-child-2"]
        )
        try fixture.extensionStore.addPin(
            Pin(fileId: "b-root", domainId: TestData.domain, accountId: TestData.account),
            members: []
        )
        try fixture.extensionStore.addPin(
            Pin(fileId: "c-root", domainId: TestData.otherDomain, accountId: "account-b"),
            members: []
        )

        let occupancy = try fixture.extensionStore.pinOccupancy(domainId: TestData.domain)

        XCTAssertEqual(occupancy.map(\.pinRootId), ["a-root", "b-root"])
        XCTAssertEqual(occupancy[0].itemCount, 3, "a pin root is a member of itself")
        XCTAssertEqual(
            occupancy[0].residentBytes,
            350,
            "resident bytes sum materialized members only — an evicted member occupies nothing"
        )
        XCTAssertEqual(occupancy[1].itemCount, 1)
        XCTAssertEqual(occupancy[1].residentBytes, 7)
    }

    /// The pin set is the durable record of a commitment that must survive reboot (R10), so it has
    /// to still be there when the store is reopened.
    func testPinSetSurvivesReopening() throws {
        do {
            let fixture = try makeFixture()
            try fixture.extensionStore.addPin(
                Pin(fileId: "a-root", domainId: TestData.domain, accountId: TestData.account),
                members: ["a-child"]
            )
            fixture.close()
        }

        let reopened = try makeFixture()
        defer { reopened.close() }
        let pins = try reopened.hostStore.pinPage(
            domainId: TestData.domain,
            after: nil,
            limit: 10
        )
        XCTAssertEqual(pins.map(\.fileId), ["a-root"])
        XCTAssertEqual(pins.first?.accountId, TestData.account)
        XCTAssertEqual(try reopened.hostStore.pinOccupancy(domainId: TestData.domain).count, 1)
    }

    /// Removing a pin root takes its membership rows with it.
    func testRemovingAPinCascadesItsMembership() throws {
        let fixture = try makeFixture()
        defer { fixture.close() }

        try fixture.extensionStore.addPin(
            Pin(fileId: "a-root", domainId: TestData.domain, accountId: TestData.account),
            members: ["a-child"]
        )
        try fixture.extensionStore.removePin(domainId: TestData.domain, fileId: "a-root")

        XCTAssertEqual(try fixture.extensionStore.pinOccupancy(domainId: TestData.domain), [])
        let orphans = try fixture.extensionStore.store.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pin_membership") ?? -1
        }
        XCTAssertEqual(orphans, 0, "membership must cascade — foreign_keys is ON (R3)")
    }
}
