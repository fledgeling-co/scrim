import AppComposition
@testable import AppCore
import SyncStore
import XCTest

/// SCR-0020 AC4 and AC6 — what the host root hands `DomainCoordinator`, and what termination does.
final class CompositionRootTests: CompositionTestCase {
    private func build(
        manager: RecordingDomainManager = RecordingDomainManager(),
        signaller: RecoverySignalling = RecordingRecoverySignaller()
    ) throws -> HostGraph {
        try HostComposition.build(
            locator: DirectoryAppGroupLocator(directory: directory),
            credentials: InMemoryCredentialStore(),
            domainManager: manager,
            recoverySignaller: signaller
        )
    }

    // MARK: - SCR-0004, the domain observer

    /// Started, not merely constructed. Same distinction as the recovery coordinator below, and
    /// the same reason: the reachability gate is satisfied by a graph that builds an observer and
    /// never calls `start()`, which would leave a domain removed in Finder unnoticed exactly as
    /// before.
    ///
    /// `start()` performs the first `getDomains` before it registers for changes, so a recording
    /// manager that saw that call is evidence the observer ran rather than merely existed.
    func testTheDomainObserverIsStartedByTheLaunchTasks() async throws {
        let manager = RecordingDomainManager()
        let callLog = DomainCallLog()
        let centre = RecordingDomainChangeCentre(log: callLog)
        let graph = try HostComposition.build(
            locator: DirectoryAppGroupLocator(directory: directory),
            credentials: InMemoryCredentialStore(),
            domainManager: manager,
            domainChangeCentre: centre,
            recoverySignaller: RecordingRecoverySignaller()
        )
        defer { graph.store.close() }

        await graph.runLaunchTasks()

        let started = await graph.domainObserver.hasCompletedFirstFetch
        XCTAssertTrue(started, "the observer was built but never started")
        XCTAssertTrue(
            callLog.calls.contains(.registerDomainChangeObserver),
            "nothing registered for domain changes, so a domain vanishing goes unnoticed"
        )
    }

    // MARK: - SCR-0018, the recovery coordinator

    /// **Constructed is not the same as driven, and only one of the two is what the feature
    /// needs.** The reachability gate answers "does a root build this", which a graph that
    /// constructs a coordinator and never calls it satisfies completely — so the gate would go
    /// green over a feature that still does nothing. This asserts the call.
    ///
    /// The transition is what the coordinator acts on: a cause present on one pass and absent on
    /// the next is a condition that has cleared, and the system has to be told, because
    /// `notAuthenticated` stops it retrying until it is re-triggered.
    func testAClearedCauseIsSignalledFromTheLaunchTasks() async throws {
        let signaller = RecordingRecoverySignaller()
        let graph = try build(signaller: signaller)
        defer { graph.store.close() }

        let record = AccountRecord(
            accountID: "sub-recovery",
            email: "a@example.com",
            domainIdentifier: DomainIdentifier.mint()
        )
        try graph.accountRecords.upsert(record)
        let domainID = record.domainIdentifier.rawValue

        // The error row is written through an **extension-role** store on the same container,
        // because that is the only role permitted to write sync state — and it is also how this
        // happens in production: the extension records the condition, the host notices it clear.
        let extensionStore = try ExtensionStore.open(
            locator: DirectoryAppGroupLocator(directory: directory)
        )
        defer { extensionStore.close() }
        _ = try extensionStore.recordError(
            domainId: domainID,
            errorClass: ErrorClass.authenticationFailed,
            fileId: nil,
            message: "backing off"
        )
        // Through `runLaunchTasks()`, not `observeRecoveries()` directly. Calling the method
        // straight would assert that it works while proving nothing about whether anything calls
        // it — which is the same shape as the defect being fixed, and is what the first version of
        // this test did: it passed with the call deleted from the launch path.
        await graph.runLaunchTasks()
        XCTAssertTrue(signaller.calls.isEmpty, "nothing has cleared yet")

        // The condition clears, and the next pass must tell the system.
        try extensionStore.clearError(
            domainId: domainID, errorClass: ErrorClass.authenticationFailed, fileId: nil)
        await graph.runLaunchTasks()

        XCTAssertTrue(
            signaller.calls.contains(.workingSet(domainID: domainID)),
            """
            a cleared condition did not signal the working set. Until 2026-08-15 nothing \
            constructed this coordinator at all, so every recovery was dropped silently.
            """
        )
    }

    // MARK: - AC4

    /// **By identity over the registered set, never by count.** A count check passes forever at
    /// two: add a third cache, forget to register it, and the composite still has two members
    /// while a removed account's rendered thumbnails stay on disk (SCR-0012's own report).
    func testTheCompositePurgeIsExactlyTheRegisteredSet() throws {
        let graph = try build()
        defer { graph.store.close() }

        let registered = Set(graph.registeredPurges.map { ObjectIdentifier($0.purge as AnyObject) })
        let composed = Set(graph.domainPurge.members.map { ObjectIdentifier($0 as AnyObject) })

        XCTAssertEqual(
            composed,
            registered,
            """
            the purge handed to DomainCoordinator is not the registered set. R6: adding a cache \
            without registering it must fail here.
            """
        )
        XCTAssertTrue(
            graph.registeredPurges.contains { $0.name == "thumbnailCache" },
            "SCR-0012's cache is not registered, so R25's purge never reaches it"
        )
    }

    /// The behavioural half, which is what makes the identity check more than bookkeeping: a real
    /// removal has to reach **both** members. If the root passed the store alone this fails on the
    /// thumbnail directory, which is exactly the state SCR-0012's report warns about.
    func testRemovingAnAccountPurgesTheStoreAndTheThumbnailCache() async throws {
        let manager = RecordingDomainManager()
        let graph = try build(manager: manager)
        defer { graph.store.close() }

        let record = ExtensionAssemblyFixtures.record
        try graph.accountRecords.upsert(record)

        // A thumbnail on disk for this domain, written where `DiskThumbnailCache` keeps them.
        let thumbnails = directory
            .appendingPathComponent(DiskThumbnailCache.directoryName, isDirectory: true)
            .appendingPathComponent(
                ThumbnailKey.sanitized(record.domainIdentifier.rawValue),
                isDirectory: true
            )
        try FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
        let rendered = thumbnails.appendingPathComponent("cached.jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: rendered)

        // A row belonging to the same domain, so the store half is observable too.
        try graph.store.enqueue(
            Command(domainId: record.domainIdentifier.rawValue, name: .freeUpSpace)
        )

        _ = try await graph.domains.removeAccount(
            accountID: record.accountID,
            mode: .preserveDownloadedUserData
        )

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: rendered.path),
            """
            the removed account's rendered thumbnails are still on disk — the purge reached the \
            store and not the cache (R6)
            """
        )
        XCTAssertEqual(
            try graph.store.commandRowPage(
                domainId: record.domainIdentifier.rawValue,
                states: [],
                after: nil,
                limit: 100
            ).count,
            0
        )
        XCTAssertNil(try graph.accountRecords.record(for: record.accountID))
    }

    // MARK: - AC6

    /// R9 — **termination disconnects nothing, removes nothing and mutates no domain.**
    ///
    /// A prohibition can only be shown by a recorder seeing nothing, so this builds the real root
    /// and asserts the framework seam was never touched across the whole life of the graph. There
    /// is deliberately no termination member to call: SCR-0008 clause 2 bans a termination hook by
    /// name across `Sources/`, and an empty one here would be exactly where a future `disconnect`
    /// "for tidiness at quit" gets added — which would stop sync for a user who merely closed a
    /// menu-bar app.
    func testBuildingAndDroppingTheGraphRunsNoDomainMutation() throws {
        let manager = RecordingDomainManager()
        var graph: HostGraph? = try build(manager: manager)
        graph?.store.close()
        graph = nil

        XCTAssertEqual(
            manager.log.calls,
            [],
            "the host mutated a domain without being asked to (R9)"
        )
    }

    /// The other half of AC6, over this module's own sources: no termination hook, no app
    /// delegate, and no direct framework teardown call anywhere in the composition root.
    func testTheCompositionRootDeclaresNoTeardownPath() throws {
        let root = CompositionTestSupport.repositoryFile("apps/macos/Sources/AppComposition")
        let walker = try XCTUnwrap(
            FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        )
        var scanned = 0
        for case let file as URL in walker where file.pathExtension == "swift" {
            scanned += 1
            let source = try String(contentsOf: file, encoding: .utf8)
            for banned in [
                "applicationWillTerminate", "NSApplicationDelegateAdaptor",
                "removeDomain(", "disconnect(",
            ] {
                XCTAssertFalse(
                    source.contains(banned),
                    "\(file.lastPathComponent) reaches for '\(banned)' — quitting must not stop sync"
                )
            }
        }
        XCTAssertGreaterThan(scanned, 1, "the scan read nothing, so its clean result means nothing")
    }

    /// The recorder has to be able to see a mutation, or the assertion above proves nothing.
    func testTheRecorderSeesADomainMutationWhereOneHappens() async throws {
        let manager = RecordingDomainManager()
        let graph = try build(manager: manager)
        defer { graph.store.close() }

        try graph.accountRecords.upsert(ExtensionAssemblyFixtures.record)
        await graph.registerDomain(for: ExtensionAssemblyFixtures.accountID)

        XCTAssertFalse(
            manager.log.calls.isEmpty,
            "the recorder saw nothing during a registration, so its silence at termination is meaningless"
        )
    }

    // MARK: - The root itself

    /// AC1's design constraint, stated as a test: the root builds with no signing, no App Group
    /// and no registered domain. A root that needed any of those could not be asserted about in
    /// the only lane this project gates.
    func testTheRootBuildsWithoutASignedBuild() throws {
        let graph = try build()
        defer { graph.store.close() }
        XCTAssertEqual(
            graph.inventory,
            [
                "DomainCoordinator", "DomainObserver", "LaunchOrphanSweep",
                "RecoveryCoordinator",
            ]
        )
    }

    /// The unavailable arm hands back a store that **throws by name**, never an in-memory one.
    /// An in-memory default is the whole of this item's defect: the app compiled, ran, signed in,
    /// showed a connected account and forgot it at quit.
    func testAnUnopenableContainerYieldsAStoreThatSaysWhyRatherThanOneThatForgets() throws {
        let outcome = HostComposition.attempt(
            locator: AppGroupLocator(groupIdentifier: "group.app.scrim.does-not-exist")
        )
        guard case let .unavailable(reason) = outcome else {
            return XCTFail("an unentitled process must not report a ready graph")
        }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertThrowsError(try outcome.accountRecords.allRecords())
        XCTAssertThrowsError(try outcome.accountRecords.upsert(ExtensionAssemblyFixtures.record))
    }
}
