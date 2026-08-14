import Foundation
import XCTest

@testable import AppCore

/// R3 — the identifier factory, which is the only thing standing between a future non-UUID
/// source and `addDomain`.
final class DomainIdentifierTests: XCTestCase {
    func testAMintedIdentifierIsAUUIDAndSatisfiesTheDocumentedCharsetRule() {
        let identifier = DomainIdentifier.mint()
        XCTAssertNotNil(UUID(uuidString: identifier.rawValue))
        XCTAssertFalse(identifier.rawValue.contains("/"))
        XCTAssertFalse(identifier.rawValue.contains(":"))
    }

    func testTheFactoryRefusesTheCharactersTheHeaderForbids() {
        // Both `NSFileProviderDomain` initialisers document this as a caller obligation, and
        // nothing in the framework validates it — so an identifier carrying one of these would
        // reach `addDomain` and fail somewhere much further away.
        XCTAssertNil(DomainIdentifier(rawValue: "luke@rhodes.gg/drive"))
        XCTAssertNil(DomainIdentifier(rawValue: "account:1"))
        XCTAssertNil(DomainIdentifier(rawValue: ""))
    }

    func testAPlainIdentifierIsAccepted() {
        XCTAssertEqual(DomainIdentifier(rawValue: "abc-123")?.rawValue, "abc-123")
    }

    /// Decoding is the path a *stored* identifier takes, and it must be as strict as minting —
    /// otherwise a bad value written by an older build walks straight into `addDomain`.
    func testDecodingRefusesAnIdentifierTheFactoryWouldHaveRefused() throws {
        let good = try JSONDecoder().decode(
            DomainIdentifier.self,
            from: Data(#""abc-123""#.utf8)
        )
        XCTAssertEqual(good.rawValue, "abc-123")

        XCTAssertThrowsError(
            try JSONDecoder().decode(DomainIdentifier.self, from: Data(#""a/b""#.utf8))
        )
    }

    func testRoundTripsThroughCodable() throws {
        let identifier = DomainIdentifier.mint()
        let data = try JSONEncoder().encode(identifier)
        XCTAssertEqual(try JSONDecoder().decode(DomainIdentifier.self, from: data), identifier)
    }
}

/// R16/R21c — the removal sequence, and the suffix property that makes repair resume rather than
/// restart.
final class RemovalSequenceTests: XCTestCase {
    func testTheOrderIsTombstoneDisconnectRemoveDeleteCredentialPurgeDeleteRecord() {
        XCTAssertEqual(
            RemovalSequence.steps,
            [.tombstone, .disconnect, .removeDomain, .deleteCredential, .purgeStore,
             .deleteAccountRecord]
        )
    }

    /// R4a — the tombstone precedes `removeDomain`, so the whole teardown window is covered.
    /// A purge that only ran at the end would be racing a dying extension it cannot see.
    func testTheTombstonePrecedesRemoveDomain() throws {
        let steps = RemovalSequence.steps
        let tombstone = try XCTUnwrap(steps.firstIndex(of: .tombstone))
        let remove = try XCTUnwrap(steps.firstIndex(of: .removeDomain))
        XCTAssertLessThan(tombstone, remove)
    }

    /// The domain is removed **before** the token is cleared, deliberately against
    /// `openai-gpt56.md` §1.3 step 9: between the two steps the extension is still live, and a
    /// token-less extension answers teardown traffic with unrecoverable auth failures.
    func testTheDomainIsRemovedBeforeTheCredentialIsDeleted() throws {
        let steps = RemovalSequence.steps
        let remove = try XCTUnwrap(steps.firstIndex(of: .removeDomain))
        let credential = try XCTUnwrap(steps.firstIndex(of: .deleteCredential))
        XCTAssertLessThan(remove, credential)
    }

    func testNothingCompletedLeavesTheWholeSequence() {
        XCTAssertEqual(RemovalSequence.remainingSteps(after: nil), RemovalSequence.steps)
    }

    func testEachStepYieldsItsOwnSuffix() {
        for (index, step) in RemovalSequence.steps.enumerated() {
            XCTAssertEqual(
                RemovalSequence.remainingSteps(after: step),
                Array(RemovalSequence.steps[(index + 1)...]),
                "resuming after \(step.rawValue) must be the suffix, not a restart"
            )
        }
    }

    /// AC8's specific clause: a failure after `removeDomain` issues no further `add` before the
    /// token and rows are gone. Expressed here as the property that makes it structurally true —
    /// the remaining work contains no registration step at all.
    func testAFailureAfterRemoveDomainLeavesOnlyTeardownWork() {
        XCTAssertEqual(
            RemovalSequence.remainingSteps(after: .removeDomain),
            [.deleteCredential, .purgeStore, .deleteAccountRecord]
        )
        XCTAssertFalse(
            RemovalSequence.remainingSteps(after: .removeDomain).contains(.removeDomain)
        )
    }
}

/// AC17 — the three repair branches, asserted separately because a single shared repair action
/// passes whichever one it happens to be tested against.
final class RepairPlannerTests: XCTestCase {
    func testOrphanRepairRemovesAndNeverReAdds() {
        let identifier = DomainIdentifier.mint()
        XCTAssertEqual(
            RepairPlanner.plan(for: .orphan(identifier)),
            .removeOrphan(identifier)
        )
    }

    func testUnregisterableRepairRemovesThenAddsTheSameIdentifier() {
        let identifier = DomainIdentifier.mint()
        XCTAssertEqual(
            RepairPlanner.plan(
                for: .unregisterable(identifier, displayName: "luke@work.com")
            ),
            .removeThenAdd(identifier, displayName: "luke@work.com")
        )
    }

    func testInterruptedRemovalResumesFromTheRecordedStep() {
        let identifier = DomainIdentifier.mint()
        XCTAssertEqual(
            RepairPlanner.plan(
                for: .removalInterrupted(identifier, lastCompletedStep: .removeDomain)
            ),
            .resumeRemoval(
                identifier,
                steps: [.deleteCredential, .purgeStore, .deleteAccountRecord]
            )
        )
    }

    /// The two states are opposites — a domain without an account, and an account without a
    /// domain — so the one thing that must never be true is that they plan the same action.
    func testOrphanAndUnregisterableDoNotShareAnAction() {
        let identifier = DomainIdentifier.mint()
        XCTAssertNotEqual(
            RepairPlanner.plan(for: .orphan(identifier)),
            RepairPlanner.plan(for: .unregisterable(identifier, displayName: "x@y.z"))
        )
    }
}
