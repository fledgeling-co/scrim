#if canImport(FileProvider)
    import FileProvider
    import Foundation

    /// The fire-and-forget handlers, injected at the File Provider extension's composition root.
    ///
    /// **Closures rather than a protocol per callee**, because four of the seven actions delegate
    /// to features that do not exist yet — eviction (SCR-0016), export (SCR-0011), conflict
    /// resolution (SCR-0017), retry execution (SCR-0007). Declaring `EvictionRunning` here would
    /// be the first of two declarations of the same type when those land, which is a collision
    /// this project has already paid for once.
    ///
    /// Only the three the File Provider extension receives are here. The four UI-bearing ones are
    /// structurally unreachable from `performAction` because they are not in this struct — which
    /// is AC12's off-device half made a property of the types rather than of a test.
    public struct ActionHandlers: Sendable {
        public typealias Completion = @Sendable (Error?) -> Void
        public typealias Handler = @Sendable ([NSFileProviderItemIdentifier], @escaping Completion) -> Void

        /// Delegates to SCR-0016 and surfaces its partial-success result, never a boolean:
        /// eviction stops at the first non-evictable child and reports named blockers.
        public var freeUpSpace: Handler
        /// R13 — enqueues one `retryTransfer` command per failed item and completes. SCR-0007
        /// executes the rows; this action does not retry anything itself.
        public var retryFailed: Handler
        public var copyDriveLink: Handler

        public init(
            freeUpSpace: @escaping Handler,
            retryFailed: @escaping Handler,
            copyDriveLink: @escaping Handler
        ) {
            self.freeUpSpace = freeUpSpace
            self.retryFailed = retryFailed
            self.copyDriveLink = copyDriveLink
        }
    }

    /// Dispatch for `performAction(identifier:onItemsWithIdentifiers:completionHandler:)`.
    ///
    /// It lives in `AppCore` rather than in the extension's principal class so `swift test` can
    /// drive it: the principal class is compiled by the gate but the *decisions* — how many times
    /// the completion handler runs, and on which paths — are what AC5 is about.
    public enum CustomActionRouter {
        /// The error a fire-and-forget action reports for an identifier it cannot serve.
        ///
        /// Covers both "not ours" and "ours, but declared in the UI extension": from this
        /// process they are the same fact, and treating a UI identifier as routable would be the
        /// hand-off across processes that the framework does not have.
        public static func unhandled(_ rawIdentifier: String) -> NSError {
            NSError(
                domain: NSCocoaErrorDomain,
                code: NSFeatureUnsupportedError,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Scrim's Finder extension cannot perform “\(rawIdentifier)”."
                ]
            )
        }

        public static let cancelled = NSError(
            domain: NSCocoaErrorDomain,
            code: NSUserCancelledError,
            userInfo: [NSLocalizedDescriptionKey: "Scrim stopped the action."]
        )

        /// Returns the `NSProgress` the header requires, with its cancellation wired.
        ///
        /// **Cancellation is not optional bookkeeping.** The header: "If the NSProgress returned
        /// by this method is cancelled, the extension should call the completion handler with
        /// (NSUserCancelledError) in the NSProgress cancellation handler." An action that returns
        /// a progress nobody completes satisfies a completion count of one on every other path
        /// while hanging Finder on this one, which is why AC5 has a fifth case.
        ///
        /// The completion runs **exactly once** across both routes — the handler's own callback
        /// and the cancellation handler race, and the latch is what decides between them rather
        /// than ordering luck.
        @discardableResult
        public static func perform(
            identifier: String,
            onItemsWithIdentifiers itemIdentifiers: [NSFileProviderItemIdentifier],
            handlers: ActionHandlers,
            completionHandler: @escaping @Sendable (Error?) -> Void
        ) -> Progress {
            let progress = Progress(totalUnitCount: 1)
            let latch = CompletionLatch(progress: progress, completionHandler: completionHandler)
            progress.cancellationHandler = { latch.finish(cancelled) }

            guard let action = ActionIdentifier(rawValue: identifier),
                action.receiver == .fileProviderExtension
            else {
                latch.finish(unhandled(identifier))
                return progress
            }

            // An empty selection completes successfully and does nothing. There is nothing to
            // report as an error — the user asked for an action over no items — and reporting one
            // would draw a Finder alert for a no-op.
            guard !itemIdentifiers.isEmpty else {
                latch.finish(nil)
                return progress
            }

            // Exhaustive over every identifier, including the four this process never receives:
            // adding an action to `ActionIdentifier` without deciding its route is a compile
            // error here rather than a menu item that silently does nothing.
            switch action {
            case .freeUpSpace:
                handlers.freeUpSpace(itemIdentifiers) { latch.finish($0) }
            case .retryFailed:
                handlers.retryFailed(itemIdentifiers) { latch.finish($0) }
            case .copyDriveLink:
                handlers.copyDriveLink(itemIdentifiers) { latch.finish($0) }
            case .keepOffline, .openInDrive, .exportCopy, .resolveConflict:
                latch.finish(unhandled(identifier))
            }
            return progress
        }
    }

    /// Calls the completion handler at most once and finishes the progress with it.
    ///
    /// **The progress reference is weak, and that is not a nicety.** The progress owns its
    /// cancellation handler, that closure owns this latch, and a strong reference back would close
    /// the loop — leaking one `Progress`, one closure and one completion handler per invoked
    /// action, in a process that services every right-click. The handler's own callback keeps the
    /// latch alive for as long as the work does, which is the lifetime that actually matters.
    private final class CompletionLatch: @unchecked Sendable {
        private let lock = NSLock()
        private var isFinished = false
        private weak var progress: Progress?
        private let completionHandler: @Sendable (Error?) -> Void

        init(progress: Progress, completionHandler: @escaping @Sendable (Error?) -> Void) {
            self.progress = progress
            self.completionHandler = completionHandler
        }

        func finish(_ error: Error?) {
            lock.lock()
            if isFinished {
                lock.unlock()
                return
            }
            isFinished = true
            let progress = self.progress
            lock.unlock()
            // A cancelled progress refuses further completed units, so this is advisory and its
            // failure is not a reason to withhold the completion handler.
            if let progress, !progress.isCancelled { progress.completedUnitCount = 1 }
            completionHandler(error)
        }
    }
#endif
