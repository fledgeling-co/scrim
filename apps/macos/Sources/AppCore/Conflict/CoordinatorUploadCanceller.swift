#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// The live `Progress` for each item a callback is currently driving.
    ///
    /// SCR-0017 clause 4 needs to cancel an upload that is *still running* when a remote change is
    /// observed, and SCR-0007 clause 22's mechanism for that is `Progress.cancel()` — which cancels
    /// the underlying `URLSessionTask` and leaves nothing behind but an abandoned resumable session
    /// that expires on its own. Without a handle on the object there is nothing to call it on, so
    /// clause 4 would be a comment rather than a mechanism.
    ///
    /// Entries are removed when the callback completes, so this holds at most one object per
    /// in-flight callback.
    final class LiveProgressRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: Progress] = [:]

        func register(_ progress: Progress, for itemIdentifier: String) {
            lock.lock()
            defer { lock.unlock() }
            entries[itemIdentifier] = progress
        }

        func deregister(_ itemIdentifier: String) {
            lock.lock()
            defer { lock.unlock() }
            entries.removeValue(forKey: itemIdentifier)
        }

        func progress(for itemIdentifier: String) -> Progress? {
            lock.lock()
            defer { lock.unlock() }
            return entries[itemIdentifier]
        }
    }

    /// SCR-0017 clause 4's canceller, over SCR-0007's own mechanism.
    ///
    /// **Order is the assertion.** AC13 requires the `Progress` cancel and the terminal queue row
    /// to be observable *before* the first conflict-copy request, and asserting the two
    /// independently would pass for an implementation that cancels afterwards. Both happen inside
    /// this one call, and the sequencer calls it before it uploads.
    public struct CoordinatorUploadCanceller: InFlightUploadCancelling, @unchecked Sendable {
        private let coordinator: LocalChangeCoordinator

        public init(coordinator: LocalChangeCoordinator) {
            self.coordinator = coordinator
        }

        public func hasInFlightUpload(itemIdentifier: String) -> Bool {
            ((try? coordinator.transferJournal.nonTerminalRow(itemIdentifier: itemIdentifier))
                ?? nil) != nil
        }

        public func cancelInFlightUpload(itemIdentifier: String) -> Bool {
            let progress = coordinator.progressRegistry.progress(for: itemIdentifier)
            // The `Progress` first: cancelling it stops the transport, and its cancellation handler
            // is what completes that callback exactly once. Marking the row terminal first would
            // leave a live `URLSessionTask` writing to a file the row says is finished.
            progress?.cancel()
            let hadRow =
                ((try? coordinator.transferJournal.nonTerminalRow(itemIdentifier: itemIdentifier))
                    ?? nil) != nil
            coordinator.markCancelled(itemIdentifier: itemIdentifier)
            return hadRow || progress != nil
        }
    }
#endif
