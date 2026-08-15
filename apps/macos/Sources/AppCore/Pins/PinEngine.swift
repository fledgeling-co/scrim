import Foundation
import SyncStore

/// Whether the caller has already put the pre-flight in front of the user.
public enum PinConfirmation: String, Sendable, Equatable {
    /// Ask first if the selection crosses the warn threshold. Nothing is written until it is
    /// confirmed.
    case required
    /// The user saw the figures and said yes. Confirmation does **not** override the block
    /// threshold: a selection that will not fit is not a selection to warn about (R25).
    case confirmed
}

/// What executing a pin did. A command's acknowledgement carries one of these, so a surface reads
/// applied state from the store rather than inferring it from an enqueued row (R4).
public enum PinRootOutcome: Sendable, Equatable {
    case pinned(PinnableSizeResult)
    case alreadyPinned
    /// The selection crosses SCR-0010 A3's warn threshold and nothing has been written.
    case needsConfirmation(PinnableSizeResult)
    /// Over the block threshold. Nothing written, nothing requested (R25, AC4).
    case blocked(PinnableSizeResult, freeSpace: Int64)

    public var didWrite: Bool {
        switch self {
        case .pinned, .alreadyPinned: return true
        case .needsConfirmation, .blocked: return false
        }
    }
}

/// One command the engine executed, with what happened.
public struct PinCommandOutcome: Sendable, Equatable {
    public var commandId: Int64?
    public var name: CommandName
    public var fileId: String
    public var outcome: PinRootOutcome?
    public var failure: String?
}

/// R1 — the pin engine: the **single writer** of `pins` and `pin_membership` for a domain.
///
/// It lives in the File Provider extension over the UI-free `AppCore` target. Pin and unpin reach
/// it as durable `pinRoot` / `unpinRoot` rows in SCR-0001's `commands` table from every entry
/// point without exception — the Finder action's FileProviderUI controller, the menu bar, and the
/// Settings kept-offline list — so a request made while the extension is not running executes when
/// it next runs (R2, SCR-0001 R13).
///
/// An actor because three things drive it concurrently: the command drain, the fill's passes, and
/// reconciliation against the system's materialized set. They all write the same rows, and the
/// alternative to serialising them here is serialising them in SQLite and discovering the
/// interleaving in a support ticket.
///
/// **The order in `pinRoot` is the feature.** The `pins` row, the root's membership and the
/// `pinned` working-set reason commit together (R6); *then* the working set is signalled (R7). An
/// item outside the working set has no channel by which its changed content policy reaches the
/// system, so a signal sent first would publish nothing — and
/// `signalEnumerator(for: .workingSetContainerItemIdentifier)` is the only call that reaches a
/// replicated extension at all: *"Other container identifiers are ignored."*
/// - Composition: none - built by `ExtensionAssembly`, which hands it to the command drain as
///   the executor for `pinRoot` / `unpinRoot`. It is reached through the drain rather than run
///   on its own, so the root that must exist is the drain's.
public actor PinEngine {
    private let domainId: String
    private let domainIdentifier: String
    private let accountId: String
    private let store: ExtensionStoring
    private let signalling: SyncSignalling
    private let sizing: PinnableSizing
    private let freeSpace: FreeSpaceReporting
    private let stabilizer: PinDomainStabilizing?
    private let fill: FillRun
    private let adoption: PinAdoption
    private let reconciler: MaterializationReconciler

    /// R31 — cancel stops requesting. It is deliberately **not** durable: cancelling a fill is a
    /// decision about this session, and a pin that stayed cancelled across a relaunch would be a
    /// commitment the user made that the product silently stopped keeping. Only `unpinRoot`
    /// removes the commitment.
    private var isCancelled = false

    public init(
        domainId: String,
        domainIdentifier: String,
        accountId: String,
        store: ExtensionStoring,
        signalling: SyncSignalling,
        requester: PinDownloadRequesting,
        freeSpace: FreeSpaceReporting,
        sizing: PinnableSizing,
        stabilizer: PinDomainStabilizing? = nil
    ) {
        self.domainId = domainId
        self.domainIdentifier = domainIdentifier
        self.accountId = accountId
        self.store = store
        self.signalling = signalling
        self.sizing = sizing
        self.freeSpace = freeSpace
        self.stabilizer = stabilizer
        self.fill = FillRun(
            domainId: domainId,
            domainIdentifier: domainIdentifier,
            store: store,
            requester: requester,
            freeSpace: freeSpace
        )
        self.adoption = PinAdoption(domainId: domainId, store: store)
        self.reconciler = MaterializationReconciler(domainId: domainId, store: store)
    }

    // MARK: - Pin (R6, R7, R10)

    public func pinRoot(
        fileId: String,
        confirmation: PinConfirmation = .required
    ) async throws -> PinRootOutcome {
        if try store.pinRoots(domainId: domainId, fileIds: [fileId]).contains(fileId) {
            return .alreadyPinned
        }

        let size = try await sizing.pinnableSize(root: fileId)
        let free = try freeSpace.freeBytes()
        switch PinPreflight.decide(pinnable: size.estimate, freeSpace: free) {
        case .block:
            // Nothing is written and nothing is requested. A floor already over the threshold
            // blocks, because the true figure can only be larger (R25).
            return .blocked(size, freeSpace: free)
        case .warn where confirmation == .required:
            return .needsConfirmation(size)
        case .warn, .proceed:
            break
        }

        // R10 — the pin is recorded **before any byte is requested**. The `pins` row is the
        // commitment; the fill is its execution, and an interrupted fill resumes from these rows
        // rather than starting again (`menubar-pinned-roots.html`).
        let rootRow = try store.item(domainId: domainId, fileId: fileId)
        try store.applyPinRoot(
            Pin(fileId: fileId, domainId: domainId, accountId: accountId),
            rootState: FillClassifier.initialState(for: rootRow),
            rootByteSize: rootRow?.remoteSize
        )
        // R7 — after the membership write, and only ever the working set.
        try await signalling.signalWorkingSet(domainId: domainId)
        // Nothing is adopted here on purpose. R16 makes discovery go *through* the system: the
        // first pass asks the folder to enumerate, and its children become members on the pass
        // after that. Seeding them from our catalogue up front would issue a request for a child
        // in the same breath as the request that discovers it — which reads as working and is the
        // ordering R18 exists to prevent.
        isCancelled = false
        _ = try await fill.pump(isCancelled: false)
        return .pinned(size)
    }

    // MARK: - Unpin (R29, R30, D8)

    /// R29 — the commitment ends. **Local bytes are not deleted**: unpinning does not reclaim disk,
    /// that is SCR-0016 and it is invoked separately (D8).
    @discardableResult
    public func unpinRoot(fileId: String) async throws -> PinClearOutcome {
        let outcome = try store.clearPinRoot(domainId: domainId, pinRootId: fileId)
        // The system re-reads items whose effective policy has changed back to `.inherited`.
        try await signalling.signalWorkingSet(domainId: domainId)
        return outcome
    }

    /// R30 — SCR-0016 clause 11's entry point.
    ///
    /// It returns only after the working-set signal **and** `waitForStabilization` have returned,
    /// so the system has caught up with the provider's change before `evictItem` runs. Without that
    /// ordering every descendant is a `nonEvictable` blocker and SCR-0016's report is meaningless.
    ///
    /// Nothing here assumes stabilization is a guarantee: if a `nonEvictable` blocker appears
    /// anyway, SCR-0016's re-drive loop degrades the run. And A7 flags that if the call turns out
    /// to need the testing-mode entitlement, this falls back to the signal alone — which is why the
    /// stabilizer is optional rather than required.
    @discardableResult
    public func clearPin(root: String) async throws -> PinClearOutcome {
        let outcome = try await unpinRoot(fileId: root)
        try await stabilizer?.waitForStabilization()
        return outcome
    }

    // MARK: - The fill (R16-R22, R31)

    @discardableResult
    public func pump() async throws -> FillPassOutcome {
        try await fill.pump(isCancelled: isCancelled)
    }

    /// R31 — stops requesting. The pin, its membership and every already-materialized item stay
    /// exactly where they are, and the root reports as paused rather than as unpinned.
    public func cancelFill() { isCancelled = true }
    public func resumeFill() { isCancelled = false }

    public func runState() throws -> PinRunState { try fill.state(isCancelled: isCancelled) }

    // MARK: - Reconciliation (R13, R14)

    @discardableResult
    public func reconcile(
        observing observer: MaterializedSetObserving
    ) async throws -> MaterializationOutcome {
        try await reconciler.reconcile(observing: observer)
    }

    @discardableResult
    public func reconcile(observed fileIds: Set<String>) throws -> MaterializationOutcome {
        try reconciler.reconcile(observed: fileIds)
    }

    // MARK: - Growth (R15)

    /// Items SCR-0005's delta loop has just applied. Those landing under a pin root join it and are
    /// filled; those outside every pin root do nothing at all.
    @discardableResult
    public func adoptChangedItems(_ fileIds: [String]) throws -> Int {
        try adoption.adopt(fileIds: fileIds)
    }

    // MARK: - Reading (R27, R32)

    public func progress(root: String) throws -> PinRootProgress {
        try store.pinRootProgress(domainId: domainId, pinRootId: root)
    }

    public func pinnableSize(root: String) async throws -> PinnableSizeResult {
        try await sizing.pinnableSize(root: root)
    }

    // MARK: - Commands (R2, R4)

    /// Executes the pending `pinRoot` / `unpinRoot` rows and acknowledges each one.
    ///
    /// A command carries confirmed intent — the surface put the pre-flight in front of the user
    /// before enqueueing it (SCR-0010) — so the warn threshold is not re-asked here. The **block**
    /// threshold still applies: it is not a confirmation the user can overrule, and a pin that
    /// would not fit is refused wherever it arrives from.
    ///
    /// Every command is acknowledged, including one that could not be carried out, because an
    /// un-acknowledged row is retried forever by a queue that has no way to learn better.
    @discardableResult
    public func drainCommands(limit: Int = StoreTuning.defaultPageSize) async throws
        -> [PinCommandOutcome]
    {
        let pending = try store.commandPage(
            domainId: domainId,
            // SCR-0020 R7 — this drain reads **its own two names**, never the whole queue.
            // `Command.name` decodes into `CommandName`, so one row carrying a name this build
            // does not know would throw for the entire page and stop pins draining because of
            // something a newer build enqueued for a different feature.
            names: [.pinRoot, .unpinRoot],
            states: [.pending],
            after: nil,
            limit: limit
        )
        var outcomes: [PinCommandOutcome] = []
        for command in pending {
            guard command.name == .pinRoot || command.name == .unpinRoot else { continue }
            guard let fileId = Self.fileId(fromPayload: command.payload) else {
                try acknowledge(command, state: .failed, note: "payload carries no fileId")
                continue
            }
            do {
                if command.name == .pinRoot {
                    let outcome = try await pinRoot(fileId: fileId, confirmation: .confirmed)
                    outcomes.append(
                        PinCommandOutcome(
                            commandId: command.id,
                            name: command.name,
                            fileId: fileId,
                            outcome: outcome
                        )
                    )
                    try acknowledge(
                        command,
                        state: outcome.didWrite ? .acknowledged : .failed,
                        note: Self.note(for: outcome)
                    )
                } else {
                    let cleared = try await unpinRoot(fileId: fileId)
                    outcomes.append(
                        PinCommandOutcome(
                            commandId: command.id,
                            name: command.name,
                            fileId: fileId
                        )
                    )
                    try acknowledge(
                        command,
                        state: .acknowledged,
                        note: "cleared \(cleared.removedMembers.count) members"
                    )
                }
            } catch {
                outcomes.append(
                    PinCommandOutcome(
                        commandId: command.id,
                        name: command.name,
                        fileId: fileId,
                        failure: String(describing: error)
                    )
                )
                try acknowledge(command, state: .failed, note: String(describing: error))
            }
        }
        return outcomes
    }

    private func acknowledge(_ command: Command, state: CommandState, note: String?) throws {
        guard let id = command.id else { return }
        try store.acknowledgeCommand(id: id, state: state, acknowledgement: note)
    }

    private static func note(for outcome: PinRootOutcome) -> String {
        switch outcome {
        case .pinned: return "pinned"
        case .alreadyPinned: return "already pinned"
        case .needsConfirmation: return "needs confirmation"
        case let .blocked(_, freeSpace): return "blocked: \(freeSpace) bytes free"
        }
    }

    /// The payload `HostIntent.pinRoot` writes. Parsed rather than pattern-matched, and a payload
    /// that does not carry one is a failed command rather than a crash.
    static func fileId(fromPayload payload: String) -> String? {
        guard let data = payload.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let fileId = object["fileId"] as? String,
            !fileId.isEmpty
        else { return nil }
        return fileId
    }
}
