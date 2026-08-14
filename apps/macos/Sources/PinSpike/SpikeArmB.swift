#if SCRIM_PIN_SPIKE

    import Foundation

    /// One row as Drive listed it, reduced to what the arm decides on.
    public struct SpikeListedItem: Sendable, Equatable {
        public var identifier: String
        public var parentIdentifier: String
        public var isFolder: Bool
        public var byteSize: Int64
        /// Drive's content version, when the row has one.
        public var headRevisionID: String?
        public var md5Checksum: String?
        public var sha256Checksum: String?

        public init(
            identifier: String,
            parentIdentifier: String,
            isFolder: Bool,
            byteSize: Int64 = 0,
            headRevisionID: String? = nil,
            md5Checksum: String? = nil,
            sha256Checksum: String? = nil
        ) {
            self.identifier = identifier
            self.parentIdentifier = parentIdentifier
            self.isFolder = isFolder
            self.byteSize = byteSize
            self.headRevisionID = headRevisionID
            self.md5Checksum = md5Checksum
            self.sha256Checksum = sha256Checksum
        }

        /// R10 — a Workspace-native row has no `md5Checksum`, no `sha256Checksum` and no
        /// `headRevisionId` (`SYNTHESIS.md`). Skipped rather than errored, and **never exported**:
        /// `files.export` is capped at 10 MB and would answer a different question from the one
        /// this spike asks.
        public var isWorkspaceNative: Bool {
            !isFolder && md5Checksum == nil && sha256Checksum == nil && headRevisionID == nil
        }
    }

    public struct SpikeListingPage: Sendable, Equatable {
        public var items: [SpikeListedItem]
        public var nextPageToken: String?

        public init(items: [SpikeListedItem], nextPageToken: String? = nil) {
            self.items = items
            self.nextPageToken = nextPageToken
        }
    }

    /// The discovery half's transport. Paginated by construction (R16) — no call returns an
    /// unbounded set.
    public protocol SpikeFolderEnumerating: Sendable {
        func listChildren(of identifier: String, pageToken: String?) async throws -> SpikeListingPage
    }

    /// Arm B — the imperative reading.
    ///
    /// `openai-gpt56.md` §1.7: "the public API does not document a recursive 'download this folder
    /// tree' primitive. Therefore, recursive offline support must be an application-level durable
    /// scheduler." Two **separately** bounded queues, because folder discovery and blob
    /// materialization have different costs (100 units a page against 200 units a file) and one
    /// shared bound lets the cheap one starve the expensive one.
    ///
    /// Every enqueue lands in the same transaction as the item row and the continuation token
    /// (R9/AC11): a kill between those writes is precisely how an item is lost or issued twice.
    public actor SpikeArmB {
        private let store: SpikeStore
        private let manifest: SpikeCorpusManifest
        private let plan: SpikeRunPlan
        private let lister: SpikeFolderEnumerating
        private let downloadRequester: SpikeDownloadRequesting
        private let ledger: SpikeQuotaLedger
        private let transfers: SpikeAppendOnlyLog

        private var workspaceNativeSkipped = 0
        private var errored = 0

        public init(
            store: SpikeStore,
            manifest: SpikeCorpusManifest,
            plan: SpikeRunPlan,
            lister: SpikeFolderEnumerating,
            downloadRequester: SpikeDownloadRequesting,
            ledger: SpikeQuotaLedger,
            transfers: SpikeAppendOnlyLog
        ) {
            self.store = store
            self.manifest = manifest
            self.plan = plan
            self.lister = lister
            self.downloadRequester = downloadRequester
            self.ledger = ledger
            self.transfers = transfers
        }

        public var skippedCount: Int { workspaceNativeSkipped }
        public var erroredCount: Int { errored }

        /// Seeds the folder queue with the pin root. Everything else arrives by discovery.
        public func seed(at now: Date = Date()) throws {
            try store.enqueueAndPersist(
                .folder,
                items: [
                    SpikeItemRecord(
                        identifier: manifest.rootIdentifier,
                        parentIdentifier: nil,
                        isFolder: true,
                        state: .pending,
                        updatedAt: now
                    )
                ],
                at: now
            )
        }

        /// The discovery queue, drained to its bound. Returns how many folders it processed, so a
        /// driver can loop until it returns zero rather than guessing at a duration.
        @discardableResult
        public func drainFolderQueue(at now: Date = Date()) async throws -> Int {
            let claimed = try store.claim(.folder, limit: plan.concurrentFolderEnumerations)
            guard !claimed.isEmpty else { return 0 }

            for identifier in claimed {
                do {
                    try await enumerate(folder: identifier, at: now)
                    try store.dequeue(.folder, identifier: identifier)
                } catch {
                    // Released rather than dropped: an enumeration that failed is work still owed,
                    // and dropping it is how an arm finishes fast on a tree it never walked.
                    try? store.release(.folder, identifier: identifier)
                    throw error
                }
            }
            return claimed.count
        }

        private func enumerate(folder identifier: String, at now: Date) async throws {
            var pageToken: String? = try store.cursor(scope: "folder:\(identifier)")
            repeat {
                let page: SpikeListingPage
                do {
                    page = try await lister.listChildren(of: identifier, pageToken: pageToken)
                    ledger.record(.filesList)
                } catch let throttle as SpikeThrottleError {
                    // A metric, not a verdict (Q3). Recorded and rethrown so the caller's backoff
                    // decides what happens next; nothing here treats it as a failure of the arm.
                    ledger.recordThrottle(
                        status: throttle.status,
                        reason: throttle.reason,
                        operation: .filesList,
                        at: now
                    )
                    throw throttle
                }

                var folders: [SpikeItemRecord] = []
                var blobs: [SpikeItemRecord] = []
                var natives: [SpikeItemRecord] = []
                for item in page.items {
                    let record = SpikeItemRecord(
                        identifier: item.identifier,
                        parentIdentifier: item.parentIdentifier,
                        isFolder: item.isFolder,
                        byteSize: item.byteSize,
                        state: item.isWorkspaceNative ? .skippedWorkspaceNative : .pending,
                        contentVersion: item.headRevisionID,
                        updatedAt: now
                    )
                    if item.isFolder {
                        folders.append(record)
                    } else if item.isWorkspaceNative {
                        natives.append(record)
                    } else {
                        blobs.append(record)
                    }
                }

                // R9/AC11 — one transaction per queue, each carrying its own rows, its enqueues and
                // the continuation token. `natives` are persisted without an enqueue: terminal on
                // arrival, and never handed to a worker that could try to export them.
                if !folders.isEmpty {
                    try store.enqueueAndPersist(
                        .folder,
                        items: folders,
                        cursorScope: "folder:\(identifier)",
                        cursorToken: page.nextPageToken,
                        at: now
                    )
                }
                if !blobs.isEmpty {
                    try store.enqueueAndPersist(
                        .blob,
                        items: blobs,
                        cursorScope: "folder:\(identifier)",
                        cursorToken: page.nextPageToken,
                        at: now
                    )
                }
                for native in natives {
                    try store.upsert(native)
                    workspaceNativeSkipped += 1
                }
                if folders.isEmpty, blobs.isEmpty {
                    try store.enqueueAndPersist(
                        .folder,
                        items: [],
                        cursorScope: "folder:\(identifier)",
                        cursorToken: page.nextPageToken,
                        at: now
                    )
                }

                pageToken = page.nextPageToken
            } while pageToken != nil
        }

        /// The materialization queue, drained to its bound. One `requestDownloadForItem` per blob.
        @discardableResult
        public func drainBlobQueue(at now: Date = Date()) async throws -> Int {
            let claimed = try store.claim(
                .blob,
                limit: min(plan.concurrentBlobDownloads, plan.residentQueuedRecordCap)
            )
            guard !claimed.isEmpty else { return 0 }

            var issued = 0
            for identifier in claimed {
                guard let record = try store.item(identifier) else {
                    try store.dequeue(.blob, identifier: identifier)
                    continue
                }
                guard record.state == .pending else {
                    // Already terminal or already claimed elsewhere. Dropping the queue entry
                    // rather than re-requesting is what keeps R12's duplicate count at zero across
                    // a relaunch.
                    try store.dequeue(.blob, identifier: identifier)
                    continue
                }
                do {
                    try store.transition(identifier, to: .inFlight, at: now)
                    try await downloadRequester.requestDownload(identifier: identifier)
                    issued += 1
                } catch let throttle as SpikeThrottleError {
                    ledger.recordThrottle(
                        status: throttle.status,
                        reason: throttle.reason,
                        operation: .download,
                        at: now
                    )
                    try? store.transition(identifier, to: .pending, at: now)
                    try? store.release(.blob, identifier: identifier)
                } catch {
                    try? store.transition(identifier, to: .errored, at: now)
                    try store.dequeue(.blob, identifier: identifier)
                    errored += 1
                }
            }
            return issued
        }

        /// The in-process byte path — what the extension's `fetchContents` runs once the system
        /// acts on a request. Streams to disk and returns; nothing here holds a body (R16/AC12).
        ///
        /// The transfer is appended to the durable log **before** the state transition, because the
        /// log is the only record that survives the `SIGKILL` and a transfer recorded after the
        /// commit is a transfer R12 cannot see.
        public func materialize(
            identifier: String,
            contentVersion: String,
            from request: SpikeStreamRequest,
            to destination: URL,
            via streamer: SpikeContentStreaming,
            at now: Date = Date()
        ) async throws -> SpikeStreamResult {
            let result = try await streamer.stream(request, to: destination)
            if result.isSuccess {
                ledger.record(.download)
                try transfers.append(
                    SpikeTransferEvent(
                        at: now,
                        fileID: identifier,
                        contentVersion: contentVersion,
                        bytes: result.bytesWritten,
                        reachedTerminal: true
                    )
                )
                try store.transition(
                    identifier,
                    to: .materialized,
                    contentVersion: contentVersion,
                    at: now
                )
                try store.dequeue(.blob, identifier: identifier)
            } else if result.status == 403 || result.status == 429 {
                ledger.recordThrottle(
                    status: result.status,
                    reason: Self.driveReason(in: result.errorBodyPrefix) ?? "unknown",
                    operation: .download,
                    at: now
                )
                try store.transition(identifier, to: .pending, at: now)
                try store.release(.blob, identifier: identifier)
            } else {
                ledger.record(.download)
                try store.transition(identifier, to: .errored, at: now)
                try store.dequeue(.blob, identifier: identifier)
                errored += 1
            }
            return result
        }

        /// Drive's `error.errors[].reason`, from a bounded prefix. Recorded raw — classification is
        /// SCR-0018's, and inventing a category here would put a second classifier in the repo.
        static func driveReason(in prefix: Data) -> String? {
            guard
                let object = try? JSONSerialization.jsonObject(with: prefix) as? [String: Any],
                let error = object["error"] as? [String: Any],
                let errors = error["errors"] as? [[String: Any]],
                let reason = errors.first?["reason"] as? String
            else { return nil }
            return reason
        }

        public func progressSignals() -> SpikeProgressSignals {
            SpikeProgressSignals(
                arm: .imperative,
                globalProgressAdvances: .deviceMeasured,
                perRootCompletionFraction: .yes(
                    "items done over items known, counted from the store's own pin set — the shape "
                        + "spec-SCR-0008 clause 17 and spec-SCR-0019 R27 both name"
                ),
                preflightByteTotal: .yes(
                    "SUM(byte_size) over the discovered set, available once discovery completes — "
                        + "which is later than Arm A's, because Arm A reads it from the manifest"
                ),
                perItemDownloadTransitions: .notRecorded(
                    "isDownloading/isDownloaded are ignored on a replicated extension (R14); the "
                        + "arm's own state machine is the signal, and it is ours rather than the "
                        + "system's"
                )
            )
        }
    }

    /// A 403 or 429 as the transport saw it. Carries Drive's `reason` so the ledger records the
    /// string rather than a category.
    public struct SpikeThrottleError: Error, Equatable, Sendable {
        public var status: Int
        public var reason: String

        public init(status: Int, reason: String) {
            self.status = status
            self.reason = reason
        }
    }

#endif
