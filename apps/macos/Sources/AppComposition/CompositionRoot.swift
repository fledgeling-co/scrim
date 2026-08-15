import AppCore
import AppKit
import Foundation
import SyncStore

/// SCR-0020 — the host's composition root, and the one place its object graph is built.
///
/// **Why this is a package target and not `AppMain`.** `Package.swift` has no `AppMain` target at
/// all, so `swift build` never compiles `App.swift` and `swift test` can never reach it —
/// `App.swift` says as much in its own header. Putting the file that makes nineteen merged items
/// reachable outside the only gate this project runs would be the same shape as the defect this
/// item exists to fix. `AppUI` was moved into the package for this reason by SCR-0002; this
/// follows it.
///
/// ## The composition marker
///
/// A type that is **composed** — built once, held for the life of a process, and reached from one
/// of the two roots — carries a `- Composition:` line in its own doc comment naming which root
/// owns it: `host` here, or `extension` for `FileProviderExtension.init(domain:)`. AC1's
/// reachability test discovers that set from the sources and asserts every member of it is in an
/// inventory built from the **real objects** these roots construct. That is deliberately not a
/// grep for `Type(`: grepping is what found this defect and is defeated by the first factory
/// anybody writes.
public enum HostComposition {
    /// Whether the host has a usable graph. An unsigned local build has no App Group container,
    /// which is a real and supported state (`MenuBarEnvironment` has handled it since SCR-0008) —
    /// but it is reported by name rather than papered over.
    public enum Outcome: Sendable {
        case ready(HostGraph)
        case unavailable(reason: String)

        /// The record store the auth surface is given either way.
        ///
        /// The `unavailable` arm hands back a store that **throws by name**, never an
        /// `InMemoryAccountRecordStore`. An in-memory default is precisely the bug this item
        /// removes: it makes an unwired app compile, run and look fine while every account it
        /// records evaporates at quit.
        public var accountRecords: AccountRecordStore {
            switch self {
            case let .ready(graph): return graph.accountRecords
            case let .unavailable(reason): return UnavailableAccountRecordStore(reason: reason)
            }
        }

        /// R5's hook, resolved here rather than at the call site.
        ///
        /// `App.swift`'s `ScrimApp` is main-actor isolated, so a closure written there that read
        /// this property back would be reaching into main-actor state from a `@Sendable` context —
        /// a warning today and an error under the Swift 6 language mode. Resolving it once, where
        /// the graph already is, captures the graph and nothing else.
        public var onSignedIn: @Sendable (AccountRecord) async -> Void {
            guard case let .ready(graph) = self else { return { _ in } }
            return { record in await graph.registerDomain(for: record.accountID) }
        }
    }

    /// Never throws. `App.swift` is a `@main` struct whose stored properties are initialised
    /// before anything can catch.
    public static func attempt(
        locator: AppGroupLocating = AppGroupLocator(groupIdentifier: SharedIdentifiers.appGroup),
        credentials: CredentialStore = KeychainCredentialStore(),
        domainManager: DomainManaging = FileProviderDomainManager(),
        domainChangeCentre: DomainChangeObserving = FileProviderDomainChangeCentre(),
        // SCR-0018 AC9 is device-only: nothing under `swift test` can make the real framework
        // restart a throttled domain. Injected rather than derived from `domainManager` because
        // that one is a protocol and the shipping signaller needs the concrete
        // `FileProviderDomainManager` — deriving it would force every test double to be the real
        // type, which is the opposite of why the protocol exists.
        recoverySignaller: RecoverySignalling = FileProviderRecoverySignaller(
            manager: FileProviderDomainManager()
        ),
        log: AuthLog = AuthLog(sink: OSLogSink())
    ) -> Outcome {
        do {
            return .ready(
                try build(
                    locator: locator,
                    credentials: credentials,
                    domainManager: domainManager,
                    domainChangeCentre: domainChangeCentre,
                    recoverySignaller: recoverySignaller,
                    log: log
                )
            )
        } catch {
            return .unavailable(reason: String(describing: error))
        }
    }

    /// The graph itself. It takes a locator so `swift test` can build the real root over a temp
    /// directory — AC1's "the root must be constructible without a signed build" is a design
    /// constraint on this signature, not a property of the test.
    public static func build(
        locator: AppGroupLocating,
        credentials: CredentialStore = KeychainCredentialStore(),
        domainManager: DomainManaging = FileProviderDomainManager(),
        domainChangeCentre: DomainChangeObserving = FileProviderDomainChangeCentre(),
        // SCR-0018 AC9 is device-only: nothing under `swift test` can make the real framework
        // restart a throttled domain. Injected rather than derived from `domainManager`, because
        // that one is a protocol and the shipping signaller needs the concrete
        // `FileProviderDomainManager` — deriving it would force every test double to be the real
        // type, which is the opposite of why the protocol exists.
        recoverySignaller: RecoverySignalling = FileProviderRecoverySignaller(
            manager: FileProviderDomainManager()
        ),
        log: AuthLog = AuthLog(sink: OSLogSink())
    ) throws -> HostGraph {
        let store = try HostStore.open(locator: locator)
        let accountRecords = StoreAccountRecords(reader: store, writer: store)

        // R6 — the purge handed to `DomainCoordinator` is the composite over **every registered
        // purge**, and the registry is the list rather than the constructor call. SCR-0012's own
        // report is explicit that passing the store alone leaves a directory of legible
        // renderings of a removed account's private documents on disk; AC4 asserts this set by
        // identity, because a count check passes forever at two.
        let registered: [RegisteredPurge] = [
            RegisteredPurge(name: "syncStore", purge: store),
            RegisteredPurge(
                name: "thumbnailCache",
                purge: DiskThumbnailCache(location: locator)
            ),
        ]
        let domainPurge = CompositeDomainPurge(registered.map(\.purge))

        let domains = DomainCoordinator(
            manager: domainManager,
            records: accountRecords,
            credentials: credentials,
            purge: domainPurge,
            log: log
        )
        // SCR-0018 R- — the host owns this because the signal is host to system: telling the
        // system a cause has cleared is `NSFileProviderManager`'s job, and the extension is the
        // process that *causes* the clear rather than the one that can announce it. It was
        // constructed nowhere, so a resolved condition dropped out of the menu bar without the
        // working set ever being signalled, and the system went on treating the domain as it had
        // been left.
        let recovery = RecoveryCoordinator(
            signaller: recoverySignaller
        )
        // SCR-0004 — notices a domain disappearing underneath the app: a person removing the
        // location in Finder, or the system dropping it. Host role, because `getDomains()` is a
        // host call and the account records it has to be reconciled against are host-owned.
        //
        // `reconcileOnLaunch` is the reaction despite its name, which is narrower than what it
        // does: it re-reads the domain list and the account list, computes the difference and
        // applies it. That makes it convergent and safe to call on every change — once the two
        // agree it produces no actions, so the change it may itself cause cannot loop.
        let domainObserver = DomainObserver(
            manager: domainManager,
            notifications: domainChangeCentre,
            log: log
        ) { [domains] _ in
            _ = try? await domains.reconcileOnLaunch()
        }
        let orphanSweep = LaunchOrphanSweep(
            manager: domainManager,
            records: accountRecords,
            coordinator: domains
        )

        return HostGraph(
            store: store,
            accountRecords: accountRecords,
            registeredPurges: registered,
            domainPurge: domainPurge,
            domainManager: domainManager,
            domains: domains,
            orphanSweep: orphanSweep,
            recovery: recovery,
            domainObserver: domainObserver,
            log: log
        )
    }
}

/// One purge in R6's registered set, named so a failure says which store refused rather than
/// which array index did.
public struct RegisteredPurge: Sendable {
    public let name: String
    public let purge: DomainPurging

    public init(name: String, purge: DomainPurging) {
        self.name = name
        self.purge = purge
    }
}

/// The host's object graph.
///
/// `@unchecked Sendable` for the reason `EnumerationServices` and `LocalChangeServices` are: every
/// member is an actor, a `Sendable` value, or a class whose own concurrency is handled internally
/// (`HostStore` wraps `SyncStore`, which locks around its pool). The graph is built once and read
/// from wherever the app happens to be; making it non-`Sendable` would push the problem into every
/// call site rather than solving it.
public struct HostGraph: @unchecked Sendable {
    public let store: HostStore
    public let accountRecords: StoreAccountRecords
    public let registeredPurges: [RegisteredPurge]
    public let domainPurge: CompositeDomainPurge
    public let domainManager: DomainManaging
    public let domains: DomainCoordinator
    public let orphanSweep: LaunchOrphanSweep
    public let recovery: RecoveryCoordinator
    public let domainObserver: DomainObserver
    public let log: AuthLog

    /// The composed coordinators this root actually constructed, taken from the objects rather
    /// than from a list of literals — a literal here could name something that was never built,
    /// which is the failure AC1 exists to catch.
    public var inventory: Set<String> {
        [
            String(describing: type(of: domains)),
            String(describing: type(of: orphanSweep)),
            String(describing: type(of: recovery)),
            String(describing: type(of: domainObserver)),
        ]
    }

    /// R7/R8 — what runs once at launch.
    ///
    /// Reconciliation is SCR-0004's and is already isolated per account: one account's failed
    /// `add` never stops another's, and a failure leaves a repair row rather than throwing here.
    public func runLaunchTasks() async {
        do {
            try await domains.reconcileOnLaunch()
        } catch {
            log.error("launch reconciliation could not read the domain list", error: error)
        }
        await observeRecoveries()
        // Starting the observer performs its own first `getDomains` and then registers for
        // changes, so it is started after reconciliation rather than before: the first fetch would
        // otherwise race the reconcile that is about to change the very list it is reading.
        _ = try? await domainObserver.start()
    }

    /// SCR-0018 — feed each domain's current cause set to the recovery coordinator, so a condition
    /// that has cleared is signalled to the system.
    ///
    /// Constructing the coordinator is not the same as driving it, and a graph that built one and
    /// never called it would satisfy the reachability gate while changing nothing — the gate
    /// answers "is it constructed", which is a weaker question than "does it run". This is the
    /// caller.
    ///
    /// A read per launch rather than a loop: the coordinator only ever acts on a *transition*, and
    /// the interesting transition is the one that happened while the app was not looking. The
    /// menu bar's own refresh already re-reads error rows for display, so a second timer here
    /// would duplicate that read to notice the same thing later.
    public func observeRecoveries() async {
        let errors = ErrorRowStore(store: store)
        let accounts = (try? accountRecords.allRecords()) ?? []
        for account in accounts {
            let domainID = account.domainIdentifier.rawValue
            let causes = Set(errors.failures(domainID: domainID).map(\.cause))
            await recovery.observe(causes: causes, domainID: domainID)
        }
    }

    /// R5 — signing in adds a domain. `AuthCoordinator` has already written the record by the
    /// time this runs, which is what `registerDomain(for:)` reads.
    public func registerDomain(for accountID: String) async {
        do {
            try await domains.registerDomain(for: accountID)
        } catch {
            log.error("could not register a Finder location for \(accountID)", error: error)
        }
    }

    /// R8 — "Open in Finder".
    ///
    /// The URL comes from `NSFileProviderManager.getUserVisibleURL`, which is the only way to
    /// learn where the system put a domain's replica; constructing a path would be a guess about
    /// a location Apple does not document. With no account, or no registered domain, nothing
    /// opens — which is honest, and is the state the menu bar's signed-out surface already draws.
    public func revealInFinder() async {
        guard
            let record = try? accountRecords.allRecords().first,
            let url = try? await FinderLocation.userVisibleURL(for: record.domainIdentifier)
        else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// R9 — **termination disconnects nothing, removes nothing and mutates no domain.**
    ///
    /// There is deliberately **no termination member on this type at all**, and that is the
    /// stronger form of the requirement rather than an omission. SCR-0008 clause 2 already bans a
    /// termination hook by name across `Sources/`, so a method here — even an empty one — would
    /// be the place a future `disconnect` "for tidiness at quit" gets added, and would stop sync
    /// for a user who merely closed a menu-bar app. AC6 asserts the absence two ways: a recording
    /// `DomainManaging` sees no call across the whole life of a built graph, and a source scan
    /// covers this module.
    ///
    /// The store handle dies with the process, which is all closing it would have done.
}

/// The account store handed to the auth surface when the shared container could not be opened.
///
/// Every call fails with the reason. That is the whole point: `AuthEnvironment` and
/// `MenuBarEnvironment` used to **default** this parameter to `InMemoryAccountRecordStore()`, so
/// an app wired to nothing signed in, showed a connected account, and forgot it at quit. A store
/// that says why it cannot work is worse to use and enormously better to have.
public struct UnavailableAccountRecordStore: AccountRecordStore {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }

    public struct Unavailable: Error, CustomStringConvertible {
        public let reason: String
        public var description: String {
            "Scrim could not open its shared container, so accounts cannot be read or saved: \(reason)"
        }
    }

    public func record(for account: String) throws -> AccountRecord? {
        throw Unavailable(reason: reason)
    }
    public func allRecords() throws -> [AccountRecord] { throw Unavailable(reason: reason) }
    public func upsert(_ record: AccountRecord) throws { throw Unavailable(reason: reason) }
    public func delete(account: String) throws { throw Unavailable(reason: reason) }
    public func clearReauthorization(account: String) throws { throw Unavailable(reason: reason) }
}
