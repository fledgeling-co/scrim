import Foundation
import Observation
import SyncStore

/// The object graph the SwiftUI shell reads (clause 26 — `AppMain` stays a thin shell).
///
/// It owns the retained progress observer, the throughput sampler and the refresh coordinator, and
/// it holds no authoritative state of its own: `refresh` rebuilds `state` from the shared store, the
/// freshly fetched domains and the retained progress, every time.
@MainActor
@Observable
public final class MenuBarModel {
    public private(set) var state = MenuBarViewState()

    private let data: MenuBarDataSource
    private let domainManager: DomainManaging
    private let quota: DriveQuotaProviding
    private let localBytes: LocalMaterializedBytesProviding
    private let pending: PendingSummaryReading
    private let attentionCopy: AttentionCopySupplying
    private let failureReasonFallback: String
    private let pauseController: PauseController
    private let dispatcher: CommandDispatcher?
    private let completeHoldSeconds: TimeInterval
    private let now: @Sendable () -> Date

    private var progressObserver: GlobalProgressObserver?
    private var sampler = ThroughputSampler()
    private var coordinator: RefreshCoordinator?
    private var progressSource: GlobalProgressProviding?
    private var failedPauseDomains: Set<String> = []

    public init(
        data: MenuBarDataSource,
        domainManager: DomainManaging,
        quota: DriveQuotaProviding,
        localBytes: LocalMaterializedBytesProviding,
        pending: PendingSummaryReading,
        attentionCopy: AttentionCopySupplying,
        failureReasonFallback: String,
        progressSource: GlobalProgressProviding? = nil,
        dispatcher: CommandDispatcher? = nil,
        completeHoldSeconds: TimeInterval = StatusDerivation.defaultCompleteHoldSeconds,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.data = data
        self.domainManager = domainManager
        self.quota = quota
        self.localBytes = localBytes
        self.pending = pending
        self.attentionCopy = attentionCopy
        self.failureReasonFallback = failureReasonFallback
        self.progressSource = progressSource
        self.dispatcher = dispatcher
        self.pauseController = PauseController(manager: domainManager)
        self.completeHoldSeconds = completeHoldSeconds
        self.now = now
    }

    /// Arms the refresh cadence: the unconditional poll plus the store's change notification as a
    /// hint. Throughput is KVO on the retained progress and is never polled.
    public func start(ticker: Ticking, storeObserver: StoreObserving?) {
        let coordinator = RefreshCoordinator(
            ticker: ticker,
            observer: storeObserver
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refresh() }
        }
        self.coordinator = coordinator
        coordinator.start()
        Task { await refresh() }
    }

    public func stop() {
        coordinator?.stop()
        coordinator = nil
    }

    /// Popover presentation forces a reread (clause 12).
    public func refreshNow() async {
        await refresh()
    }

    public func refresh() async {
        let now = self.now()
        let domains = (try? await domainManager.getDomains()) ?? []
        let accounts = (try? data.accounts()) ?? []
        var resolvedDomains = domains
        if resolvedDomains.isEmpty {
            for account in accounts where account.connectionState == .connected {
                resolvedDomains.append(
                    DomainSnapshot(
                        identifier: account.domainIdentifier,
                        displayName: account.email,
                        isDisconnected: false,
                        userEnabled: true,
                        hidden: false,
                        replicated: true
                    )
                )
            }
        }
        let links = AccountDomainMatching.match(accounts: accounts, domains: resolvedDomains)

        retainProgressIfNeeded(for: resolvedDomains.map(\.identifier.rawValue))
        let readouts = progressObserver?.readouts(at: now) ?? []
        let throughput = sampler.ingest(readouts, at: now)

        var inputs: [DomainInput] = []
        var rows: [TransferRow] = []
        var pinnedRoots: [PinnedRootRow] = []
        var errorRows: [ErrorRecord] = []
        var itemCounts: [String: Int] = [:]
        var activities: [String: DomainActivity] = [:]
        var truncated = false
        var totalItems = 0

        for domain in resolvedDomains {
            let identifier = domain.identifier
            // The shared store, the retained progress readouts and the view-model dictionaries are
            // all keyed by the raw string; only the domain layer speaks `DomainIdentifier`.
            let domainID = identifier.rawValue
            let domainErrors = (try? data.errors(domainID: domainID)) ?? []
            errorRows.append(contentsOf: domainErrors)

            let input = DomainInput(
                domain: domain,
                connectionState: links.connectionState(forDomain: identifier),
                // Three of the four failure classes are normal operation; only a fault turns the
                // status item.
                hasFaultRows: domainErrors.contains(where: \.isFault),
                pauseFailed: failedPauseDomains.contains(domainID),
                progress: readouts.filter { $0.domainID == domainID },
                lastCompletedAt: try? data.lastCompletedAt(domainID: domainID)
            )
            inputs.append(input)
            activities[domainID] = StatusDerivation.activity(
                for: input,
                now: now,
                completeHoldSeconds: completeHoldSeconds
            ).activity

            let count = (try? data.itemCount(domainID: domainID)) ?? 0
            itemCounts[domainID] = count
            totalItems += count

            for transfer in (try? data.transfers(domainID: domainID)) ?? [] {
                let name =
                    (try? data.itemName(domainID: domainID, fileID: transfer.fileId))
                    ?? transfer.fileId
                if let row = TransferRowMapping.row(for: transfer, name: name) {
                    rows.append(row)
                }
            }

            for occupancy in (try? data.pinOccupancy(domainID: domainID)) ?? [] {
                let name =
                    (try? data.itemName(domainID: domainID, fileID: occupancy.pinRootId))
                    ?? occupancy.pinRootId
                pinnedRoots.append(PinnedRootMapping.row(for: occupancy, name: name))
            }

            if let summary = try? pending.pendingSummary(domainID: domainID), summary.isTruncated {
                truncated = true
            }
        }

        let reasons = StoreMessageFailureReasoning(fallback: failureReasonFallback) {
            [errorRows] domain, file in
            errorRows.first(where: { $0.domainId == domain && $0.fileId == file })?.message
        }
        let groups = TransferGroups.group(rows: rows) { row in
            reasons.reason(
                for: Transfer(
                    domainId: row.domainID,
                    fileId: row.fileID,
                    direction: row.direction,
                    requestedVersion: ""
                )
            )
        }

        let pinnedTotal = PinnedRootMapping.total(of: pinnedRoots)
        let storage = resolvedDomains.first.map { domain in
            StorageViewModel.make(
                domainID: domain.identifier.rawValue,
                quota: quota,
                local: localBytes,
                now: now
            )
        }

        state = MenuBarViewState(
            status: StatusDerivation.status(
                for: inputs,
                now: now,
                completeHoldSeconds: completeHoldSeconds
            ),
            throughput: throughput,
            transfers: rows,
            failed: groups.needsAttention,
            pinnedRoots: pinnedRoots,
            storage: storage,
            accounts: MenuBarAccountsModel.rows(
                links: links,
                activities: activities,
                itemCounts: itemCounts,
                quota: quota
            ),
            attention: AttentionGrouping.groups(from: errorRows, copy: attentionCopy),
            header: TransferListHeader.make(
                rowCount: rows.count,
                pending: truncated
                    ? PendingSummary(count: rows.count, isTruncated: true, observedAt: now)
                    : nil
            ),
            lastCheckedAt: now,
            partialOutcome: state.partialOutcome,
            itemCountTotal: totalItems,
            keptOfflineFolders: pinnedTotal.folders,
            keptOfflineBytes: pinnedTotal.bytes
        )
    }

    // MARK: - Commands

    public func pause() async {
        await apply(await pauseController.pause(accounts: (try? data.accounts()) ?? []))
    }

    public func resume() async {
        await apply(await pauseController.resume(accounts: (try? data.accounts()) ?? []))
    }

    /// AC6 — the retry a partial outcome offers targets only the domains that failed.
    public func retryPartial() async {
        guard let outcome = state.partialOutcome else { return }
        await apply(
            await pauseController.retry(
                outcome.action,
                domainIDs: outcome.retryTargets,
                accounts: (try? data.accounts()) ?? []
            )
        )
    }

    /// Clause 11 — durable intent. The row is written whether or not the extension is running, and
    /// the UI reports accepted intent rather than a retryable failure. A store write that genuinely
    /// fails comes back **not accepted**, because the one thing this must never do is report an
    /// intent it did not record.
    @discardableResult
    public func dispatch(_ intent: HostIntent, domainID: String) async -> CommandAcceptance? {
        guard let dispatcher else { return nil }
        let acceptance: CommandAcceptance
        do {
            acceptance = try await dispatcher.dispatchAndWake(intent, domainID: domainID)
        } catch {
            acceptance = CommandAcceptance(
                commandID: nil,
                name: intent.commandName,
                domainID: domainID,
                wake: .unreachable(String(describing: error))
            )
        }
        await refresh()
        return acceptance
    }

    private func apply(_ outcome: PauseOutcome) async {
        failedPauseDomains = Set(outcome.retryTargets)
        state.partialOutcome = outcome.failures.isEmpty ? nil : outcome
        await refresh()
    }

    /// Clause 5 — one strong reference per domain per kind, held for the process lifetime. Rebuilt
    /// only when the domain set itself changes, never per refresh: a progress object replaced on
    /// every poll is a readout that never moves.
    private var retainedDomainIDs: [String] = []

    private func retainProgressIfNeeded(for domainIDs: [String]) {
        guard let progressSource else { return }
        guard progressObserver == nil || retainedDomainIDs != domainIDs else { return }
        retainedDomainIDs = domainIDs
        let observer = GlobalProgressObserver(domainIDs: domainIDs, provider: progressSource)
        observer.onChange { [weak self] in
            Task { @MainActor [weak self] in await self?.refresh() }
        }
        progressObserver = observer
        sampler.reset()
    }
}
