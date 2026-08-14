#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// Clause 0's seam — the whole of `fetchContents`, in the SPM library.
    ///
    /// `ScrimFileProviderExtension` is a thin adapter over this: an app extension cannot be hosted
    /// under `swift test` and `temporaryDirectoryURL()` needs a registered domain, so without the
    /// seam almost every criterion in this spec would be assertable only by hand on a device.
    ///
    /// Three properties are load-bearing and each has a test that fails when it stops holding:
    ///
    /// 1. **The returned `Progress` is non-nullable and returned before the transfer completes.**
    ///    Finder replaces the cloud glyph with a pie because the completion handler has not been
    ///    called; whether that pie *fills* is decided by this object advancing that progress.
    /// 2. **Nothing is held in memory.** A `URLSessionDownloadTask` writing to disk, no
    ///    `URLSessionDataTask`, no `Data(contentsOf:)`, no accumulating buffer.
    /// 3. **Error classification is pure.** `noSuchItem` makes the system delete the local copy,
    ///    so the mapping lives in `FetchErrorClassifier` as a table rather than as `if` statements
    ///    here.
    public final class ContentFetcher: @unchecked Sendable {
        public typealias AccessTokenProvider = @Sendable (_ forcingRefresh: Bool) async throws ->
            String
        /// Clause 3 — throwing is a real outcome, not a configuration error: on a device this is
        /// `NSFileProviderManager.temporaryDirectoryURL()`, which throws when the domain is not
        /// resolvable.
        public typealias StagingDirectoryResolver = @Sendable () throws -> URL

        /// Clause 14. The system already retries the transient class itself and expects a prompt
        /// completion after `cancel`, so the `claude-local.md` §5.3 ladder's 32–64 s
        /// `maximum_backoff` is explicitly not adopted here.
        public struct Tuning: Sendable {
            public var maximumRetries: Int
            public var retryBudget: TimeInterval
            public var retryDelays: [TimeInterval]

            public init(
                maximumRetries: Int = 2,
                retryBudget: TimeInterval = 10,
                retryDelays: [TimeInterval] = [0.5, 1.5]
            ) {
                self.maximumRetries = maximumRetries
                self.retryBudget = retryBudget
                self.retryDelays = retryDelays
            }
        }

        private let domainId: String
        private let domainIdentifier: String
        private let store: StoreReading
        private let transport: ContentDownloading
        private let accessToken: AccessTokenProvider
        private let stagingDirectory: StagingDirectoryResolver
        private let workspaceProvider: WorkspaceContentProviding
        private let recoveryNotifier: FetchRecoveryNotifying
        private let log: FetchLog
        private let baseURL: URL
        private let tuning: Tuning
        private let clock: DateProviding
        private let sleeper: Sleeping

        private let counterLock = NSLock()
        private var interactiveCount = 0

        public init(
            domainId: String,
            domainIdentifier: String,
            store: StoreReading,
            transport: ContentDownloading,
            accessToken: @escaping AccessTokenProvider,
            stagingDirectory: @escaping StagingDirectoryResolver,
            workspaceProvider: WorkspaceContentProviding = UnavailableWorkspaceContentProvider(),
            recoveryNotifier: FetchRecoveryNotifying = InMemoryFetchRecoveryNotifier(),
            log: FetchLog,
            baseURL: URL = DriveClient.defaultBaseURL,
            tuning: Tuning = Tuning(),
            clock: DateProviding = SystemClock(),
            sleeper: Sleeping = TaskSleeper()
        ) {
            self.domainId = domainId
            self.domainIdentifier = domainIdentifier
            self.store = store
            self.transport = transport
            self.accessToken = accessToken
            self.stagingDirectory = stagingDirectory
            self.workspaceProvider = workspaceProvider
            self.recoveryNotifier = recoveryNotifier
            self.log = log
            self.baseURL = baseURL
            self.tuning = tuning
            self.clock = clock
            self.sleeper = sleeper
        }

        /// The count SCR-0012's thumbnail scheduler reads — how many **interactive** fetches are
        /// in flight right now.
        ///
        /// `isSystemRequest` is documented as valid on exactly `fetchContents`
        /// (`NSFileProviderRequest.h` L19–38) and does not exist on the thumbnail method at all,
        /// so this adapter is the only place the distinction is observable. The channel carries a
        /// scalar and never a capability: nothing SCR-0012 holds can start, resume or read a
        /// content fetch through it. Its `InteractiveFetchCounting` protocol conforms to this
        /// property; that protocol is SCR-0012's file, not this one's.
        public var interactiveFetchesInFlight: Int {
            counterLock.withLock { interactiveCount }
        }

        // MARK: - The entry point

        /// Returns synchronously, always with a `Progress` — clause 1. A caller that idles at 0 is
        /// a progress nobody advanced, never a progress nobody returned.
        @discardableResult
        public func fetch(
            itemIdentifier: NSFileProviderItemIdentifier,
            requestedVersion: NSFileProviderItemVersion?,
            isSystemRequest: Bool,
            completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
        ) -> Progress {
            if !isSystemRequest { counterLock.withLock { interactiveCount += 1 } }
            let counted = !isSystemRequest
            let finish: @Sendable () -> Void = { [weak self] in
                guard counted, let self else { return }
                self.counterLock.withLock { self.interactiveCount = max(0, self.interactiveCount - 1) }
            }

            let identifier = itemIdentifier.rawValue
            let completion = FetchCompletion(handler: completionHandler, onFinish: finish)

            // 1 — the identifier, then the record. Neither being resolvable is deliberately
            // *transient*: SCR-0005's delta removes an item from the domain before a fetch is
            // issued, so a missing row means the delta has not caught up, and answering
            // `noSuchItem` on that race would delete a local copy of a file that still exists.
            guard
                let parsed = DriveItemIdentifier(rawValue: identifier),
                parsed.domainIdentifier == domainIdentifier
            else {
                return finished(
                    completion: completion,
                    fileId: identifier,
                    condition: .unknownItem(identifier: identifier)
                )
            }
            guard let row = try? store.item(domainId: domainId, fileId: parsed.fileId) else {
                return finished(
                    completion: completion,
                    fileId: parsed.fileId,
                    condition: .unknownItem(identifier: identifier)
                )
            }

            // 2 — clause 3. A throwing staging directory fails the fetch with the thrown error and
            // never falls back to another directory.
            let directory: URL
            do {
                directory = try stagingDirectory()
            } catch {
                return finished(
                    completion: completion,
                    fileId: parsed.fileId,
                    condition: .stagingDirectoryUnavailable(error as NSError)
                )
            }

            // 3 — clause 15. Workspace-native items leave before a byte is requested.
            if row.isWorkspaceDoc || row.mimeType.hasPrefix(DriveMimeType.workspacePrefix) {
                return workspaceProvider.fetchWorkspaceContents(
                    WorkspaceContentRequest(
                        itemIdentifier: itemIdentifier,
                        domainIdentifier: domainIdentifier,
                        row: row,
                        stagingDirectory: directory,
                        requestedVersion: requestedVersion
                    ),
                    completionHandler: { [weak self] url, item, error in
                        self?.recordOutcome(
                            fileId: row.fileId,
                            identifier: identifier,
                            bytes: 0,
                            error: error
                        )
                        completion.complete(url: url, item: item, error: error)
                    }
                )
            }

            // 4 — clause 8's version gate, at the seam, because the system passes
            // `requestedVersion == nil` on a device (L334) and this row would otherwise be
            // unreachable in any test.
            if let requestedVersion {
                let stored = Data(hex: row.contentVersion) ?? Data(row.contentVersion.utf8)
                if requestedVersion.contentVersion != stored {
                    return finished(
                        completion: completion,
                        fileId: row.fileId,
                        condition: .versionMismatch(
                            requested: requestedVersion.contentVersion.hexString,
                            stored: row.contentVersion
                        )
                    )
                }
            }

            // 5 — staging, and the lock clause 12's sweep reads.
            let staged: StagedFile
            do {
                staged = try StagingLocation.create(in: directory, fileId: row.fileId)
            } catch {
                return finished(
                    completion: completion,
                    fileId: row.fileId,
                    condition: .stagingDirectoryUnavailable(error as NSError)
                )
            }

            let controller = FetchProgressController(total: row.remoteSize)
            let invocation = Invocation(
                identifier: identifier,
                row: row,
                staged: staged,
                controller: controller,
                completion: completion
            )
            controller.progress.cancellationHandler = { [weak self] in
                self?.cancel(invocation)
            }

            // Captured strongly on purpose: an in-flight transfer must not stop because the
            // caller let go of the fetcher. The capture ends when the invocation does.
            Task.detached { [self] in
                await run(invocation)
            }
            return controller.progress
        }

        // MARK: - The transfer

        private func run(_ invocation: Invocation) async {
            guard !invocation.isCancelled else { return }
            var refreshAttempted = false
            var transientAttempts = 0
            let started = clock.now()

            while true {
                if invocation.isCancelled { return }

                let token: String
                do {
                    token = try await accessToken(refreshAttempted)
                } catch {
                    finish(invocation, condition: tokenCondition(for: error))
                    return
                }

                let outcome = await download(invocation, token: token)
                if invocation.isCancelled { return }

                switch outcome {
                case .success(let result) where result.isSuccess:
                    complete(invocation)
                    return

                case let .success(result) where result.status == 401 && !refreshAttempted:
                    // Clause 9's 401 row reads "after a refresh attempt fails", so the first 401
                    // buys exactly one forced refresh rather than reporting straight away.
                    refreshAttempted = true
                    continue

                case let .success(result):
                    let condition = FetchCondition.http(
                        status: result.status,
                        body: result.errorBodyPrefix
                    )
                    if FetchErrorClassifier.classify(condition).kind == .transient,
                        await waitForRetry(&transientAttempts, since: started)
                    {
                        continue
                    }
                    finish(invocation, condition: condition)
                    return

                case let .failure(error):
                    let condition = FetchCondition.transport(error as NSError)
                    let kind = FetchErrorClassifier.classify(condition).kind
                    if kind == .cancelled {
                        // The system cancelled the task; the cancellation handler owns the
                        // completion, and calling it here would be the second call.
                        cancel(invocation)
                        return
                    }
                    if kind == .transient, await waitForRetry(&transientAttempts, since: started) {
                        continue
                    }
                    finish(invocation, condition: condition)
                    return
                }
            }
        }

        /// Bridges the transport's callbacks into one awaited value, and parks the handle where
        /// the cancellation handler can reach it.
        private func download(
            _ invocation: Invocation,
            token: String
        ) async -> Result<ContentDownloadResult, Error> {
            let request = ContentDownloadRequest(
                url: mediaURL(for: invocation.row),
                headers: headers(token: token, row: invocation.row)
            )
            return await withCheckedContinuation { continuation in
                let resumed = OnceFlag()
                let observer = ContentDownloadObserver(
                    didReceiveResponse: { [weak invocation] _, expected in
                        invocation?.controller.adoptExpectedLength(expected)
                    },
                    didWriteBytes: { [weak invocation] written in
                        invocation?.controller.advance(toBytesWritten: written)
                    },
                    didFinish: { result in
                        guard resumed.claim() else { return }
                        continuation.resume(returning: result)
                    }
                )
                let handle = transport.startDownload(
                    request,
                    to: invocation.staged.url,
                    observer: observer
                )
                invocation.adopt(handle: handle)
            }
        }

        /// Clause 14 — at most `maximumRetries`, inside a total budget, and the budget is checked
        /// *before* sleeping so a retry that would land outside it is not taken at all.
        private func waitForRetry(_ attempts: inout Int, since started: Date) async -> Bool {
            guard attempts < tuning.maximumRetries else { return false }
            let delay = tuning.retryDelays.indices.contains(attempts)
                ? tuning.retryDelays[attempts]
                : (tuning.retryDelays.last ?? 0)
            let elapsed = clock.now().timeIntervalSince(started)
            guard elapsed + delay < tuning.retryBudget else { return false }
            attempts += 1
            try? await sleeper.sleep(delay)
            return true
        }

        // MARK: - Endings

        private func complete(_ invocation: Invocation) {
            do {
                try invocation.staged.relock()
            } catch {
                finish(invocation, condition: .stagingDirectoryUnavailable(error as NSError))
                return
            }
            let staged = invocation.staged.byteLength
            // Clause 16 — the only in-band consistency gate. No content hash: verifying costs a
            // second full pass over a multi-gigabyte file for an integrity property TLS already
            // provides (Assumption 3).
            if let expected = invocation.row.remoteSize, expected != staged {
                finish(
                    invocation,
                    condition: .lengthMismatch(expected: expected, actual: staged)
                )
                return
            }
            invocation.controller.adoptExpectedLength(staged)
            invocation.controller.advance(toBytesWritten: staged)
            let item = EnumeratedItem(
                row: invocation.row,
                domainIdentifier: domainIdentifier,
                documentSizeOverride: staged
            )
            log.record(
                FetchLogRecord(
                    fileId: invocation.row.fileId,
                    byteCount: staged,
                    classification: nil
                )
            )
            invocation.completion.complete(url: invocation.staged.url, item: item, error: nil)
            // Clause 12 — held until the completion handler returns, and not a moment longer.
            // Clause 11 — the file itself is left exactly as it is; the system clones and unlinks
            // it (L347–350).
            invocation.staged.releaseLock()
        }

        private func finish(_ invocation: Invocation, condition: FetchCondition) {
            let classification = FetchErrorClassifier.classify(condition)
            // Clause 11 — every non-success path deletes its own staging file *before* the
            // completion handler is called.
            invocation.staged.discard()
            emit(
                fileId: invocation.row.fileId,
                identifier: invocation.identifier,
                bytes: 0,
                classification: classification.kind
            )
            invocation.completion.complete(url: nil, item: nil, error: classification.error)
        }

        /// Clause 6 — cancellation cancels the task, removes the partial file, and completes with
        /// `NSUserCancelledError` exactly once.
        private func cancel(_ invocation: Invocation) {
            guard invocation.markCancelled() else { return }
            invocation.handle?.cancel()
            invocation.staged.discard()
            emit(
                fileId: invocation.row.fileId,
                identifier: invocation.identifier,
                bytes: 0,
                classification: .cancelled
            )
            invocation.completion.complete(
                url: nil,
                item: nil,
                error: FetchErrorClassifier.cancelled()
            )
        }

        /// The endings that never reach a staging file — an unresolvable identifier, an
        /// unavailable staging directory, a version mismatch.
        private func finished(
            completion: FetchCompletion,
            fileId: String,
            condition: FetchCondition
        ) -> Progress {
            let classification = FetchErrorClassifier.classify(condition)
            emit(
                fileId: fileId,
                identifier: fileId,
                bytes: 0,
                classification: classification.kind
            )
            let progress = Progress(parent: nil, userInfo: nil)
            progress.totalUnitCount = 1
            progress.completedUnitCount = 1
            completion.complete(url: nil, item: nil, error: classification.error)
            return progress
        }

        private func recordOutcome(
            fileId: String,
            identifier: String,
            bytes: Int64,
            error: Error?
        ) {
            guard let error = error as NSError? else {
                log.record(FetchLogRecord(fileId: fileId, byteCount: bytes, classification: nil))
                return
            }
            let kind: FetchErrorKind
            if error.domain == NSFileProviderErrorDomain,
                error.code == NSFileProviderError.notAuthenticated.rawValue
            {
                kind = .notAuthenticated
            } else if error.domain == NSFileProviderErrorDomain,
                error.code == NSFileProviderError.serverUnreachable.rawValue
            {
                kind = .serverUnreachable
            } else if error.domain == NSCocoaErrorDomain,
                error.code == NSFileReadNoPermissionError
            {
                kind = .noPermission
            } else {
                kind = .transient
            }
            emit(fileId: fileId, identifier: identifier, bytes: bytes, classification: kind)
        }

        private func emit(
            fileId: String,
            identifier: String,
            bytes: Int64,
            classification: FetchErrorKind
        ) {
            log.record(
                FetchLogRecord(fileId: fileId, byteCount: bytes, classification: classification)
            )
            // Clause 18 — exactly the two outcomes the system stops on, and nothing else, so
            // SCR-0018's recovery path has the set to re-signal.
            if classification.needsRecoverySignal {
                recoveryNotifier.recordRecoveryNeeded(
                    FetchRecoveryEntry(
                        itemIdentifier: identifier,
                        classification: classification
                    )
                )
            }
        }

        // MARK: - Request composition

        /// Clause 4 — Drive v3 `files.get` with `alt=media` and `supportsAllDrives=true`.
        func mediaURL(for row: Item) -> URL {
            var components = URLComponents(
                url: baseURL.appendingPathComponent("files").appendingPathComponent(row.fileId),
                resolvingAgainstBaseURL: false
            )
            components?.queryItems = [
                URLQueryItem(name: "alt", value: "media"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
            ]
            return components?.url
                ?? baseURL.appendingPathComponent("files").appendingPathComponent(row.fileId)
        }

        func headers(token: String, row: Item) -> [String: String] {
            var headers = ["Authorization": "Bearer \(token)"]
            if let key = row.resourceKey, !key.isEmpty {
                // Without it a link-shared file 404s even with a valid token — and a 404 on this
                // path is the destructive row.
                headers["X-Goog-Drive-Resource-Keys"] = "\(row.fileId)/\(key)"
            }
            return headers
        }

        private func tokenCondition(for error: Error) -> FetchCondition {
            if let auth = error as? AuthError {
                switch auth {
                case .needsReauthorization, .noStoredCredential, .terminal, .notConfigured,
                    .accountMismatch, .accountIdentityUnavailable:
                    return .http(status: 401, body: Data())
                default:
                    break
                }
            }
            return .transport(error as NSError)
        }

        // MARK: - One invocation's mutable state

        final class Invocation: @unchecked Sendable {
            let identifier: String
            let row: Item
            let staged: StagedFile
            let controller: FetchProgressController
            let completion: FetchCompletion
            private let lock = NSLock()
            private var cancelled = false
            private var storedHandle: ContentDownloadHandle?

            init(
                identifier: String,
                row: Item,
                staged: StagedFile,
                controller: FetchProgressController,
                completion: FetchCompletion
            ) {
                self.identifier = identifier
                self.row = row
                self.staged = staged
                self.controller = controller
                self.completion = completion
            }

            var isCancelled: Bool { lock.withLock { cancelled } }
            var handle: ContentDownloadHandle? { lock.withLock { storedHandle } }

            func adopt(handle: ContentDownloadHandle) {
                let cancelledAlready: Bool = lock.withLock {
                    storedHandle = handle
                    return cancelled
                }
                // Cancelled between `startDownload` returning and the handle being parked: cancel
                // it now rather than leaving an orphan transfer running to completion.
                if cancelledAlready { handle.cancel() }
            }

            /// True for the caller that won the race — the double-cancel guard.
            func markCancelled() -> Bool {
                lock.withLock {
                    if cancelled { return false }
                    cancelled = true
                    return true
                }
            }
        }
    }

    /// Clause 7 — the completion handler is called exactly once per invocation on every path.
    final class FetchCompletion: @unchecked Sendable {
        private let handler: (URL?, NSFileProviderItem?, Error?) -> Void
        private let onFinish: @Sendable () -> Void
        private let lock = NSLock()
        private var calls = 0

        init(
            handler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void,
            onFinish: @escaping @Sendable () -> Void
        ) {
            self.handler = handler
            self.onFinish = onFinish
        }

        /// How many times a caller *tried*. The counter is what makes "exactly once" assertable:
        /// a guard that silently swallows the second call and a guard that was never tested twice
        /// look identical from outside.
        var attemptedCalls: Int { lock.withLock { calls } }

        func complete(url: URL?, item: NSFileProviderItem?, error: Error?) {
            let first: Bool = lock.withLock {
                calls += 1
                return calls == 1
            }
            guard first else { return }
            handler(url, item, error)
            onFinish()
        }
    }

    final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false

        func claim() -> Bool {
            lock.withLock {
                if taken { return false }
                taken = true
                return true
            }
        }
    }

    extension Data {
        var hexString: String { map { String(format: "%02x", $0) }.joined() }
    }
#endif
