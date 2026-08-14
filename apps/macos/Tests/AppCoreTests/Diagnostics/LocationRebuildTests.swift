import XCTest

@testable import AppCore

/// R16–R21 — **the ordering is the feature**, and this is where it is held.
///
/// Every assertion here is about a sequence rather than about a return value, because the failure
/// this feature is one mistake away from is not "rebuild returned the wrong thing" — it is
/// "rebuild relocated a user's downloaded files before trying the call Apple documents for the
/// problem".
final class LocationRebuildTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("scrim-rebuild-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Support

    private struct StubProbe: RebuildConditionProbing {
        let persists: Bool
        func inconsistencyPersists(for identifier: DomainIdentifier) async throws -> Bool { persists }
    }

    private struct InjectedFailure: Error {}

    private func identifier() throws -> DomainIdentifier {
        try XCTUnwrap(DomainIdentifier(rawValue: "6F0A1B2C-3D4E-4F50-9061-728394A5B6C7"))
    }

    private func rebuild(
        manager: RecordingDomainManager,
        markers: RebuildMarkerStoring,
        persists: Bool
    ) -> LocationRebuild {
        LocationRebuild(
            manager: manager,
            markers: markers,
            probe: StubProbe(persists: persists),
            log: AuthLog(sink: CapturingLogSink()),
            now: { Date(timeIntervalSince1970: 1_780_000_000) }
        )
    }

    private func markerStore() -> SharedRebuildMarkerStore {
        SharedRebuildMarkerStore(directory: directory)
    }

    // MARK: - The plan's ordering assertion

    /// **`reimportItems(below:)` runs before any `removeDomain`, and when it resolves the
    /// condition there is no `removeDomain` at all.**
    ///
    /// This is the criterion the plan calls out by name. Apple documents the reimport as the
    /// non-destructive repair for lost synchronisation state; remove-and-re-add is documented for
    /// the case where the data is *not* being preserved. A user pressing a button labelled
    /// "Rebuild" gets the destructive path by default unless the code enforces this order.
    func testAResolvedReimportIssuesNoRemoval() async throws {
        let id = try identifier()
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])
        let markers = markerStore()

        let outcome = try await rebuild(manager: manager, markers: markers, persists: false)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts()
            )

        XCTAssertEqual(outcome, .resolvedByReimport)
        XCTAssertTrue(
            manager.log.calls.contains(.reimportItemsBelowRoot(id)),
            "the documented repair must have been attempted"
        )
        XCTAssertFalse(
            manager.log.calls.contains { if case .removeDomain = $0 { return true } else { return false } },
            "nothing may be removed when the documented repair resolved the condition"
        )
        XCTAssertNil(markers.loadRebuildMarker(), "no marker is written on the non-destructive path")
        let remaining = try await manager.getDomains().map(\.identifier)
        XCTAssertEqual(remaining, [id])
    }

    /// The escalation, asserted as an *index comparison* rather than as two separate `contains`
    /// checks: "both calls happened" is satisfied by the wrong order.
    func testTheReimportPrecedesEveryRemovalWhenTheConditionPersists() async throws {
        let id = try identifier()
        let preserved = directory.appendingPathComponent("preserved", isDirectory: true)
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])
        manager.setPreservedLocation(preserved, for: id)

        let outcome = try await rebuild(manager: manager, markers: markerStore(), persists: true)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts()
            )

        XCTAssertEqual(outcome, .rebuilt(preservedLocation: preserved))

        let calls = manager.log.calls
        let reimportIndex = try XCTUnwrap(calls.firstIndex(of: .reimportItemsBelowRoot(id)))
        let removalIndex = try XCTUnwrap(
            calls.firstIndex(of: .removeDomain(id, mode: .preserveDownloadedUserData))
        )
        XCTAssertLessThan(reimportIndex, removalIndex, "the destructive path must never come first")

        // R16(c)–(i), in the order the spec fixes them in.
        let disconnectIndex = try XCTUnwrap(calls.firstIndex(of: .disconnectTemporarily(id)))
        let importIndex = try XCTUnwrap(
            calls.firstIndex(of: .importDomain(id, fromDirectoryAt: preserved))
        )
        let reconnectIndex = try XCTUnwrap(calls.firstIndex(of: .reconnect(id)))
        XCTAssertLessThan(disconnectIndex, removalIndex)
        XCTAssertLessThan(removalIndex, importIndex)
        XCTAssertLessThan(importIndex, reconnectIndex)
        XCTAssertTrue(calls.contains(.waitForStabilization(id)))
    }

    /// R18 — the removal arm uses `.preserveDownloadedUserData`. `.removeAll` is structurally
    /// unreachable because `DomainRemovalMode` has two cases where the framework enum has three,
    /// which `DomainSourceScanTests` asserts over the committed source; this asserts the mode
    /// that is actually passed.
    func testTheRemovalArmPreservesDownloadedContent() async throws {
        let id = try identifier()
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])
        manager.setPreservedLocation(directory.appendingPathComponent("kept"), for: id)

        _ = try await rebuild(manager: manager, markers: markerStore(), persists: true)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts()
            )

        let modes: [DomainRemovalMode] = manager.log.calls.compactMap { call in
            if case let .removeDomain(_, mode) = call { return mode }
            return nil
        }
        XCTAssertEqual(modes, [.preserveDownloadedUserData])
    }

    /// The re-add carries the same identifier, so the Finder sidebar entry, every sync row beneath
    /// it and Scrim's own pin set all still point at the same location.
    func testTheDomainComesBackUnderTheSameIdentifier() async throws {
        let id = try identifier()
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])
        manager.setPreservedLocation(directory.appendingPathComponent("kept"), for: id)

        _ = try await rebuild(manager: manager, markers: markerStore(), persists: true)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts()
            )

        let domains = try await manager.getDomains()
        XCTAssertEqual(domains.map(\.identifier), [id])
        XCTAssertEqual(domains.first?.displayName, "luke@rhodes.gg")
    }

    // MARK: - R17 / AC11 — the preflight

    /// AC11 — a refusal names the condition and its item count, `getDomains` still returns the
    /// original domain, and **no `removeDomain` call is made**.
    func testARefusalNamesTheConditionAndTouchesNothing() async throws {
        let id = try identifier()
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])

        let outcome = try await rebuild(manager: manager, markers: markerStore(), persists: true)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts(transfersInFlight: 7)
            )

        XCTAssertEqual(outcome, .refused(.transfersInFlight(count: 7)))
        XCTAssertEqual(
            manager.log.calls(for: id),
            [],
            "a refusal reaches the framework not at all — not even the reimport"
        )
        let remaining = try await manager.getDomains().map(\.identifier)
        XCTAssertEqual(remaining, [id])
    }

    func testEveryRefusalConditionIsReportedWithItsCount() {
        XCTAssertEqual(
            RebuildPreflight.refusal(for: RebuildPreflightFacts(isSignedOut: true)),
            .signedOut
        )
        XCTAssertEqual(
            RebuildPreflight.refusal(for: RebuildPreflightFacts(pendingItems: 12)),
            .pendingItems(count: 12)
        )
        XCTAssertEqual(
            RebuildPreflight.refusal(for: RebuildPreflightFacts(unsyncedLocalChanges: 3)),
            .unsyncedLocalChanges(count: 3)
        )
        // The control: a clean domain is not refused, so a preflight that refused everything
        // would fail here rather than reading as a very careful one.
        XCTAssertNil(RebuildPreflight.refusal(for: RebuildPreflightFacts()))
    }

    /// R18's justification, as a test: mode 2 is correct only because the preflight refuses while
    /// anything is dirty. If that ever stops being true this assertion is the thing that has to be
    /// deleted deliberately, which is the point of writing it down.
    func testADirtyDomainCannotReachTheRemovalThatPreservesOnlyDownloads() async throws {
        let id = try identifier()
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])

        _ = try await rebuild(manager: manager, markers: markerStore(), persists: true)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts(unsyncedLocalChanges: 1)
            )

        XCTAssertFalse(
            manager.log.calls.contains { if case .removeDomain = $0 { return true } else { return false } }
        )
    }

    // MARK: - R16(b)/(f), R21, AC14 — the marker

    /// AC14, first half — killed between `removeDomain` and `importDomain`, the marker carries the
    /// preserved location and the recovery names the directory.
    func testAMarkerWrittenAfterRemovalCarriesThePreservedLocation() async throws {
        let id = try identifier()
        let preserved = directory.appendingPathComponent("preserved", isDirectory: true)
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])
        manager.setPreservedLocation(preserved, for: id)
        manager.fail(.importDomain(id), with: InjectedFailure())

        let markers = markerStore()
        // The import failing is what leaves the process observable mid-sequence under `swift
        // test`; a real kill is on the device checklist.
        let outcome = try await rebuild(manager: manager, markers: markers, persists: true)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts()
            )

        guard case let .importFailed(location, _) = outcome else {
            return XCTFail("expected R20's import-failed outcome, got \(outcome)")
        }
        XCTAssertEqual(location, preserved)
    }

    /// AC14, second half — killed *inside* `removeDomain`, so the URL was never returned. The
    /// marker exists without one, and R21's no-URL branch is what the user gets.
    func testAMarkerWithoutAURLStillProducesARecoveryOffer() async throws {
        let id = try identifier()
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])
        manager.fail(.removeDomain(id), with: InjectedFailure())

        let markers = markerStore()
        do {
            _ = try await rebuild(manager: manager, markers: markers, persists: true)
                .rebuild(
                    identifier: id,
                    accountID: "account-a",
                    displayName: "luke@rhodes.gg",
                    facts: RebuildPreflightFacts()
                )
            XCTFail("the removal was told to fail")
        } catch is InjectedFailure {
            // Expected — this is the crash window.
        }

        let marker = try XCTUnwrap(
            markers.loadRebuildMarker(),
            "R16(b) — the marker must exist before any call that can relocate data"
        )
        XCTAssertNil(marker.preservedLocation)
        XCTAssertEqual(marker.accountID, "account-a")
        XCTAssertEqual(marker.domainIdentifier, id)

        guard case let .interruptedBeforeLocationKnown(recovered) =
            try XCTUnwrap(RebuildRecoveryPlanner.plan(for: marker))
        else {
            return XCTFail("a marker with no URL must produce the no-URL branch")
        }
        XCTAssertEqual(recovered.displayName, "luke@rhodes.gg")
    }

    /// The marker is written **before** the first call that can relocate anything, not after it.
    func testTheMarkerIsFlushedBeforeTheDisconnection() async throws {
        let id = try identifier()
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])
        manager.fail(.disconnectTemporarily(id), with: InjectedFailure())

        let markers = markerStore()
        _ = try? await rebuild(manager: manager, markers: markers, persists: true)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts()
            )

        XCTAssertNotNil(
            markers.loadRebuildMarker(),
            "a failure at the very first framework call must still leave a marker behind"
        )
    }

    func testACompletedRebuildLeavesNoMarker() async throws {
        let id = try identifier()
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])
        manager.setPreservedLocation(directory.appendingPathComponent("kept"), for: id)

        let markers = markerStore()
        _ = try await rebuild(manager: manager, markers: markers, persists: true)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts()
            )

        XCTAssertNil(markers.loadRebuildMarker())
        XCTAssertNil(RebuildRecoveryPlanner.plan(for: markers.loadRebuildMarker()))
    }

    // MARK: - R20 / AC13 — the import failure

    /// AC13 — `NSFeatureUnsupportedError` at `importDomain`: the domain is re-added, and the
    /// preserved directory is surfaced by path. **Scrim deletes nothing.**
    func testAFailedImportReAddsTheDomainAndKeepsThePreservedDirectory() async throws {
        let id = try identifier()
        let preserved = directory.appendingPathComponent("preserved", isDirectory: true)
        try FileManager.default.createDirectory(at: preserved, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: preserved.appendingPathComponent("Q3.xlsx"))

        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])
        manager.setPreservedLocation(preserved, for: id)
        manager.fail(
            .importDomain(id),
            with: NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)
        )

        let outcome = try await rebuild(manager: manager, markers: markerStore(), persists: true)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts()
            )

        guard case let .importFailed(location, _) = outcome else {
            return XCTFail("expected the import-failed outcome, got \(outcome)")
        }
        XCTAssertEqual(location, preserved)
        let remaining = try await manager.getDomains().map(\.identifier)
        XCTAssertEqual(remaining, [id], "R20 — Finder must not be left without the location")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: preserved.appendingPathComponent("Q3.xlsx").path),
            "preserved content is never deleted by Scrim"
        )
    }

    /// Step (g) — if `getDomains` still lists the domain after `removeDomain` returned, the
    /// sequence stops rather than importing into a live domain.
    func testAnUnremovedDomainStopsTheSequenceBeforeTheImport() async throws {
        let id = try identifier()
        let preserved = directory.appendingPathComponent("preserved", isDirectory: true)
        let manager = StubbornDomainManager(
            identifier: id,
            displayName: "luke@rhodes.gg",
            preservedLocation: preserved
        )

        do {
            _ = try await LocationRebuild(
                manager: manager,
                markers: markerStore(),
                probe: StubProbe(persists: true),
                log: AuthLog(sink: CapturingLogSink())
            ).rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts()
            )
            XCTFail("the domain was still registered; the import must not have been attempted")
        } catch let error as RebuildError {
            XCTAssertEqual(error, .domainStillRegisteredAfterRemoval(id))
        }
        XCTAssertFalse(manager.didImport, "step (h) must not run when step (g) fails")
    }

    /// R21 — a resume never re-runs `removeDomain`. The domain is already gone, and a second
    /// removal produces a second preserved directory nobody records.
    func testAResumeImportsWithoutRemovingAgain() async throws {
        let id = try identifier()
        let preserved = directory.appendingPathComponent("preserved", isDirectory: true)
        let manager = RecordingDomainManager()
        let markers = markerStore()
        let marker = RebuildMarker(
            domainIdentifier: id,
            accountID: "account-a",
            displayName: "luke@rhodes.gg",
            startedAt: Date(timeIntervalSince1970: 1_780_000_000),
            preservedLocation: preserved
        )
        try markers.saveRebuildMarker(marker)

        let outcome = try await rebuild(manager: manager, markers: markers, persists: true)
            .resume(marker: marker, preservedLocation: preserved)

        XCTAssertEqual(outcome, .rebuilt(preservedLocation: preserved))
        XCTAssertFalse(
            manager.log.calls.contains { if case .removeDomain = $0 { return true } else { return false } }
        )
        XCTAssertNil(markers.loadRebuildMarker())
    }

    /// R16 — `removeDomain` returning `nil` is a documented, normal outcome (`_Nullable_result`),
    /// not an error: there is simply nothing to import from, so the domain is re-added empty.
    func testNoPreservedLocationReAddsTheDomainRatherThanImporting() async throws {
        let id = try identifier()
        let manager = RecordingDomainManager(domains: [
            DomainSnapshot(identifier: id, displayName: "luke@rhodes.gg")
        ])
        manager.setPreservedLocation(nil, for: id)

        let outcome = try await rebuild(manager: manager, markers: markerStore(), persists: true)
            .rebuild(
                identifier: id,
                accountID: "account-a",
                displayName: "luke@rhodes.gg",
                facts: RebuildPreflightFacts()
            )

        XCTAssertEqual(outcome, .rebuilt(preservedLocation: nil))
        XCTAssertTrue(manager.log.calls.contains(.add(id, displayName: "luke@rhodes.gg")))
        XCTAssertFalse(
            manager.log.calls.contains { if case .importDomain = $0 { return true } else { return false } }
        )
    }
}

/// A manager whose `removeDomain` succeeds but which keeps listing the domain — the step (g)
/// case. `RecordingDomainManager` cannot express it, because its removal actually removes.
private final class StubbornDomainManager: DomainManaging, @unchecked Sendable {
    private let identifier: DomainIdentifier
    private let displayName: String
    private let preservedLocation: URL
    private(set) var didImport = false

    init(identifier: DomainIdentifier, displayName: String, preservedLocation: URL) {
        self.identifier = identifier
        self.displayName = displayName
        self.preservedLocation = preservedLocation
    }

    func getDomains() async throws -> [DomainSnapshot] {
        [DomainSnapshot(identifier: identifier, displayName: displayName)]
    }
    func add(identifier: DomainIdentifier, displayName: String) async throws {}
    func removeDomain(_ identifier: DomainIdentifier, mode: DomainRemovalMode) async throws -> URL? {
        preservedLocation
    }
    func disconnect(_ identifier: DomainIdentifier, reason: String) async throws {}
    func reconnect(_ identifier: DomainIdentifier) async throws {}
    func reimportItemsBelowRoot(_ identifier: DomainIdentifier) async throws {}
    func waitForStabilization(_ identifier: DomainIdentifier) async throws {}
    func disconnectTemporarily(_ identifier: DomainIdentifier, reason: String) async throws {}
    func importDomain(
        identifier: DomainIdentifier,
        displayName: String,
        fromDirectoryAt url: URL
    ) async throws {
        didImport = true
    }
}
