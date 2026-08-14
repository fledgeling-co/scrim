import Foundation
import SyncStore

/// Signalling the system that the working set moved (clause 19).
///
/// A protocol because `NSFileProviderManager.signalEnumerator` needs a registered domain, which
/// `swift test` does not have — and because AC7's assertion is about *which* container was
/// signalled and how many times, which a recorder can answer and a real manager cannot.
public protocol SyncSignalling: Sendable {
    /// The only call this feature makes. There is deliberately no per-container member: on a
    /// replicated extension "other container identifiers are ignored"
    /// (`NSFileProviderManager.h`), so a method that took one would be an API that does nothing.
    func signalWorkingSet(domainId: String) async throws
}

/// Clause 25's boundary. Injected so "the network went away" is a test input rather than a wait.
public protocol NetworkReachability: Sendable {
    var isReachable: Bool { get }
}

public struct AlwaysReachable: NetworkReachability {
    public init() {}
    public var isReachable: Bool { true }
}

/// A `SyncSignalling` that records nothing and calls nothing.
///
/// The delta loop already owns clause 19's "at most one signal per tick" decision, so the
/// membership reconciliation it runs inside a tick must not send a second one. Handing it a
/// suppressed signaller keeps that decision in one place rather than teaching `AttentionWorkingSet`
/// about ticks — and keeps AC7's "exactly one" assertable over the loop.
struct SuppressedSignalling: SyncSignalling {
    func signalWorkingSet(domainId: String) async throws {}
}

/// What one tick did, so a caller (and a test) can tell the four outcomes apart without reading
/// the store.
public struct DeltaTickOutcome: Sendable, Equatable {
    /// Logs that completed, whether or not they carried changes.
    public var logsRead: Int = 0
    /// Logs that failed. A failure is per log: one shared drive returning `5xx` does not stop the
    /// others and does not touch their tokens.
    public var logsFailed: Int = 0
    public var itemsChanged: Int = 0
    public var itemsDeleted: Int = 0
    /// Clause 19 — at most one, always the working set.
    public var didSignalWorkingSet = false
    /// Clause 17 fired for at least one log: its token was rejected and discarded.
    public var didDiscardToken = false
    /// Clause 25 — the loop suspended because the network is unreachable. No token was touched.
    public var wasSuspended = false
}

/// Clause 14 and 22 — the delta loop.
///
/// - Composition: extension
///
/// **One `changes.list` per change log**, because shared drives keep change logs separate from the
/// user's. Each log has its own token row keyed `(domain, driveId)`, its own pagination, and its
/// own failure: a single try/catch around the whole tick would let one shared drive's `5xx` stop
/// the others, and — worse — would tempt a caller into abandoning tokens that were fine.
public actor DeltaLoop {
    /// How many times a rate-limited call is retried before the log gives up for this tick. Large
    /// enough that the backoff reaches its 64 s cap, which is the state AC10 asserts against.
    static let rateLimitRetryLimit = 10
    /// How many shared drives one `drives.list` page returns.
    static let sharedDrivePageSize = 100

    private let domainId: String
    private let store: ExtensionStoring
    private let client: DriveListing
    private let signalling: SyncSignalling
    private let clock: DateProviding
    private let sleeper: Sleeping
    private let jitter: JitterSource
    private let reachability: NetworkReachability
    private let backoff: DriveBackoff
    private var isRunning = false

    public init(
        domainId: String,
        store: ExtensionStoring,
        client: DriveListing,
        signalling: SyncSignalling,
        clock: DateProviding = SystemClock(),
        sleeper: Sleeping = TaskSleeper(),
        jitter: JitterSource = SystemJitter(),
        reachability: NetworkReachability = AlwaysReachable(),
        backoff: DriveBackoff = DriveBackoff()
    ) {
        self.domainId = domainId
        self.store = store
        self.client = client
        self.signalling = signalling
        self.clock = clock
        self.sleeper = sleeper
        self.jitter = jitter
        self.reachability = reachability
        self.backoff = backoff
    }

    /// Clause 22 — the interval is re-read from the store **on every tick**, never cached in the
    /// loop. That is what makes a settings change apply without restarting the extension, and it
    /// is the whole of AC16.
    public func currentIntervalSeconds() throws -> Int {
        try store.syncSettings(domainId: domainId).pollIntervalSeconds
    }

    /// Runs until cancelled. Each pass is one tick followed by one interval's sleep, and the
    /// interval is read again for the next pass.
    public func run() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        while !Task.isCancelled {
            _ = await tick()
            let seconds =
                (try? currentIntervalSeconds()) ?? SyncSettings.defaultPollIntervalSeconds
            try? await sleeper.sleep(TimeInterval(seconds))
        }
    }

    /// One pass over every change log.
    @discardableResult
    public func tick() async -> DeltaTickOutcome {
        var outcome = DeltaTickOutcome()

        // Clause 25 — unreachable suspends the poll and touches nothing. It is recorded as
        // `offline`, which `ErrorClass` classifies as a non-fault: being offline is the system
        // working correctly, not a failure to report.
        guard reachability.isReachable else {
            outcome.wasSuspended = true
            _ = try? store.recordError(
                domainId: domainId,
                errorClass: .offline,
                fileId: nil,
                message: "network unreachable; polling suspended"
            )
            return outcome
        }
        try? store.clearError(domainId: domainId, errorClass: .offline, fileId: nil)

        let drives = await reconcileSharedDrives()
        let logs: [ChangeLogScope] = [.userLog] + drives.map { .sharedDrive($0.id) }

        for log in logs {
            do {
                let result = try await read(log: log)
                outcome.logsRead += 1
                outcome.itemsChanged += result.changed
                outcome.itemsDeleted += result.deleted
                outcome.didDiscardToken = outcome.didDiscardToken || result.discardedToken
            } catch {
                // Per-log isolation: this log's token is untouched and the others carry on.
                outcome.logsFailed += 1
                record(failure: error, log: log)
            }
        }

        // SCR-0009 clause 13 — bring the `attention` membership rows in line before deciding
        // whether to signal, so a badge that appeared or cleared travels on this tick's one call
        // rather than waiting for a Drive change that is never coming. A local `ENOSPC` or a
        // quota rejection moves no Drive field, so nothing above would have noticed it.
        let attention = AttentionWorkingSet(
            domainId: domainId,
            store: store,
            signalling: SuppressedSignalling()
        )
        let attentionChanged = ((try? await attention.reconcile())?.didChange) ?? false

        // Clause 19 — **once**, working set, nothing else. A tick that changed nothing signals
        // nothing: signalling anyway would make Finder re-enumerate on a timer, which is the
        // over-signalling risk AC7 guards.
        //
        // A discarded token counts as something to signal even with no rows changed: the discard
        // is what makes the next `enumerateChanges` report `syncAnchorExpired`, and without a
        // signal nothing would ask until some other event happened to prompt it — leaving the
        // domain quietly stale for as long as nobody browsed it.
        if outcome.itemsChanged > 0 || outcome.itemsDeleted > 0 || outcome.didDiscardToken
            || attentionChanged
        {
            try? await signalling.signalWorkingSet(domainId: domainId)
            outcome.didSignalWorkingSet = true
        }
        return outcome
    }

    // MARK: - One change log

    private struct LogResult {
        var changed = 0
        var deleted = 0
        var discardedToken = false
    }

    private func read(log: ChangeLogScope) async throws -> LogResult {
        var result = LogResult()

        guard var token = try storedToken(for: log) else {
            // Clause 13 — first run: obtain this log's token and persist it transactionally
            // **before** any enumeration result is reported. A token obtained and not persisted
            // means the next launch re-obtains a *later* one and the changes in between are lost
            // with nothing to show for them.
            let fresh = try await withRateLimitRetry { try await self.client.startPageToken(scope: log) }
            try store.persistChangeLogToken(
                domainId: domainId,
                scope: log.storeScope,
                cursor: fresh
            )
            return result
        }

        while true {
            let page: DriveChangePage
            do {
                page = try await withRateLimitRetry {
                    try await self.client.listChanges(
                        DriveChangeListRequest(
                            scope: log,
                            pageToken: token,
                            pageSize: DriveLimits.maximumPageSize
                        )
                    )
                }
            } catch let failure as DriveFailure {
                guard case .pageTokenRejected = failure else { throw failure }
                // Clause 17 — and *only* here. The discard makes the next `enumerateChanges`
                // report `syncAnchorExpired`; item rows survive and are reconciled by the
                // re-enumeration that follows.
                _ = try store.discardChangeLogToken(domainId: domainId, scope: log.storeScope)
                let fresh = try await withRateLimitRetry {
                    try await self.client.startPageToken(scope: log)
                }
                try store.persistChangeLogToken(
                    domainId: domainId,
                    scope: log.storeScope,
                    cursor: fresh
                )
                result.discardedToken = true
                return result
            }

            let delta = ChangeApplication.apply(
                page: page,
                scope: log,
                context: try context(for: page)
            )
            if delta.isEmpty {
                // A log that reported no changes still advances its token, but must **not**
                // advance the anchor generation: the generation is what an outstanding sync
                // anchor is compared against, and bumping it on a quiet poll would hand the
                // system a new anchor for an empty batch every 30 seconds, forever.
                if let scope = delta.anchorScope, let cursor = delta.anchorCursor {
                    try store.persistChangeLogToken(
                        domainId: domainId,
                        scope: scope,
                        cursor: cursor
                    )
                }
            } else {
                try store.applyEnumerationDelta(delta)
                applyConflictEffects(delta)
                // SCR-0019 R15 — a Drive-side create or move landing under a pin root joins that
                // root's membership here, in the same tick that applied it. A pinned folder that
                // silently stopped covering its new contents is not the feature the marketing row
                // sells, and nothing else in the system would notice: the item is new, so no
                // membership row exists to reconcile against.
                //
                // It takes the store the loop already holds rather than a `PinEngine`: adoption is
                // a read of `pin_membership` and a bounded insert, and routing it through the
                // engine would put the delta loop behind the fill's actor for a write that does
                // not need serialising with one.
                _ = try? PinAdoption(domainId: domainId, store: store)
                    .adopt(fileIds: delta.upserts.map(\.fileId))
            }
            result.changed += delta.upserts.count
            result.deleted += delta.deletions.count

            guard let next = page.nextPageToken, page.newStartPageToken == nil else { return result }
            token = next
        }
    }

    /// SCR-0017 clause 20 — the record's half of a change batch.
    ///
    /// The trigger is the `didDeleteItems` signal, **never** disappearance from a parent: a trashed
    /// file still leaves its former parent's enumeration (SCR-0005 AC12), so the naive test would
    /// close a record for a file the user can still restore and silently clear the needs-attention
    /// state on the surviving side. In this store's vocabulary the signal is
    /// `EnumerationDelta.deletions`; a trash is an upsert parented to the trash sentinel, which
    /// marks the record and leaves it open.
    ///
    /// Failures are swallowed on purpose: a record that could not be closed is a stale menu-bar row
    /// the next batch retries, and failing the whole delta over it would stop enumeration.
    private func applyConflictEffects(_ delta: EnumerationDelta) {
        let touched = ConflictDeltaEffects.touchedFileIds(delta)
        guard !touched.isEmpty else { return }
        let records = StoreConflictRecords(domainId: domainId, store: store)
        guard
            let open = try? records.conflicts(involving: touched, openOnly: true),
            !open.isEmpty
        else { return }
        let effects = ConflictDeltaEffects.effects(delta: delta, openRecords: open)
        guard !effects.isEmpty else { return }
        try? ConflictDeltaEffects.apply(effects, to: records, at: Date())
    }

    /// What `ChangeApplication` needs about current state: the siblings each affected parent    /// already holds (so a new arrival is disambiguated against them) and which items the system
    /// holds bytes for.
    private func context(for page: DriveChangePage) throws -> ChangeApplication.Context {
        var parents: Set<String> = []
        var fileIds: Set<String> = []
        for change in page.changes {
            fileIds.insert(change.fileId)
            guard let file = change.file else { continue }
            if file.trashed {
                parents.insert(EnumerationContainer.trashSentinel)
            } else if let parent = CanonicalParent.choose(from: file.parents) {
                parents.insert(parent)
            }
        }

        var siblings: [String: [NameDisambiguator.Sibling]] = [:]
        for parent in parents {
            siblings[parent] = try store
                .itemPage(
                    domainId: domainId,
                    parentId: parent,
                    after: nil,
                    limit: StoreTuning.defaultPageSize
                )
                .map { NameDisambiguator.Sibling(fileId: $0.fileId, name: $0.name) }
        }

        var materialized: Set<String> = []
        for fileId in fileIds {
            if try store.item(domainId: domainId, fileId: fileId)?.isMaterialized == true {
                materialized.insert(fileId)
            }
        }
        return ChangeApplication.Context(
            domainId: domainId,
            knownSiblings: siblings,
            materialized: materialized
        )
    }

    private func storedToken(for log: ChangeLogScope) throws -> String? {
        guard let anchor = try store.anchor(domainId: domainId, scope: log.storeScope),
            anchor.isValid
        else { return nil }
        return anchor.anchorCursor
    }

    // MARK: - Shared drives

    /// The shared drives the account can see, reconciled into root-child rows.
    ///
    /// Root children are real `items` rows rather than a list built in memory, so a shared drive
    /// appearing or disappearing travels through the change journal exactly like a file does and
    /// the root enumerator stays a plain paged read.
    ///
    /// A failure here is not fatal: the previously discovered rows are used instead, so one
    /// `drives.list` blip does not silently stop reading the shared drives' change logs.
    private func reconcileSharedDrives() async -> [DriveSharedDrive] {
        var discovered: [DriveSharedDrive] = []
        var pageToken: String?
        do {
            repeat {
                let page = try await withRateLimitRetry {
                    try await self.client.listSharedDrives(
                        pageToken: pageToken,
                        pageSize: Self.sharedDrivePageSize
                    )
                }
                discovered.append(contentsOf: page.drives)
                pageToken = page.nextPageToken
            } while pageToken != nil
        } catch {
            record(failure: error, log: nil)
            return storedSharedDrives()
        }

        let existing = storedRootChildren()
        var delta = EnumerationDelta(domainId: domainId)
        let wanted = RootChildren.rows(domainId: domainId, sharedDrives: discovered)
        for row in wanted where !RootChildren.matches(existing[row.fileId], row) {
            delta.upserts.append(row)
        }
        for (fileId, _) in existing where !wanted.contains(where: { $0.fileId == fileId }) {
            delta.deletions.append(fileId)
        }
        if !delta.isEmpty { _ = try? store.applyEnumerationDelta(delta) }
        return discovered
    }

    private func storedRootChildren() -> [String: Item] {
        let rows =
            (try? store.itemPage(
                domainId: domainId,
                parentId: EnumerationContainer.rootSentinel,
                after: nil,
                limit: StoreTuning.defaultPageSize
            )) ?? []
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.fileId, $0) })
    }

    private func storedSharedDrives() -> [DriveSharedDrive] {
        storedRootChildren().values
            .compactMap { row in
                guard let driveId = row.driveId else { return nil }
                return DriveSharedDrive(id: driveId, name: row.name)
            }
            .sorted { ByteWiseOrder.lessThan($0.id, $1.id) }
    }

    // MARK: - Failure handling

    /// Clause 23 — truncated exponential backoff on `403 userRateLimitExceeded` and `429`, and on
    /// nothing else. Clause 24 — while backing off, a rate-limited state and a next-attempt time
    /// go to the store and **no error is reported** to the system or the user: during a large
    /// first sync this is normal operation.
    private func withRateLimitRetry<T>(_ body: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                let value = try await body()
                if attempt > 0 {
                    try? store.clearError(domainId: domainId, errorClass: .rateLimited, fileId: nil)
                }
                return value
            } catch let failure as DriveFailure {
                guard case let .rateLimited(_, detail) = failure else { throw failure }
                guard attempt < Self.rateLimitRetryLimit else { throw failure }
                let delay = backoff.delay(forAttempt: attempt, jitter: jitter)
                _ = try? store.recordRateLimited(
                    domainId: domainId,
                    message: detail,
                    nextAttemptAt: clock.now().addingTimeInterval(delay)
                )
                try await sleeper.sleep(delay)
                attempt += 1
            }
        }
    }

    private func record(failure: Error, log: ChangeLogScope?) {
        let scope = log.map { " (\($0.storeScope))" } ?? ""
        guard let driveFailure = failure as? DriveFailure else {
            _ = try? store.recordError(
                domainId: domainId,
                errorClass: .unknown,
                fileId: nil,
                message: "\(failure)\(scope)"
            )
            return
        }
        switch driveFailure {
        case .authorizationFailed:
            _ = try? store.recordError(
                domainId: domainId,
                errorClass: .authenticationFailed,
                fileId: nil,
                message: "\(driveFailure)\(scope)"
            )
        case .rateLimited:
            // Already recorded, with its next-attempt time, by the retry path.
            break
        case .transient, .pageTokenRejected:
            // Transient and not user-visible: the next tick tries again and every stored token is
            // untouched. Recorded as `offline`, which `ErrorClass` treats as a non-fault, rather
            // than as a fault the user is asked to act on.
            _ = try? store.recordError(
                domainId: domainId,
                errorClass: .offline,
                fileId: nil,
                message: "\(driveFailure)\(scope)"
            )
        }
    }
}

/// The synthetic children of `.rootContainer` (clause 2).
///
/// Root returns "My Drive", one container per shared drive, and Trash — as distinct children, with
/// no blob file among them. My Drive and the shared drives are rows so the change journal covers
/// them; Trash is appended by the enumerator because it always exists and never changes, so a row
/// for it would be a fact nobody can update.
public enum RootChildren {
    public static func rows(domainId: String, sharedDrives: [DriveSharedDrive]) -> [Item] {
        var rows: [Item] = [myDrive(domainId: domainId)]
        for drive in sharedDrives.sorted(by: { ByteWiseOrder.lessThan($0.id, $1.id) }) {
            rows.append(
                Item(
                    fileId: drive.id,
                    domainId: domainId,
                    driveId: drive.id,
                    parentId: EnumerationContainer.rootSentinel,
                    name: drive.name,
                    mimeType: DriveMimeType.folder,
                    // A container's content version never moves: it has no content. Derived from
                    // the identity so it is stable across renames, which change the name row and
                    // not this.
                    contentVersion: ItemMapping.hex(ItemMapping.digest(["container", drive.id])),
                    metadataVersion: ItemMapping.hex(
                        ItemMapping.digest(["container-meta", drive.id, drive.name])
                    ),
                    isOwnedByMe: false
                )
            )
        }
        return rows
    }

    /// Compares only what the reconciliation can change. `Item` equality includes `updated_at`,
    /// which the store rewrites on every upsert — comparing on that would make every tick rewrite
    /// every root child and append a journal entry for a change that did not happen.
    public static func matches(_ stored: Item?, _ wanted: Item) -> Bool {
        guard let stored else { return false }
        return stored.name == wanted.name
            && stored.parentId == wanted.parentId
            && stored.driveId == wanted.driveId
            && stored.mimeType == wanted.mimeType
    }

    public static func myDrive(domainId: String) -> Item {
        Item(
            fileId: EnumerationContainer.myDriveFileId,
            domainId: domainId,
            driveId: nil,
            parentId: EnumerationContainer.rootSentinel,
            name: "My Drive",
            mimeType: DriveMimeType.folder,
            contentVersion: ItemMapping.hex(
                ItemMapping.digest(["container", EnumerationContainer.myDriveFileId])
            ),
            metadataVersion: ItemMapping.hex(
                ItemMapping.digest(["container-meta", EnumerationContainer.myDriveFileId])
            ),
            isOwnedByMe: true
        )
    }
}
