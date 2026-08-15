#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore
    import XCTest

    @testable import AppCore
    @testable import FileProviderExtension

    /// R13 — Retry Failed Items enqueues one `retryTransfer` command per selected item and
    /// completes.
    ///
    /// **SCR-0007 executes those rows; SCR-0018 is not on this path.** An earlier draft said this
    /// action "delegates to SCR-0018", which named no callee that exists: SCR-0018's own
    /// out-of-scope list hands retry machinery to SCR-0007, and nothing in it accepts a Finder
    /// identifier set. AC5 would still have counted one completion, so the gap was invisible to
    /// the criterion — which is why this suite asserts the **rows**, not the completion.
    final class RetryActionTests: XCTestCase {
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

        private var handlers: ActionHandlers {
            FileProviderExtension.handlers(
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
        }

        func testRetryEnqueuesOneCommandPerSelectedItemAndCompletes() throws {
            let completed = expectation(description: "completed")
            var reported: Error?
            handlers.retryFailed([try identifier("a"), try identifier("b")]) { error in
                reported = error
                completed.fulfill()
            }
            wait(for: [completed], timeout: 5)
            XCTAssertNil(reported)

            let pending = try store.commandPage(
                domainId: domainId,
                states: [.pending],
                after: nil,
                limit: 10
            )
            XCTAssertEqual(pending.map(\.name), [.retryTransfer, .retryTransfer])
            XCTAssertEqual(
                pending.map(\.payload).sorted(),
                [#"{"fileId":"a"}"#, #"{"fileId":"b"}"#]
            )
        }

        /// The row it writes is the one SCR-0007 already reads — the same host-legal
        /// `retryTransfer` name SCR-0008 clause 11 uses. A second name here would be a second
        /// retry path with no executor.
        func testTheCommandNameIsTheOneTheExecutorReads() {
            XCTAssertTrue(CommandName.allCases.contains(.retryTransfer))
        }

        /// An identifier this product did not mint is skipped rather than enqueued, and the
        /// action still completes — R18's "its handler tolerates items in the selection that do
        /// not satisfy the rule", applied to a malformed one.
        func testAnUnparseableIdentifierIsSkippedRatherThanEnqueued() throws {
            let completed = expectation(description: "completed")
            handlers.retryFailed(
                [NSFileProviderItemIdentifier("not-a-scrim-identifier"), try identifier("a")]
            ) { _ in completed.fulfill() }
            wait(for: [completed], timeout: 5)

            let pending = try store.commandPage(
                domainId: domainId,
                states: [.pending],
                after: nil,
                limit: 10
            )
            XCTAssertEqual(pending.count, 1)
            XCTAssertEqual(pending.first?.payload, #"{"fileId":"a"}"#)
        }

        /// The payload is JSON whatever the `fileId` contains. Drive ids are opaque, and a
        /// hand-built JSON string that does not escape is a corrupt row the executor cannot read.
        func testThePayloadStaysValidJSONForAnAwkwardFileId() throws {
            let awkward = #"quote"and\backslash"#
            let completed = expectation(description: "completed")
            handlers.retryFailed(
                [
                    NSFileProviderItemIdentifier(
                        try XCTUnwrap(
                            DriveItemIdentifier(
                                domainIdentifier: domainIdentifier,
                                driveId: nil,
                                fileId: awkward
                            )
                        ).rawValue
                    )
                ]
            ) { _ in completed.fulfill() }
            wait(for: [completed], timeout: 5)

            let payload = try XCTUnwrap(
                try store.commandPage(
                    domainId: domainId,
                    states: [.pending],
                    after: nil,
                    limit: 10
                ).first?.payload
            )
            let decoded = try JSONSerialization.jsonObject(
                with: Data(payload.utf8)
            ) as? [String: String]
            XCTAssertEqual(decoded?["fileId"], awkward)
        }

        /// Without an account there is nothing to act on, and every action says so rather than
        /// reporting a success it did not achieve.
        func testWithNoAccountEveryActionReportsNotAuthenticated() {
            let instance = FileProviderExtension(
                domain: NSFileProviderDomain(
                    identifier: NSFileProviderDomainIdentifier(domainIdentifier),
                    displayName: "Scrim Test"
                )
            )
            for identifier in ActionIdentifier.allCases
            where identifier.receiver == .fileProviderExtension {
                let completed = expectation(description: identifier.rawValue)
                var reported: Error?
                _ = instance.performAction(
                    identifier: NSFileProviderExtensionActionIdentifier(identifier.rawValue),
                    onItemsWithIdentifiers: [NSFileProviderItemIdentifier("gdrive:d:myDrive:a")],
                    completionHandler: { error in
                        reported = error
                        completed.fulfill()
                    }
                )
                wait(for: [completed], timeout: 5)
                XCTAssertEqual(
                    (reported as NSError?)?.code,
                    NSFileProviderError.notAuthenticated.rawValue,
                    identifier.rawValue
                )
            }
        }
    }
#endif
