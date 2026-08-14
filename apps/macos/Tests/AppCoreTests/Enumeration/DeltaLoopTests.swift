import Foundation
import SyncStore
import XCTest

@testable import AppCore

/// The delta loop: one `changes.list` per change log, per-log isolation, the clause 17
/// discriminator, backoff, reachability and the interval.
final class DeltaLoopTests: XCTestCase {
    private var store: ExtensionStore!
    private var directory: URL!
    private var client: RecordingDriveClient!
    private var signalling: RecordingSignalling!

    private let domain = EnumerationFixtures.domainId

    override func setUpWithError() throws {
        try super.setUpWithError()
        let made = try EnumerationFixtures.makeStore()
        store = made.store
        directory = made.directory
        client = RecordingDriveClient()
        signalling = RecordingSignalling()
    }

    override func tearDownWithError() throws {
        store?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
        store = nil
        directory = nil
        try super.tearDownWithError()
    }

    private func makeLoop(
        sleeper: Sleeping = RecordingSleeper(),
        jitter: JitterSource = RecordingJitter(),
        reachability: NetworkReachability = AlwaysReachable(),
        clock: DateProviding = FixedClock()
    ) -> DeltaLoop {
        DeltaLoop(
            domainId: domain,
            store: store,
            client: client,
            signalling: signalling,
            clock: clock,
            sleeper: sleeper,
            jitter: jitter,
            reachability: reachability
        )
    }

    private func anchor(_ scope: ChangeLogScope) throws -> SyncAnchor? {
        try store.anchor(domainId: domain, scope: scope.storeScope)
    }

    // MARK: - Clause 13 / 14 — one log per shared drive, plus the user log

    func testFirstRunObtainsOneStartTokenPerChangeLogAndPersistsEachOne() async throws {
        client.sharedDrives = [
            DriveSharedDrive(id: "drive-a", name: "Team A"),
            DriveSharedDrive(id: "drive-b", name: "Team B"),
        ]

        let loop = makeLoop()
        let outcome = await loop.tick()

        XCTAssertEqual(outcome.logsRead, 3, "the user log plus one per shared drive")
        XCTAssertEqual(
            Set(client.snapshot().startPageTokenScopes),
            [.userLog, .sharedDrive("drive-a"), .sharedDrive("drive-b")],
            """
            shared drives keep change logs separate from the user's, so N drives need N+1 start \
            tokens — `includeItemsFromAllDrives` governs which items a response may contain, not \
            which log is read
            """
        )
        for scope in [ChangeLogScope.userLog, .sharedDrive("drive-a"), .sharedDrive("drive-b")] {
            XCTAssertNotNil(
                try anchor(scope),
                "clause 13 persists each token before any enumeration result is reported"
            )
        }
        XCTAssertTrue(
            client.snapshot().changeListRequests.isEmpty,
            "the first pass obtains tokens; it does not read history that predates them"
        )
    }

    func testEachChangeLogIsReadWithItsOwnTokenAndItsOwnDriveId() async throws {
        client.sharedDrives = [DriveSharedDrive(id: "drive-a", name: "Team A")]
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.userLog.storeScope,
            cursor: "user-token"
        )
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.sharedDrive("drive-a").storeScope,
            cursor: "drive-token"
        )

        _ = await makeLoop().tick()

        let requests = client.snapshot().changeListRequests
        XCTAssertEqual(requests.count, 2)
        let byScope = Dictionary(uniqueKeysWithValues: requests.map { ($0.scope, $0) })
        XCTAssertEqual(byScope[.userLog]?.pageToken, "user-token")
        XCTAssertNil(byScope[.userLog]?.scope.driveId)
        XCTAssertEqual(byScope[.sharedDrive("drive-a")]?.pageToken, "drive-token")
        XCTAssertEqual(byScope[.sharedDrive("drive-a")]?.scope.driveId, "drive-a")
    }

    /// One shared drive failing must not stop the others and must not touch their tokens. A
    /// single try/catch around the whole tick is the bug this asserts against.
    func testOneLogFailingLeavesTheOthersReadAndEveryTokenIntact() async throws {
        client.sharedDrives = [DriveSharedDrive(id: "drive-a", name: "Team A")]
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.userLog.storeScope,
            cursor: "user-token"
        )
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.sharedDrive("drive-a").storeScope,
            cursor: "drive-token"
        )
        // The user log is read first, so this failure lands on it.
        client.changeListFailures = [.transient(status: 503, detail: "backend error")]
        client.changePages[ChangeLogScope.sharedDrive("drive-a").storeScope] = [
            DriveChangePage(
                changes: [DriveChange(fileId: "f1", file: EnumerationFixtures.file(id: "f1", name: "f1.bin"))],
                newStartPageToken: "drive-token-2"
            )
        ]

        let outcome = await makeLoop().tick()

        XCTAssertEqual(outcome.logsFailed, 1)
        XCTAssertEqual(outcome.logsRead, 1)
        XCTAssertEqual(try anchor(.userLog)?.anchorCursor, "user-token", "the failed log keeps its token")
        XCTAssertEqual(try anchor(.sharedDrive("drive-a"))?.anchorCursor, "drive-token-2")
        XCTAssertNotNil(try store.item(domainId: domain, fileId: "f1"))
    }

    // MARK: - AC14 (clause 17) — only a token-naming 400/404 discards

    func testOnlyABodyNamingThePageTokenDiscardsIt() async throws {
        let cases: [(name: String, failure: DriveFailure, discards: Bool)] = [
            ("401", .authorizationFailed(status: 401, detail: "unauthorized"), false),
            ("403 permission", .transient(status: 403, detail: "insufficient permissions"), false),
            ("429", .rateLimited(status: 429, detail: "rate limit"), false),
            ("500", .transient(status: 500, detail: "backend error"), false),
            ("400 not about the token", .transient(status: 400, detail: "Invalid value for q"), false),
            ("404 not about the token", .transient(status: 404, detail: "File not found"), false),
            ("dropped connection", .transient(status: nil, detail: "connection lost"), false),
            ("400 naming the token", .pageTokenRejected(status: 400, detail: "Invalid Value pageToken"), true),
            ("404 naming the token", .pageTokenRejected(status: 404, detail: "pageToken not found"), true),
        ]

        for testCase in cases {
            let made = try EnumerationFixtures.makeStore()
            defer {
                made.store.close()
                try? FileManager.default.removeItem(at: made.directory)
            }
            let localClient = RecordingDriveClient()
            localClient.changeListFailures = [testCase.failure]
            localClient.startPageTokens[ChangeLogScope.userLog.storeScope] = "replacement"
            try made.store.persistChangeLogToken(
                domainId: domain,
                scope: ChangeLogScope.userLog.storeScope,
                cursor: "original-token"
            )
            let loop = DeltaLoop(
                domainId: domain,
                store: made.store,
                client: localClient,
                signalling: RecordingSignalling(),
                sleeper: RecordingSleeper(),
                jitter: RecordingJitter()
            )

            let outcome = await loop.tick()
            let stored = try made.store.anchor(
                domainId: domain,
                scope: ChangeLogScope.userLog.storeScope
            )

            if testCase.discards {
                XCTAssertTrue(outcome.didDiscardToken, "\(testCase.name) must discard")
                XCTAssertEqual(
                    stored?.anchorCursor,
                    "replacement",
                    "\(testCase.name): clause 17 re-obtains a token after discarding"
                )
            } else {
                XCTAssertFalse(outcome.didDiscardToken, "\(testCase.name) must not discard")
                XCTAssertEqual(
                    stored?.anchorCursor,
                    "original-token",
                    """
                    \(testCase.name): the stored token must be byte-identical. Discarding on a \
                    transient fault turns every network blip into a full re-enumeration of a \
                    100,000-item Drive, and the system drops its own cache with it.
                    """
                )
            }
        }
    }

    /// A discard has to be signalled even though it changed no rows. The discard is what makes the
    /// next `enumerateChanges` report `syncAnchorExpired`; with no signal, nothing would ask, and
    /// the domain would sit quietly stale until something else happened to prompt an enumeration.
    func testADiscardedTokenSignalsTheWorkingSetEvenWithNoRowsChanged() async throws {
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.userLog.storeScope,
            cursor: "original"
        )
        client.changeListFailures = [
            .pageTokenRejected(status: 400, detail: "Invalid Value pageToken")
        ]

        let outcome = await makeLoop().tick()

        XCTAssertTrue(outcome.didDiscardToken)
        XCTAssertEqual(outcome.itemsChanged, 0)
        XCTAssertEqual(outcome.itemsDeleted, 0)
        XCTAssertEqual(
            signalling.workingSetSignals,
            [domain],
            "exactly one signal, and it is the working set — a discard still needs telling"
        )
    }

    /// The classifier itself, on real Drive error envelopes rather than on our own enum.
    func testTheClassifierReadsTheBodyRatherThanTheStatus() {
        let tokenBody = Data(
            """
            {"error":{"code":400,"message":"Invalid Value","errors":[
              {"domain":"global","reason":"invalid","message":"Invalid Value","location":"pageToken",
               "locationType":"parameter"}]}}
            """.utf8
        )
        guard case .pageTokenRejected = DriveErrorClassifier.classify(status: 400, body: tokenBody)
        else { return XCTFail("a 400 whose body names pageToken is the one discard case") }

        let otherBody = Data(
            """
            {"error":{"code":400,"message":"Invalid Value","errors":[
              {"reason":"invalid","message":"Invalid Value","location":"q"}]}}
            """.utf8
        )
        XCTAssertTrue(
            DriveErrorClassifier.classify(status: 400, body: otherBody).isTransient,
            "the same status with a different location must not discard the token"
        )

        let rateLimited = Data(
            """
            {"error":{"code":403,"errors":[{"reason":"userRateLimitExceeded","message":"Rate Limit"}]}}
            """.utf8
        )
        guard case .rateLimited = DriveErrorClassifier.classify(status: 403, body: rateLimited) else {
            return XCTFail("403 userRateLimitExceeded is clause 23's backoff case")
        }

        let permission = Data(
            """
            {"error":{"code":403,"errors":[{"reason":"insufficientFilePermissions"}]}}
            """.utf8
        )
        if case .rateLimited = DriveErrorClassifier.classify(status: 403, body: permission) {
            XCTFail("a permission 403 must not be treated as rate limiting")
        }
    }

    /// The hole a raw substring scan leaves: an unrelated error mentioning a *file* called
    /// "pageToken" would discard a healthy token and cost a full re-enumeration of the domain.
    func testAFileNamedPageTokenInAnUnrelatedErrorDoesNotDiscardTheToken() {
        let body = Data(
            """
            {"error":{"code":404,"message":"File not found: pageToken.txt","errors":[
              {"reason":"notFound","message":"File not found: pageToken.txt","location":"fileId"}]}}
            """.utf8
        )
        let classified = DriveErrorClassifier.classify(status: 404, body: body)
        if case .pageTokenRejected = classified {
            XCTFail(
                """
                a 404 about a *file* named pageToken.txt must not discard the change-log token: \
                Drive's own stale-token error carries location=pageToken, so the location field \
                is the discriminator and the prose is not
                """
            )
        }
        XCTAssertTrue(classified.isTransient)
    }

    // MARK: - AC10 (clauses 23, 24)

    func testRateLimitingBacksOffOnGooglesFormulaAndReportsNoFault() async throws {
        let sleeper = RecordingSleeper()
        // Distinct sub-second components, so "differing between retries" is deterministic.
        let jitter = SequenceJitter(values: [0.1, 0.4, 0.7, 0.25, 0.9, 0.55, 0.3, 0.8, 0.15, 0.6])
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.userLog.storeScope,
            cursor: "token"
        )
        // More failures than the retry budget, so the tick ends while still rate limited: the
        // success path clears the row (which is correct — the state is "backing off now"), and a
        // test that let it succeed would assert on a row the code had just deleted.
        client.changeListFailures = Array(
            repeating: DriveFailure.rateLimited(status: 429, detail: "Rate Limit Exceeded"),
            count: 20
        )

        _ = await makeLoop(sleeper: sleeper, jitter: jitter).tick()

        let gaps = sleeper.recorded
        XCTAssertGreaterThanOrEqual(gaps.count, 8, "the retries must reach the 64 s cap")
        let backoff = DriveBackoff()
        for (attempt, gap) in gaps.enumerated() {
            let expected = backoff.range(forAttempt: attempt)
            XCTAssertTrue(
                expected.contains(gap),
                "gap \(attempt) was \(gap)s, outside min(2^n + random_ms, 64) = \(expected)"
            )
        }
        XCTAssertEqual(gaps.last, DriveBackoff.maximumBackoffSeconds, "capped at 64 s")
        let uncapped = gaps.filter { $0 < DriveBackoff.maximumBackoffSeconds }
        XCTAssertEqual(
            Set(uncapped.map { $0.truncatingRemainder(dividingBy: 1) }).count,
            uncapped.count,
            "random_ms is recalculated per retry, so the sub-second components differ"
        )

        // Clause 24 — a state and a next-attempt time in the store, and no user-visible error.
        let rows = try store.errorPage(domainId: domain, faultsOnly: false, after: nil, limit: 50)
        let rateLimited = try XCTUnwrap(rows.first { $0.errorClass == .rateLimited })
        XCTAssertFalse(rateLimited.isFault, "backing off is normal operation during a first sync")
        XCTAssertNotNil(rateLimited.nextAttemptAt)
        XCTAssertTrue(
            try store.errorPage(domainId: domain, faultsOnly: true, after: nil, limit: 50).isEmpty,
            "no fault row may be produced by rate limiting"
        )
        XCTAssertEqual(
            try anchor(.userLog)?.anchorCursor,
            "token",
            "rate limiting never touches a stored token"
        )
    }

    // MARK: - AC15 (clause 25)

    func testLosingTheNetworkSuspendsThePollAndKeepsTheTokenByteIdentical() async throws {
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.userLog.storeScope,
            cursor: "token"
        )
        let reachability = MutableReachability(isReachable: false)
        let loop = makeLoop(reachability: reachability)

        let offline = await loop.tick()
        XCTAssertTrue(offline.wasSuspended)
        XCTAssertEqual(offline.logsRead, 0)
        XCTAssertTrue(client.snapshot().changeListRequests.isEmpty)
        XCTAssertEqual(try anchor(.userLog)?.anchorCursor, "token")
        let offlineRow = try store.errorPage(domainId: domain, faultsOnly: false, after: nil, limit: 10)
            .first { $0.errorClass == .offline }
        XCTAssertNotNil(offlineRow)
        XCTAssertEqual(offlineRow?.isFault, false, "offline is the system working, not a fault")

        reachability.set(true)
        let resumed = await loop.tick()
        XCTAssertFalse(resumed.wasSuspended)
        XCTAssertEqual(resumed.logsRead, 1, "polling resumes on reachability")
        XCTAssertEqual(try anchor(.userLog)?.anchorCursor, "token")
    }

    // MARK: - AC16 (clause 22)

    func testTheIntervalIsReReadFromTheStoreOnEveryTick() async throws {
        let loop = makeLoop()
        let initial = try await loop.currentIntervalSeconds()
        XCTAssertEqual(
            initial,
            SyncSettings.defaultPollIntervalSeconds,
            "a domain with no setting polls at the mock's default of 30 s"
        )

        try store.setPollInterval(domainId: domain, seconds: 15)
        let afterChange = try await loop.currentIntervalSeconds()
        XCTAssertEqual(
            afterChange,
            15,
            """
            the loop must re-read the interval rather than caching it — a cached value is what \
            makes a settings change need a restart, which clause 22 forbids
            """
        )
        try store.setPollInterval(domainId: domain, seconds: 600)
        let afterSecondChange = try await loop.currentIntervalSeconds()
        XCTAssertEqual(afterSecondChange, 600)
        XCTAssertEqual(SyncSettings.offeredPollIntervalsSeconds, [15, 30, 120, 600])
    }

    // MARK: - AC4 (clause 14 + 19) — a change reaches the store, and the working set is signalled

    func testAChangeAppearingAtTIsInTheStoreAndSignalledOnTheNextTick() async throws {
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.userLog.storeScope,
            cursor: "token"
        )
        let loop = makeLoop()

        // Before T: the log is quiet, so nothing changes and nothing is signalled.
        let quiet = await loop.tick()
        XCTAssertFalse(quiet.didSignalWorkingSet)
        XCTAssertEqual(signalling.workingSetSignals.count, 0)

        // T: the double starts returning a change.
        client.changePages[ChangeLogScope.userLog.storeScope] = [
            DriveChangePage(
                changes: [
                    DriveChange(
                        fileId: "new-1",
                        file: EnumerationFixtures.file(id: "new-1", name: "arrived.bin")
                    )
                ],
                newStartPageToken: "token-2"
            )
        ]

        let outcome = await loop.tick()
        XCTAssertEqual(outcome.itemsChanged, 1)
        XCTAssertEqual(try store.item(domainId: domain, fileId: "new-1")?.name, "arrived.bin")
        XCTAssertTrue(outcome.didSignalWorkingSet)
        XCTAssertEqual(signalling.workingSetSignals, [domain])
        XCTAssertEqual(try anchor(.userLog)?.anchorCursor, "token-2")
    }

    /// AC4's repeatable half, run 20 times: a change present in the log at tick time is in the
    /// store and signalled by the **end of that same tick**, never one poll later.
    ///
    /// The wall-clock half of the criterion — "by T+45s over 20 consecutive runs" — is not
    /// asserted here and cannot be: the loop's sleep is injected precisely so the delay is a
    /// recorded value rather than a wait, so there is no elapsed time for a run to exceed. What a
    /// bound of one interval plus one tick rests on is this property plus the interval, and this
    /// is the half a hermetic test can hold. The wall-clock and live-Drive halves are the release
    /// soak check in the plan's manual checklist.
    func testEveryRunPicksUpAChangeWithinTheTickItAppearsIn() async throws {
        for run in 0..<20 {
            let made = try EnumerationFixtures.makeStore()
            defer {
                made.store.close()
                try? FileManager.default.removeItem(at: made.directory)
            }
            let localClient = RecordingDriveClient()
            let localSignalling = RecordingSignalling()
            try made.store.persistChangeLogToken(
                domainId: domain,
                scope: ChangeLogScope.userLog.storeScope,
                cursor: "token"
            )
            localClient.changePages[ChangeLogScope.userLog.storeScope] = [
                DriveChangePage(
                    changes: [
                        DriveChange(
                            fileId: "run-\(run)",
                            file: EnumerationFixtures.file(id: "run-\(run)", name: "r\(run).bin")
                        )
                    ],
                    newStartPageToken: "token-2"
                )
            ]

            let outcome = await DeltaLoop(
                domainId: domain,
                store: made.store,
                client: localClient,
                signalling: localSignalling
            ).tick()

            XCTAssertEqual(outcome.itemsChanged, 1, "run \(run)")
            XCTAssertNotNil(
                try made.store.item(domainId: domain, fileId: "run-\(run)"),
                "run \(run): the change must be in the store by the end of the tick it appeared in"
            )
            XCTAssertEqual(
                localSignalling.workingSetSignals,
                [domain],
                "run \(run): exactly one working-set signal, in the same tick"
            )
        }
    }

    // MARK: - AC7 (clause 19)

    func testADeltaTouchingTwoFoldersSignalsExactlyOnceAndOnlyTheWorkingSet() async throws {
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.userLog.storeScope,
            cursor: "token"
        )
        client.changePages[ChangeLogScope.userLog.storeScope] = [
            DriveChangePage(
                changes: [
                    DriveChange(
                        fileId: "a",
                        file: EnumerationFixtures.file(id: "a", name: "a.bin", parents: ["folder-1"])
                    ),
                    DriveChange(
                        fileId: "b",
                        file: EnumerationFixtures.file(id: "b", name: "b.bin", parents: ["folder-2"])
                    ),
                ],
                newStartPageToken: "token-2"
            )
        ]

        _ = await makeLoop().tick()

        XCTAssertEqual(
            signalling.workingSetSignals.count,
            1,
            """
            exactly one signal for a batch touching two folders. The earlier form of this clause \
            asked for one call per affected parent plus the working set — but \
            NSFileProviderManager.h says other container identifiers are ignored on a replicated \
            extension, so those calls would have been discarded and the suite green over them.
            """
        )
        XCTAssertEqual(signalling.workingSetSignals, [domain])
    }

    /// The negative half of AC7, made structural rather than observational: `SyncSignalling` has
    /// no member that can carry a container identifier, so a per-folder signal is not something
    /// this feature can express — which is stronger than asserting it did not happen once.
    func testTheSignallingSurfaceCannotExpressAPerFolderSignal() throws {
        let source = try String(
            contentsOf: repositoryFile("apps/macos/Sources/AppCore/Enumeration/DeltaLoop.swift"),
            encoding: .utf8
        )
        let start = try XCTUnwrap(source.range(of: "public protocol SyncSignalling"))
        let end = try XCTUnwrap(source.range(of: "}", range: start.upperBound..<source.endIndex))
        let body = String(source[start.upperBound..<end.lowerBound])
        XCTAssertTrue(body.contains("signalWorkingSet"), "the scan must see the one member")
        XCTAssertFalse(
            body.contains("containerItemIdentifier") || body.contains("NSFileProviderItemIdentifier"),
            "no member of SyncSignalling may take a container identifier"
        )
    }

    // MARK: - AC12 (clause 16)

    func testATrashIsAnUpdateAndAPermanentRemovalIsADelete() async throws {
        try store.applyEnumerationDelta(
            EnumerationDelta(
                domainId: domain,
                upserts: [
                    ItemMapping.item(
                        from: EnumerationFixtures.file(id: "t1", name: "doomed.bin", parents: ["folder-1"]),
                        domainId: domain,
                        emittedName: "doomed.bin",
                        driveId: nil
                    ),
                    ItemMapping.item(
                        from: EnumerationFixtures.file(id: "d1", name: "gone.bin", parents: ["folder-1"]),
                        domainId: domain,
                        emittedName: "gone.bin",
                        driveId: nil
                    ),
                ]
            )
        )
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.userLog.storeScope,
            cursor: "token"
        )
        client.changePages[ChangeLogScope.userLog.storeScope] = [
            DriveChangePage(
                changes: [
                    DriveChange(
                        fileId: "t1",
                        file: EnumerationFixtures.file(
                            id: "t1",
                            name: "doomed.bin",
                            parents: ["folder-1"],
                            trashed: true
                        )
                    ),
                    DriveChange(fileId: "d1", removed: true),
                ],
                newStartPageToken: "token-2"
            )
        ]

        _ = await makeLoop().tick()

        let trashed = try XCTUnwrap(try store.item(domainId: domain, fileId: "t1"))
        XCTAssertEqual(
            trashed.parentId,
            EnumerationContainer.trashSentinel,
            "trashing is a re-parent to the trash container, not a deletion"
        )
        XCTAssertTrue(trashed.isTrashed)
        XCTAssertNil(
            try store.item(domainId: domain, fileId: "d1"),
            "a permanent removal deletes the row"
        )

        let journal = try store.changeJournalPage(domainId: domain, afterGeneration: 1, limit: 50)
        XCTAssertEqual(journal.first { $0.fileId == "t1" }?.kind, .update)
        XCTAssertEqual(journal.first { $0.fileId == "d1" }?.kind, .delete)
    }

    // MARK: - AC11

    func testAKilledLoopResumesFromItsLastTokenAndConvergesOnTheSameItemSet() async throws {
        let pages = [
            DriveChangePage(
                changes: [
                    DriveChange(fileId: "f1", file: EnumerationFixtures.file(id: "f1", name: "one.bin"))
                ],
                newStartPageToken: "token-2"
            ),
            DriveChangePage(
                changes: [
                    DriveChange(fileId: "f2", file: EnumerationFixtures.file(id: "f2", name: "two.bin"))
                ],
                newStartPageToken: "token-3"
            ),
        ]

        // Uninterrupted: one loop reads both pages across two ticks.
        try store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.userLog.storeScope,
            cursor: "token-1"
        )
        client.changePages[ChangeLogScope.userLog.storeScope] = pages
        let straight = makeLoop()
        _ = await straight.tick()
        _ = await straight.tick()
        let uninterrupted = try store.itemPage(domainId: domain, parentId: "root", after: nil, limit: 50)
            .map(\.fileId)
            .sorted()
        let finalToken = try anchor(.userLog)?.anchorCursor

        // Interrupted: a fresh store, a fresh loop after the first tick — the extension dying and
        // relaunching. It must reach the same place.
        let made = try EnumerationFixtures.makeStore()
        defer {
            made.store.close()
            try? FileManager.default.removeItem(at: made.directory)
        }
        let secondClient = RecordingDriveClient()
        secondClient.changePages[ChangeLogScope.userLog.storeScope] = pages
        try made.store.persistChangeLogToken(
            domainId: domain,
            scope: ChangeLogScope.userLog.storeScope,
            cursor: "token-1"
        )
        _ = await DeltaLoop(
            domainId: domain,
            store: made.store,
            client: secondClient,
            signalling: RecordingSignalling()
        ).tick()
        // A brand-new loop instance holding no in-memory state, exactly as after a relaunch.
        _ = await DeltaLoop(
            domainId: domain,
            store: made.store,
            client: secondClient,
            signalling: RecordingSignalling()
        ).tick()

        let resumed = try made.store.itemPage(domainId: domain, parentId: "root", after: nil, limit: 50)
            .map(\.fileId)
            .sorted()
        XCTAssertEqual(resumed, uninterrupted)
        XCTAssertEqual(
            try made.store.anchor(domainId: domain, scope: ChangeLogScope.userLog.storeScope)?
                .anchorCursor,
            finalToken
        )
        XCTAssertEqual(
            secondClient.snapshot().changeListRequests.map(\.pageToken),
            ["token-1", "token-2"],
            "the relaunched loop resumes from the persisted token rather than from the start"
        )
    }

    // MARK: - Clause 20 — the reason column is what makes removal safe

    func testWorkingSetMembershipSurvivesUntilNoReasonRemains() async throws {
        try store.addWorkingSetReason(domainId: domain, fileId: "f1", reason: .materialized)
        try store.addWorkingSetReason(domainId: domain, fileId: "f1", reason: .pinned)
        XCTAssertEqual(
            try store.workingSetReasons(domainId: domain, fileId: "f1"),
            [.materialized, .pinned]
        )

        // This feature clears exactly one reason. A rule of "remove when not materialized" would
        // evict a pinned item the moment macOS evicted its bytes — which is the defect the reason
        // column exists to prevent.
        try store.removeWorkingSetReason(domainId: domain, fileId: "f1", reason: .materialized)
        XCTAssertEqual(try store.workingSetReasons(domainId: domain, fileId: "f1"), [.pinned])
        XCTAssertEqual(try store.workingSetPage(domainId: domain, after: nil, limit: 10), ["f1"])

        try store.removeWorkingSetReason(domainId: domain, fileId: "f1", reason: .pinned)
        XCTAssertTrue(try store.workingSetReasons(domainId: domain, fileId: "f1").isEmpty)
        XCTAssertTrue(try store.workingSetPage(domainId: domain, after: nil, limit: 10).isEmpty)
    }

    /// The vocabulary has to be complete now, or SCR-0015 / SCR-0007 / SCR-0017 need a schema
    /// change to write theirs.
    ///
    /// `attention` arrived later anyway (SCR-0009), and it is the case that shows the reserve was
    /// worth having: adding it cost one enum case and one forward-only migration rather than a
    /// fork of this table. The literal list is kept — it is what makes an accidental addition
    /// visible here rather than only in the CHECK constraint.
    func testEveryDownstreamReasonIsWritableWithoutASchemaChange() throws {
        for reason in WorkingSetReason.allCases {
            try store.addWorkingSetReason(domainId: domain, fileId: "f-\(reason.rawValue)", reason: reason)
        }
        XCTAssertEqual(
            Set(WorkingSetReason.allCases.map(\.rawValue)),
            ["materialized", "pinned", "pending_upload", "conflict", "favorite", "recent", "attention"]
        )
        XCTAssertEqual(
            try store.workingSetPage(domainId: domain, after: nil, limit: 20).count,
            WorkingSetReason.allCases.count
        )
    }

    // MARK: - Clause 2 — root children are rows, so a shared drive change travels the journal

    func testSharedDrivesBecomeRootChildRowsAndVanishWhenAccessIsLost() async throws {
        client.sharedDrives = [DriveSharedDrive(id: "drive-a", name: "Team A")]
        _ = await makeLoop().tick()

        var children = try store.itemPage(
            domainId: domain,
            parentId: EnumerationContainer.rootSentinel,
            after: nil,
            limit: 20
        )
        XCTAssertEqual(children.map(\.fileId).sorted(), ["drive-a", "root"])
        XCTAssertEqual(children.first { $0.fileId == "drive-a" }?.name, "Team A")

        client.sharedDrives = []
        _ = await makeLoop().tick()
        children = try store.itemPage(
            domainId: domain,
            parentId: EnumerationContainer.rootSentinel,
            after: nil,
            limit: 20
        )
        XCTAssertEqual(children.map(\.fileId), ["root"], "My Drive always survives")
    }

    /// A quiet tick must not rewrite the root children: the reconciliation compares on what it can
    /// change, not on `Item` equality, which includes an `updated_at` the store rewrites.
    func testAQuietTickAppendsNoJournalEntries() async throws {
        client.sharedDrives = [DriveSharedDrive(id: "drive-a", name: "Team A")]
        _ = await makeLoop().tick()
        let afterFirst = try XCTUnwrap(try store.syncStatus(domainId: domain)).anchorGeneration

        _ = await makeLoop().tick()
        XCTAssertEqual(
            try XCTUnwrap(try store.syncStatus(domainId: domain)).anchorGeneration,
            afterFirst,
            "a tick that changed nothing must not advance the generation"
        )
    }

    private func repositoryFile(_ relativePath: String) -> URL {
        var url = URL(fileURLWithPath: #filePath)
        // .../apps/macos/Tests/AppCoreTests/Enumeration/DeltaLoopTests.swift -> repo root
        for _ in 0..<6 { url = url.deletingLastPathComponent() }
        return url.appendingPathComponent(relativePath)
    }
}
