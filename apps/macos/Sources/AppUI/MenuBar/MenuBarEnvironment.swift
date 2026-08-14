import AppCore
import Foundation
import Observation
import SwiftUI
import SyncStore

/// The menu bar's object graph, assembled here so `AppMain` stays a thin shell and `swift build`
/// compiles the wiring (`docs/TESTING.md`).
///
/// Nothing in this type is authoritative. It opens the shared store read-only in the host role,
/// retains one `globalProgress` per domain per kind, and arms the refresh cadence: an unconditional
/// ~30s poll as the correctness path, the store's change notification as a hint, and popover
/// presentation as a forced reread.
@MainActor
@Observable
public final class MenuBarEnvironment {
    public let model: MenuBarModel
    /// Named so the popover can say why the numbers are missing rather than showing zeros.
    public let storeOpenFailure: String?

    @ObservationIgnored private let ticker = DispatchTicker()
    @ObservationIgnored private let storeObserver: StoreObserving?
    @ObservationIgnored private let hostStore: HostStore?

    /// `accountStore` has **no default**.
    ///
    /// It used to default to `InMemoryAccountRecordStore()`, which made an unwired app look
    /// perfectly healthy — the accounts section rendered, and everything in it evaporated at quit
    /// (SCR-0020). The type stays as a test double; only the default was the bug.
    public init(accountStore: AccountRecordStore) {
        let domainManager = FileProviderDomainManager()
        var openFailure: String?
        var store: HostStore?
        do {
            store = try HostStore.open(
                locator: AppGroupLocator(groupIdentifier: SharedIdentifiers.appGroup)
            )
        } catch {
            // An unsigned local build has no App Group container. That is a missing read, not a
            // reason to stop: sync runs in the extension either way (clause 2).
            openFailure = String(describing: error)
        }
        self.hostStore = store
        self.storeOpenFailure = openFailure
        self.storeObserver = store.map { SyncStoreObserver(store: $0.store) }

        let data: MenuBarDataSource =
            store.map { StoreMenuBarDataSource(store: $0, accountStore: accountStore) }
            ?? EmptyMenuBarDataSource()

        self.model = MenuBarModel(
            data: data,
            domainManager: domainManager,
            // The three reads SCR-0001 has not shipped. Each omits its figure rather than
            // inventing one.
            quota: UnavailableDriveQuota(),
            localBytes: UnavailableLocalMaterializedBytes(),
            pending: UnavailablePendingSummary(),
            attentionCopy: CauseAttentionCopy(),
            failureReasonFallback: MenuBarCopy.unknownFailureReason,
            progressSource: FileProviderProgressSource(manager: domainManager),
            dispatcher: store.map { CommandDispatcher(store: $0, waker: NoOpExtensionWaker()) }
        )
    }

    public func start() {
        model.start(ticker: ticker, storeObserver: storeObserver)
    }

    // Clause 2 — there is deliberately **no** termination hook. Quitting or force-quitting the host
    // must not stop, pause or degrade sync, so this app issues no `disconnect`, no domain mutation
    // and no teardown of anything the extension depends on. The store handle dies with the process,
    // which is all that closing it would have done.
}
