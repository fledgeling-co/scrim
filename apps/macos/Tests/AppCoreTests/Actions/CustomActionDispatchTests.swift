#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore
    import XCTest

    @testable import AppCore
    @testable import FileProviderExtension

    /// AC5 and AC12's off-device halves — driven through the **real principal class**, not through
    /// the router alone, because "the dispatch is correct" and "the dispatch is wired" are
    /// different claims and only the second one is at risk.
    final class CustomActionDispatchTests: XCTestCase {
        // MARK: - Spies

        /// Counts invocations per action and answers with whatever the test wants.
        private final class HandlerSpy: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var calls: [ActionIdentifier: Int] = [:]
            /// Set to hold a handler open — the shape of a network call that never returns.
            var neverCompletes = false
            var error: Error?

            func handler(for identifier: ActionIdentifier) -> ActionHandlers.Handler {
                { [self] _, completion in
                    lock.lock()
                    calls[identifier, default: 0] += 1
                    let hold = neverCompletes
                    let error = self.error
                    lock.unlock()
                    guard !hold else { return }
                    completion(error)
                }
            }

            var handlers: ActionHandlers {
                ActionHandlers(
                    freeUpSpace: handler(for: .freeUpSpace),
                    retryFailed: handler(for: .retryFailed),
                    copyDriveLink: handler(for: .copyDriveLink)
                )
            }

            func count(_ identifier: ActionIdentifier) -> Int {
                lock.lock()
                defer { lock.unlock() }
                return calls[identifier] ?? 0
            }

            var total: Int {
                lock.lock()
                defer { lock.unlock() }
                return calls.values.reduce(0, +)
            }
        }

        /// Counts completion-handler calls. The whole of AC5 is a count, so the counter is the
        /// instrument and it records every call rather than only the first.
        private final class CompletionSpy: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var errors: [Error?] = []
            /// Fired after each recorded call, for the paths that complete asynchronously.
            var onCall: (@Sendable () -> Void)?

            var callback: (Error?) -> Void {
                { [self] error in
                    lock.lock()
                    errors.append(error)
                    let notify = onCall
                    lock.unlock()
                    notify?()
                }
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return errors.count
            }

            var first: Error? {
                lock.lock()
                defer { lock.unlock() }
                return errors.first ?? nil
            }
        }

        private var domain: NSFileProviderDomain {
            NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(EnumerationFixtures.domainIdentifier),
                displayName: "Scrim Test"
            )
        }

        private func makeExtension(_ spy: HandlerSpy) -> FileProviderExtension {
            FileProviderExtension(domain: domain, services: nil, actionHandlers: spy.handlers)
        }

        private func identifiers(_ fileIds: [String]) -> [NSFileProviderItemIdentifier] {
            fileIds.compactMap {
                DriveItemIdentifier(
                    domainIdentifier: EnumerationFixtures.domainIdentifier,
                    driveId: nil,
                    fileId: $0
                )
                .map { NSFileProviderItemIdentifier($0.rawValue) }
            }
        }

        // MARK: - AC5

        func testSuccessCallsTheCompletionHandlerExactlyOnce() {
            let spy = HandlerSpy()
            let completion = CompletionSpy()
            _ = makeExtension(spy).performAction(
                identifier: NSFileProviderExtensionActionIdentifier(
                    ActionIdentifier.freeUpSpace.rawValue
                ),
                onItemsWithIdentifiers: identifiers(["file-1"]),
                completionHandler: completion.callback
            )
            XCTAssertEqual(completion.count, 1)
            XCTAssertNil(completion.first)
            XCTAssertEqual(spy.count(.freeUpSpace), 1)
        }

        func testADriveErrorCallsTheCompletionHandlerExactlyOnce() {
            let spy = HandlerSpy()
            spy.error = DriveFailure.transient(status: 503, detail: "Drive is unavailable")
            let completion = CompletionSpy()
            _ = makeExtension(spy).performAction(
                identifier: NSFileProviderExtensionActionIdentifier(
                    ActionIdentifier.copyDriveLink.rawValue
                ),
                onItemsWithIdentifiers: identifiers(["file-1"]),
                completionHandler: completion.callback
            )
            XCTAssertEqual(completion.count, 1)
            XCTAssertNotNil(completion.first)
        }

        func testAnUnknownIdentifierCallsTheCompletionHandlerExactlyOnceWithAnError() {
            let spy = HandlerSpy()
            let completion = CompletionSpy()
            _ = makeExtension(spy).performAction(
                identifier: NSFileProviderExtensionActionIdentifier("com.example.notOurs"),
                onItemsWithIdentifiers: identifiers(["file-1"]),
                completionHandler: completion.callback
            )
            XCTAssertEqual(completion.count, 1)
            XCTAssertNotNil(completion.first)
            XCTAssertEqual(spy.total, 0, "no handler runs for an identifier we do not serve")
        }

        /// An empty selection completes successfully and does nothing. Reporting an error would
        /// draw a Finder alert for a no-op.
        func testAnEmptyIdentifierSetCallsTheCompletionHandlerExactlyOnce() {
            let spy = HandlerSpy()
            let completion = CompletionSpy()
            _ = makeExtension(spy).performAction(
                identifier: NSFileProviderExtensionActionIdentifier(
                    ActionIdentifier.retryFailed.rawValue
                ),
                onItemsWithIdentifiers: [],
                completionHandler: completion.callback
            )
            XCTAssertEqual(completion.count, 1)
            XCTAssertNil(completion.first)
            XCTAssertEqual(spy.total, 0)
        }

        /// AC5's fifth case. The header: "If the NSProgress returned by this method is cancelled,
        /// the extension should call the completion handler with (NSUserCancelledError)".
        ///
        /// Without this case an action that returns a progress nobody completes passes the other
        /// four while hanging Finder on the one path a user reaches by pressing Escape.
        ///
        /// `Progress.cancellationHandler` is dispatched **asynchronously** — `cancel()` returns
        /// before it runs — so this waits rather than asserting inline. A version of this test
        /// that asserted immediately after `cancel()` would fail against correct code, which is
        /// how the wrong lesson gets learned.
        func testACancelledProgressCompletesOnceWithUserCancelled() {
            let spy = HandlerSpy()
            spy.neverCompletes = true  // the work is still in flight when the user cancels
            let completion = CompletionSpy()
            let completed = expectation(description: "completion handler called")
            completion.onCall = { completed.fulfill() }

            let progress = makeExtension(spy).performAction(
                identifier: NSFileProviderExtensionActionIdentifier(
                    ActionIdentifier.freeUpSpace.rawValue
                ),
                onItemsWithIdentifiers: identifiers(["file-1"]),
                completionHandler: completion.callback
            )
            XCTAssertEqual(completion.count, 0, "nothing has completed yet")

            progress.cancel()
            wait(for: [completed], timeout: 5)

            XCTAssertEqual(completion.count, 1)
            XCTAssertEqual((completion.first as NSError?)?.code, NSUserCancelledError)
            XCTAssertEqual((completion.first as NSError?)?.domain, NSCocoaErrorDomain)
        }

        /// Cancelling after the handler already answered must not produce a second call. The two
        /// routes race, and a latch is what decides between them rather than ordering luck.
        func testCancellingAfterCompletionDoesNotCompleteTwice() {
            let spy = HandlerSpy()
            let completion = CompletionSpy()
            let progress = makeExtension(spy).performAction(
                identifier: NSFileProviderExtensionActionIdentifier(
                    ActionIdentifier.freeUpSpace.rawValue
                ),
                onItemsWithIdentifiers: identifiers(["file-1"]),
                completionHandler: completion.callback
            )
            XCTAssertEqual(completion.count, 1)
            progress.cancel()
            // Give the (asynchronous) cancellation handler every chance to run before counting.
            let settled = expectation(description: "cancellation handler had a turn")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { settled.fulfill() }
            wait(for: [settled], timeout: 5)
            XCTAssertEqual(completion.count, 1)
        }

        /// R20 — the completion handler returns before any injected work finishes. Asserted
        /// against a handler that never completes: a test that merely counts completions cannot
        /// see a handler held open across a `files.get`, because it would be counting zero and
        /// waiting.
        func testPerformActionReturnsWithoutWaitingForItsHandler() {
            let spy = HandlerSpy()
            spy.neverCompletes = true
            let completion = CompletionSpy()
            let started = Date()
            let progress = makeExtension(spy).performAction(
                identifier: NSFileProviderExtensionActionIdentifier(
                    ActionIdentifier.retryFailed.rawValue
                ),
                onItemsWithIdentifiers: identifiers(["file-1"]),
                completionHandler: completion.callback
            )
            XCTAssertLessThan(
                Date().timeIntervalSince(started),
                1.0,
                "performAction blocked on work that never returns"
            )
            XCTAssertEqual(spy.count(.retryFailed), 1, "the handler was entered")
            XCTAssertEqual(completion.count, 0, "and the call returned without its answer")
            progress.cancel()
        }

        // MARK: - AC12

        /// The four UI-bearing identifiers are never entered in this process. They are not in
        /// `ActionHandlers` at all, so this asserts the structural claim rather than a
        /// well-behaved switch: every one reports an error and no fire-and-forget handler runs.
        func testTheFileProviderExtensionNeverPerformsAUIBearingAction() {
            for identifier in ActionIdentifier.allCases
            where identifier.receiver == .fileProviderUIExtension {
                let spy = HandlerSpy()
                let completion = CompletionSpy()
                _ = makeExtension(spy).performAction(
                    identifier: NSFileProviderExtensionActionIdentifier(identifier.rawValue),
                    onItemsWithIdentifiers: identifiers(["file-1"]),
                    completionHandler: completion.callback
                )
                XCTAssertEqual(completion.count, 1, identifier.rawValue)
                XCTAssertNotNil(completion.first, identifier.rawValue)
                XCTAssertEqual(spy.total, 0, "\(identifier.rawValue) reached a handler in this process")
            }
        }

        /// And the control: the same spy *does* see the three it is supposed to. Otherwise the
        /// assertion above would pass against handlers that are never called for anything.
        func testTheSameSpySeesEveryFireAndForgetAction() {
            for identifier in ActionIdentifier.allCases
            where identifier.receiver == .fileProviderExtension {
                let spy = HandlerSpy()
                let completion = CompletionSpy()
                _ = makeExtension(spy).performAction(
                    identifier: NSFileProviderExtensionActionIdentifier(identifier.rawValue),
                    onItemsWithIdentifiers: identifiers(["file-1"]),
                    completionHandler: completion.callback
                )
                XCTAssertEqual(spy.count(identifier), 1, identifier.rawValue)
                XCTAssertEqual(completion.count, 1, identifier.rawValue)
            }
        }

        /// The principal class conforms to the protocol that makes any of this reachable. Without
        /// the conformance the plist declarations are correct and nothing is ever invoked.
        func testThePrincipalClassAdoptsTheCustomActionProtocol() {
            let instance = FileProviderExtension(domain: domain)
            XCTAssertTrue(instance is NSFileProviderCustomAction)
        }
    }
#endif
