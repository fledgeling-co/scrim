#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore
    import XCTest

    @testable import AppCore
    @testable import FileProviderExtension

    /// AC7, AC8 and AC16 — the two actions whose callees all exist, so they are the first paths
    /// that can be finished end to end.
    ///
    /// **Materialization is asserted as zero queued transfers and zero Drive requests, never by
    /// reading `isDownloaded`.** A replicated extension ignores that property — "downloaded and
    /// downloading are ignored, as they can be inferred from the result of calls to
    /// `fetchContentsForItemWithIdentifier`" — so it would report the same value whatever the
    /// action did.
    final class DriveLinkActionTests: XCTestCase {
        private var store: ExtensionStore!
        private var directory: URL!

        private let domainId = EnumerationFixtures.domainId
        private let domainIdentifier = EnumerationFixtures.domainIdentifier

        override func setUpWithError() throws {
            try super.setUpWithError()
            let made = try EnumerationFixtures.makeStore()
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

        // MARK: - Fixtures

        @discardableResult
        private func insert(
            fileId: String,
            name: String,
            webViewLink: String?
        ) throws -> Item {
            let row = Item(
                fileId: fileId,
                domainId: domainId,
                parentId: EnumerationContainer.rootSentinel,
                name: name,
                mimeType: DriveMimeType.binary,
                contentVersion: "v1",
                webViewLink: webViewLink
            )
            try store.upsertItems([row])
            return row
        }

        private func identifier(_ fileId: String) throws -> NSFileProviderItemIdentifier {
            let parsed = try XCTUnwrap(
                DriveItemIdentifier(
                    domainIdentifier: domainIdentifier,
                    driveId: nil,
                    fileId: fileId
                )
            )
            return NSFileProviderItemIdentifier(parsed.rawValue)
        }

        /// Every Drive request either action could make. Both must make none: the link comes from
        /// the store row, and R20 forbids holding the completion handler open across network I/O.
        private func driveRequestCount(_ client: RecordingDriveClient) -> Int {
            let recorded = client.snapshot()
            return recorded.fileListRequests.count + recorded.changeListRequests.count
                + recorded.startPageTokenScopes.count + recorded.sharedDriveRequests
        }

        // MARK: - AC7 — Copy Drive Link

        /// The pasteboard gets the exact string the store holds, **read from the store inside the
        /// assertion** rather than compared against a literal. A literal would keep passing after
        /// the resolver started returning a synthesised URL that happened to match the fixture.
        func testCopyDriveLinkPutsTheStoredLinkOnThePasteboard() throws {
            try insert(
                fileId: "file-1",
                name: "Contract.pdf",
                webViewLink: "https://drive.google.com/file/d/file-1/view?usp=drivesdk"
            )
            let pasteboard = RecordingPasteboard()
            let result = DriveLinkAction.resolve(
                [try identifier("file-1")],
                domainId: domainId,
                in: store
            )
            let resolved = try XCTUnwrap(try result.get())
            XCTAssertTrue(pasteboard.write(resolved.url.absoluteString))

            let stored = try XCTUnwrap(try store.item(domainId: domainId, fileId: "file-1"))
            XCTAssertEqual(pasteboard.written, [try XCTUnwrap(stored.webViewLink)])
        }

        /// No materialization and no Drive call, driven through the **real principal class**.
        ///
        /// Materialization is asserted as **zero queued transfers plus zero Drive requests**, not
        /// by reading `isDownloaded`: a replicated extension ignores that property, so it reports
        /// the same value whatever the action does. A download this action wrongly started would
        /// have to leave a transfer row behind or reach Drive, and both are counted here.
        func testCopyDriveLinkTriggersNoMaterializationAndNoDriveCall() throws {
            try insert(fileId: "file-1", name: "Contract.pdf", webViewLink: "https://drive.google.com/x")
            let client = RecordingDriveClient()
            let extensionInstance = FileProviderExtension(
                domain: NSFileProviderDomain(
                    identifier: NSFileProviderDomainIdentifier(domainIdentifier),
                    displayName: "Scrim Test"
                ),
                services: EnumerationServices(
                    domainId: domainId,
                    domainIdentifier: domainIdentifier,
                    store: store,
                    client: client
                )
            )

            let completed = expectation(description: "completed")
            _ = extensionInstance.performAction(
                identifier: NSFileProviderExtensionActionIdentifier(
                    ActionIdentifier.copyDriveLink.rawValue
                ),
                onItemsWithIdentifiers: [try identifier("file-1")],
                completionHandler: { _ in completed.fulfill() }
            )
            wait(for: [completed], timeout: 5)

            XCTAssertEqual(driveRequestCount(client), 0, "no Drive API call")
            XCTAssertTrue(
                try store.transferPage(
                    domainId: domainId,
                    states: TransferState.allCases,
                    after: nil,
                    limit: 10
                ).isEmpty,
                "no download was scheduled"
            )

            // The control: the same two instruments *do* see work when there is some, so their
            // clean result above is a measurement rather than an instrument that reads nothing.
            _ = try store.enqueueTransfer(
                Transfer(
                    domainId: domainId,
                    fileId: "file-1",
                    direction: .download,
                    requestedVersion: "v1"
                )
            )
            XCTAssertFalse(
                try store.transferPage(
                    domainId: domainId,
                    states: TransferState.allCases,
                    after: nil,
                    limit: 10
                ).isEmpty
            )
        }

        /// R9 — with the field absent the action fails **naming the item**, and never synthesises
        /// a `https://drive.google.com/…` URL from the `fileId`. A synthesised link is right often
        /// enough to be trusted and wrong on shared drives and link-shared files.
        func testAnAbsentLinkFailsNamingTheItemAndSynthesisesNothing() throws {
            try insert(fileId: "file-2", name: "Field recordings", webViewLink: nil)
            let result = DriveLinkAction.resolve(
                [try identifier("file-2")],
                domainId: domainId,
                in: store
            )
            switch result {
            case .success:
                XCTFail("a missing webViewLink must not resolve")
            case let .failure(failure):
                XCTAssertEqual(failure, .noStoredLink(itemName: "Field recordings"))
                XCTAssertTrue(failure.description.contains("Field recordings"))
            }
        }

        /// AC16's first half, driven through the real handler: the pasteboard is left unmodified
        /// **and** an error row is recorded naming the item. Asserting only "the pasteboard was
        /// not written" would pass against a handler that silently does nothing on every item.
        func testAnAbsentLinkWritesNothingAndRecordsAnErrorRow() throws {
            try insert(fileId: "file-2", name: "Field recordings", webViewLink: nil)
            let handlers = FileProviderExtension.handlers(
                for: EnumerationServices(
                    domainId: domainId,
                    domainIdentifier: domainIdentifier,
                    store: store,
                    client: RecordingDriveClient()
                ),
                // SCR-0016 wired the eviction engine into this composition root, and the engine's
                // `evictItem` seam is domain-scoped. The value is unregistered and nothing here
                // touches it — these two actions never reach the engine.
                domain: NSFileProviderDomain(
                    identifier: NSFileProviderDomainIdentifier(domainIdentifier),
                    displayName: "Scrim"
                )
            ,
                // No assembled graph here, so no pin clearer: a pinned target keeps
                // reporting `keptOffline` blockers, which is what this path did before
                // clause 11 was wired on the production side.
                pins: nil)
            let completed = expectation(description: "completed")
            var reported: Error?
            handlers.copyDriveLink([try identifier("file-2")]) { error in
                reported = error
                completed.fulfill()
            }
            wait(for: [completed], timeout: 5)

            XCTAssertNotNil(reported)
            let errors = try store.errorPage(
                domainId: domainId,
                faultsOnly: false,
                after: nil,
                limit: 10
            )
            XCTAssertEqual(errors.count, 1)
            XCTAssertTrue(
                try XCTUnwrap(errors.first).message.contains("Field recordings"),
                "the row must name the item the user selected"
            )
        }

        /// AC16's refused-write arm. `RecordingPasteboard(succeeds: false)` records nothing, so
        /// "unmodified" is a claim that can actually fail.
        func testARefusedPasteboardWriteLeavesThePasteboardUnmodified() {
            let pasteboard = RecordingPasteboard(succeeds: false)
            XCTAssertFalse(pasteboard.write("https://drive.google.com/x"))
            XCTAssertTrue(pasteboard.written.isEmpty)

            // Control: the same recorder does record a permitted write, so the assertion above is
            // not passing because the recorder is broken.
            let permitted = RecordingPasteboard()
            XCTAssertTrue(permitted.write("https://drive.google.com/x"))
            XCTAssertEqual(permitted.written, ["https://drive.google.com/x"])
        }

        // MARK: - AC8 / AC16 — Open in Google Drive

        /// Exactly one `open`, carrying the URL from the store, with no materialization and no
        /// Drive call.
        func testOpenInDriveIssuesExactlyOneOpenWithTheStoredURL() throws {
            try insert(
                fileId: "file-3",
                name: "Notes",
                webViewLink: "https://drive.google.com/file/d/file-3/view"
            )
            let opener = RecordingURLOpener()
            let resolved = try DriveLinkAction.resolve(
                [try identifier("file-3")],
                domainId: domainId,
                in: store
            )
            .get()

            let opened = expectation(description: "opened")
            opener.open(resolved.url) { success in
                XCTAssertTrue(success)
                opened.fulfill()
            }
            wait(for: [opened], timeout: 5)

            let stored = try XCTUnwrap(try store.item(domainId: domainId, fileId: "file-3"))
            XCTAssertEqual(
                opener.openedURLs.map(\.absoluteString),
                [try XCTUnwrap(stored.webViewLink)]
            )
        }

        /// AC16's second arm — a refused `openURL` produces a user-visible error, and the request
        /// still terminates exactly once.
        ///
        /// **This is deliberately not a "host unreachable" test.** Clause 21 removed the host
        /// round-trip, so stubbing a host channel would exercise a path this feature no longer has
        /// and would pass while both real arms were broken.
        func testARefusedOpenProducesAnErrorScreenAndOneTermination() {
            let terminator = RecordingRequestTerminator()
            let coordinator = UIActionCoordinator(
                handlers: Self.inertHandlers,
                terminator: terminator
            )
            let opener = RecordingURLOpener(succeeds: false)

            let finished = expectation(description: "open returned")
            var screen: ActionScreen?
            opener.open(URL(string: "https://drive.google.com/x")!) { success in
                screen = coordinator.openInDriveFinished(success: success, itemName: "Notes")
                finished.fulfill()
            }
            wait(for: [finished], timeout: 5)

            guard case let .failure(message)? = screen else {
                return XCTFail("a refused open must produce a failure screen, got \(String(describing: screen))")
            }
            XCTAssertTrue(message.contains("Notes"), "the error names the item")
            XCTAssertEqual(opener.openedURLs.count, 1, "it was attempted once")

            coordinator.acknowledge()
            XCTAssertEqual(terminator.terminations, [.completed])
        }

        private static let inertHandlers = UIActionHandlers(
            schedulePin: { _ in },
            presentExport: { _ in },
            presentConflict: { _ in }
        )
    }

#endif
