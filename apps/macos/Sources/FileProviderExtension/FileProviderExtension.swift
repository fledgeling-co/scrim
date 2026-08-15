import AppCore
import FileProvider
import Foundation
import SyncStore

/// R1 — the File Provider extension's principal class.
///
/// **It is deliberately thin.** SCR-0004 owns the domain lifecycle: whether a Finder sidebar entry
/// exists, what it is called, and what happens when it is removed. SCR-0005 gave it the one item
/// method it can serve — `enumerator(for:)` — and put the enumerators themselves in `AppCore`, so
/// `swift test` drives them against a recording Drive client and a temp store rather than needing a
/// registered domain.
///
/// Everything still unimplemented returns `NSFeatureUnsupportedError` rather than an empty
/// success. The difference matters: an empty result would be a claim about the user's data, and a
/// wrong one; an unsupported error is a claim about us.
public final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension,
    NSFileProviderCustomAction, NSFileProviderThumbnailing
{
    private let domain: NSFileProviderDomain
    /// Nil until an account can be resolved for this domain. Assembling it needs a durable
    /// account record — SCR-0002's `AccountRecordStore` is in-memory today — so the honest state
    /// here is "not yet", reported as `notAuthenticated` rather than as an empty Drive.
    private let services: EnumerationServices?
    /// SCR-0006 clause 0 — the whole of `fetchContents` lives in `AppCore` so `swift test` can
    /// drive it. Nil for the same reason `services` is: without a resolvable account there is no
    /// transport to fetch through.
    private let contentFetcher: ContentFetcher?
    /// Nil for the same reason `services` is. SCR-0007's three write callbacks forward here; with
    /// nothing assembled they report `notAuthenticated` rather than pretending a save worked.
    private let localChanges: LocalChangeCoordinator?
    /// SCR-0010 — the three fire-and-forget Finder actions. Injected so `swift test` can drive
    /// `performAction` against recording closures; the four UI-bearing actions are not in this
    /// struct and are therefore unreachable from this process by construction (AC12).
    private let actionHandlers: ActionHandlers
    /// SCR-0013 R17 — the search quota budget, held here rather than on an enumerator.
    ///
    /// The system hands out a fresh `NSFileProviderSearchEnumerator` per query string, so a budget
    /// owned by one would be a full budget again on every keystroke — which is the state it exists
    /// to prevent. One extension instance per domain makes this per-domain by construction.
    private let searchBudget = SearchBudgetKeeper()
    /// SCR-0012 R24 — the whole thumbnail path, in `AppCore`. Nil for the same reason `services`
    /// is: without a resolvable account there is no credential to fetch a `thumbnailLink` with.
    private let thumbnails: ThumbnailService?
    /// SCR-0020 R4 — the loops the extension owns, because they must run with the app quit.
    ///
    /// Held rather than fired and forgotten: a `Task` nobody retains is still running, but there
    /// would be nothing to cancel it with at `invalidate()`, and the system calls that "just
    /// before terminating your extension process".
    private let loops: ExtensionLoops?

    /// The system instantiates one of these **per registered domain** — that is what makes
    /// multi-account isolation a property of the platform rather than of our code, and why every
    /// sync-state write in the shared store is domain-scoped.
    ///
    /// SCR-0020 R3 — it now resolves the account record for this domain and assembles from it.
    /// With no record it keeps exactly the behaviour it had: every dependency nil and every
    /// callback answering `notAuthenticated`, which is a claim about us rather than a claim that
    /// the user's Drive is empty. It cannot throw and does not wait on a network; see
    /// `ExtensionAssembly.assemble(domain:)`.
    ///
    /// The assembly and the loop start are separated so `swift test` can drive the whole of this
    /// body against an injected store: `init(domain:)` needs an App Group container and a
    /// registered domain, and an SPM test process has neither. Starting the loops is the one line
    /// the tested path does not run, and it is deliberately the last thing to happen.
    public required convenience init(domain: NSFileProviderDomain) {
        self.init(domain: domain, assembled: ExtensionAssembly.assemble(domain: domain))
        loops?.start()
    }

    init(domain: NSFileProviderDomain, assembled: AssembledExtension?) {
        self.domain = domain
        self.services = assembled?.services
        self.contentFetcher = assembled?.contentFetcher
        self.localChanges = assembled?.localChanges
        self.thumbnails = assembled?.thumbnails
        self.actionHandlers =
            assembled.map {
                FileProviderExtension.handlers(
                    for: $0.services,
                    domain: domain,
                    pins: PinEnginePinClearing(engine: $0.pins)
                )
            }
            ?? FileProviderExtension.unavailableHandlers
        self.pinPreflightSource = assembled.map {
            PinPreflightServiceSource(
                sizing: PinnableSize(
                    domainId: $0.services.domainId,
                    store: $0.services.store,
                    client: $0.services.client
                )
            )
        }
        self.loops = assembled.map {
            ExtensionLoops(
                deltaLoop: $0.deltaLoop,
                commandDrain: $0.commandDrain,
                exportFormats: $0.exportFormats
            )
        }
        super.init()
        Self.sweepStagingDirectory(for: domain)
    }

    /// The injection point the app uses once it can resolve an account for the domain, and the
    /// one a test uses to drive the real principal class.
    ///
    /// `stagingDirectory` exists so SCR-0006's acceptance 10 can be asserted *through this class*
    /// rather than only against the sweeper: on a device the directory comes from
    /// `NSFileProviderManager.temporaryDirectoryURL()`, which needs a registered domain.
    ///
    /// `contentFetcher`, `localChanges` and `actionHandlers` arrived from three branches and are
    /// independent — the read path, the write path, and the Finder menu. Every parameter defaults,
    /// so each branch's existing call sites still compile.
    public init(
        domain: NSFileProviderDomain,
        services: EnumerationServices?,
        contentFetcher: ContentFetcher? = nil,
        localChanges: LocalChangeCoordinator? = nil,
        actionHandlers: ActionHandlers? = nil,
        thumbnails: ThumbnailService? = nil,
        stagingDirectory: (() throws -> URL)? = nil
    ) {
        self.domain = domain
        self.services = services
        self.contentFetcher = contentFetcher
        self.localChanges = localChanges
        self.thumbnails = thumbnails
        self.loops = nil
        self.actionHandlers =
            actionHandlers
            ?? services.map {
                // The fallback path: services supplied directly, which is the tests and the
                // FPUI-side construction. No assembled graph, so no `PinEngine` to clear with,
                // and a pinned target keeps reporting `keptOffline` blockers here.
                FileProviderExtension.handlers(for: $0, domain: domain, pins: nil)
            }
            ?? FileProviderExtension.unavailableHandlers
        // SCR-0019 R26 — vended only where an account is resolved, because the bounded listing it
        // performs needs the Drive client that comes with one. With no services the FPUI side's
        // own fallback applies and returns a store-only floor.
        self.pinPreflightSource = services.map { resolved in
            PinPreflightServiceSource(
                sizing: PinnableSize(
                    domainId: resolved.domainId,
                    store: resolved.store,
                    client: resolved.client
                )
            )
        }
        super.init()
        if let stagingDirectory {
            guard let directory = try? stagingDirectory() else { return }
            StagingSweeper.sweep(directory: directory)
        } else {
            Self.sweepStagingDirectory(for: domain)
        }
    }

    /// SCR-0020 AC3's read-only view of what `init(domain:)` assembled.
    ///
    /// Internal rather than public: the criterion is "these are non-nil with a matching record and
    /// nil without one", which is a statement about this class's own construction and not an API
    /// anything outside the gate should read.
    var assembledServices: EnumerationServices? { services }
    var assembledContentFetcher: ContentFetcher? { contentFetcher }
    var assembledLocalChanges: LocalChangeCoordinator? { localChanges }
    var assembledThumbnails: ThumbnailService? { thumbnails }

    /// SCR-0006 clause 12 — stranded staging files from a prior crash, swept at construction.
    ///
    /// A crash between the completion handler and the system's clone-and-unlink leaves the file
    /// behind and "the extension is then responsible for deleting that file" (L351–353). The
    /// predicate is an exclusive `flock`, not an age: see `StagingSweeper`.
    static func sweepStagingDirectory(for domain: NSFileProviderDomain) {
        guard
            let manager = NSFileProviderManager(for: domain),
            let directory = try? manager.temporaryDirectoryURL()
        else { return }
        StagingSweeper.sweep(directory: directory)
    }

    /// SCR-0019 R26 — the pre-flight service the FileProviderUI extension asks for its figures.
    ///
    /// Vended here because the listing that turns a floor into a total needs the Drive client, and
    /// that lives in this process. A view service that made its own Drive call would duplicate the
    /// quota accounting and the backoff SCR-0005 owns.
    ///
    /// Held as a stored property rather than built per call: the source owns the XPC listener, and
    /// a listener that goes out of scope takes its endpoint with it — the failure being a
    /// connection that simply never arrives.
    private let pinPreflightSource: PinPreflightServiceSource?

    public func supportedServiceSources(
        for itemIdentifier: NSFileProviderItemIdentifier,
        completionHandler: @escaping ([NSFileProviderServiceSource]?, Error?) -> Void
    ) -> Progress {
        completionHandler(pinPreflightSource.map { [$0] } ?? [], nil)
        let progress = Progress(parent: nil, userInfo: nil)
        progress.totalUnitCount = 1
        progress.completedUnitCount = 1
        return progress
    }

    /// Called "just before terminating your extension process" — which is also why the host's
    /// `purgeDomain` writes its tombstone *before* `removeDomain` rather than trusting that
    /// completion to mean this instance has gone.
    ///
    /// SCR-0020 R4 — it now stops the loops this instance started. A delta tick or a drain pass
    /// still running through a teardown is a write racing the host's purge.
    public func invalidate() { loops?.cancel() }

    // MARK: - Item behaviour (SCR-0005 / SCR-0006 / SCR-0007)

    public func item(
        for identifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        completionHandler(nil, Self.notImplemented)
        return Progress()
    }

    /// SCR-0006 clause 1 — a non-nullable `Progress`, returned before the transfer completes.
    ///
    /// The adapter is thin on purpose: it forwards `isSystemRequest` (documented as valid on
    /// exactly this method, `NSFileProviderRequest.h` L19–38) and the completion handler, and
    /// makes no decision of its own. With no fetcher assembled the honest answer is
    /// `notAuthenticated` — one of the four outcomes the system presents and stops on — rather
    /// than a transient error it would retry forever with nothing to show for it.
    public func fetchContents(
        for itemIdentifier: NSFileProviderItemIdentifier,
        version requestedVersion: NSFileProviderItemVersion?,
        request: NSFileProviderRequest,
        completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        guard let contentFetcher else {
            completionHandler(nil, nil, Self.notAuthenticated)
            let progress = Progress(parent: nil, userInfo: nil)
            progress.totalUnitCount = 1
            progress.completedUnitCount = 1
            return progress
        }
        return contentFetcher.fetch(
            itemIdentifier: itemIdentifier,
            requestedVersion: requestedVersion,
            isSystemRequest: request.isSystemRequest,
            completionHandler: completionHandler
        )
    }

    public func createItem(
        basedOn itemTemplate: NSFileProviderItem,
        fields: NSFileProviderItemFields,
        contents url: URL?,
        options: NSFileProviderCreateItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (
            NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?
        ) -> Void
    ) -> Progress {
        guard let localChanges else {
            completionHandler(nil, [], false, Self.notAuthenticated)
            return Progress()
        }
        return localChanges.createItem(
            basedOn: itemTemplate,
            fields: fields,
            contents: url,
            options: options,
            completionHandler: completionHandler
        )
    }

    public func modifyItem(
        _ item: NSFileProviderItem,
        baseVersion version: NSFileProviderItemVersion,
        changedFields: NSFileProviderItemFields,
        contents newContents: URL?,
        options: NSFileProviderModifyItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (
            NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?
        ) -> Void
    ) -> Progress {
        guard let localChanges else {
            completionHandler(nil, [], false, Self.notAuthenticated)
            return Progress()
        }
        return localChanges.modifyItem(
            item,
            baseVersion: version,
            changedFields: changedFields,
            contents: newContents,
            options: options,
            completionHandler: completionHandler
        )
    }

    public func deleteItem(
        identifier: NSFileProviderItemIdentifier,
        baseVersion version: NSFileProviderItemVersion,
        options: NSFileProviderDeleteItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (Error?) -> Void
    ) -> Progress {
        guard let localChanges else {
            completionHandler(Self.notAuthenticated)
            return Progress()
        }
        return localChanges.deleteItem(
            identifier: identifier,
            baseVersion: version,
            options: options,
            completionHandler: completionHandler
        )
    }

    /// SCR-0005 clause 1 — the four enumerator kinds, resolved by `EnumeratorFactory`.
    ///
    /// With no services assembled this throws `notAuthenticated` rather than returning an
    /// enumerator that reports nothing: an empty enumeration tells Finder the account's Drive is
    /// empty, which is a claim about the user's data.
    public func enumerator(
        for containerItemIdentifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest
    ) throws -> NSFileProviderEnumerator {
        guard let services else { throw Self.notAuthenticated }
        return try EnumeratorFactory.make(for: containerItemIdentifier, services: services)
    }

    // MARK: - SCR-0014 R22 — the import a rebuild performs

    /// `importDidFinishWithCompletionHandler:` (`NSFileProviderReplicatedExtension.h:895`).
    ///
    /// SCR-0014's rebuild ends by asking the system to take a preserved directory back into a
    /// freshly created domain. "At the end of an import the
    /// `-[NSFileProviderExtension importDidFinishWithCompletionHandler:]` method will be called"
    /// (`:882`), and that call is the extension's only signal that the import is over — which is
    /// what step (i) waits for before clearing the rebuild marker and reconnecting.
    ///
    /// It completes immediately because there is nothing to flush: this build's item behaviour is
    /// SCR-0005/0006/0007's and does not exist yet. Not implementing it at all would leave the
    /// system waiting on a method that is never called.
    public func importDidFinish(completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    // MARK: - Finder custom actions (SCR-0010)

    /// R19 — the completion handler runs **exactly once on every path**, including the early
    /// error returns and a cancelled progress, and the dispatch itself lives in `AppCore` so the
    /// count is assertable without a registered domain.
    ///
    /// R20 — nothing here blocks on network I/O. The handlers enqueue durable work and return;
    /// long-running work reports through the existing progress and error surfaces rather than by
    /// holding this handler open.
    public func performAction(
        identifier actionIdentifier: NSFileProviderExtensionActionIdentifier,
        onItemsWithIdentifiers itemIdentifiers: [NSFileProviderItemIdentifier],
        completionHandler: @escaping (Error?) -> Void
    ) -> Progress {
        // `completionHandler` arrives non-`Sendable` from the ObjC header; the latch that owns it
        // calls it at most once and does not move it across a boundary the header does not
        // already permit.
        let sendable = UncheckedSendable(completionHandler)
        return CustomActionRouter.perform(
            identifier: actionIdentifier.rawValue,
            onItemsWithIdentifiers: itemIdentifiers,
            handlers: actionHandlers,
            completionHandler: { sendable.value($0) }
        )
    }

    /// The composition root for the three fire-and-forget actions.
    ///
    /// Retry's *executor* is SCR-0007's, so this enqueues the same host-legal `retryTransfer` row
    /// SCR-0007 already reads rather than growing a second retry implementation. Eviction is
    /// SCR-0016's engine, assembled here with the domain's own manager-backed seams: `evictItem`,
    /// the materialized-set enumerator, and the URL → identifier translation clause 4's unwrap
    /// needs.
    ///
    /// **The pin clear (clause 11) is wired when there is one to wire.** It was not, for a real
    /// reason: assembling SCR-0019's `PinEngine` needs the Drive client and the pre-flight sizing,
    /// which this path did not have, so Free Up Space on a pinned folder reported every descendant
    /// as a `keptOffline` blocker. That was the honest report and it was not the criterion — clause
    /// 11 asks for clear, then evict, in that order and to completion, because a pin still in force
    /// makes every descendant non-evictable and the report meaningless. Since SCR-0020 the real
    /// path has an assembled `PinEngine`, so it passes one; the fallback path (services supplied
    /// directly, which is the tests) passes nil and keeps the old blocker report.
    static func handlers(
        for services: EnumerationServices,
        domain: NSFileProviderDomain,
        // No default. A defaulted `nil` here is how clause 11 stayed unwired without anybody
        // noticing: the production call site would compile unchanged after someone removed the
        // argument. Making every caller state its answer means the only way back to an unwired
        // Finder action is to write `pins: nil` on purpose.
        pins: PinClearing?
    ) -> ActionHandlers {
        let store = services.store
        let domainId = services.domainId
        let pasteboard = GeneralPasteboard()
        let eviction = EvictionEntryPoints(
            domainId: domainId,
            engine: EvictionEngine(
                domainId: domainId,
                domainIdentifier: services.domainIdentifier,
                store: store,
                evictor: FileProviderEvictor(domain: domain),
                observer: FileProviderMaterializedSet(
                    domain: domain,
                    domainIdentifier: services.domainIdentifier
                ),
                resolver: FileProviderUserVisibleFiles(
                    domainIdentifier: services.domainIdentifier
                ),
                pins: pins
            ),
            store: store
        )

        return ActionHandlers(
            freeUpSpace: { identifiers, completion in
                // Clause 9 — the completion reports only that the run *started*. The outcome is a
                // row in the shared store and reaches the user through the host.
                eviction.performFreeUpSpace(
                    itemIdentifiers: identifiers.map(\.rawValue),
                    completion: completion
                )
            },
            retryFailed: { identifiers, completion in
                do {
                    for identifier in identifiers {
                        guard let parsed = DriveItemIdentifier(rawValue: identifier.rawValue)
                        else { continue }
                        try store.enqueue(
                            Command(
                                domainId: domainId,
                                name: .retryTransfer,
                                payload: retryPayload(fileId: parsed.fileId)
                            )
                        )
                    }
                    completion(nil)
                } catch {
                    completion(error)
                }
            },
            copyDriveLink: { identifiers, completion in
                switch DriveLinkAction.resolve(identifiers, domainId: domainId, in: store) {
                case let .success(resolved):
                    guard pasteboard.write(resolved.url.absoluteString) else {
                        // R22 — a fire-and-forget action has no user-visible error channel of its
                        // own: its only output is an `NSError?` the system may or may not present,
                        // and the header documents neither way. So the failure is recorded where
                        // the menu bar and the diagnostics surfaces already read from. If the host
                        // is quit the row waits, which is honest. The pasteboard is left as it
                        // was — never cleared, because clearing is a mutation and AC16 asserts
                        // one did not happen.
                        record(
                            store: store,
                            domainId: domainId,
                            message:
                                "macOS would not let Scrim copy the Drive link for “\(resolved.itemName)”."
                        )
                        completion(pasteboardRefused(resolved.itemName))
                        return
                    }
                    completion(nil)
                case let .failure(failure):
                    record(store: store, domainId: domainId, message: failure.description)
                    completion(failure as NSError)
                }
            }
        )
    }

    /// Before an account is resolved there is nothing to act on, and every action says so rather
    /// than reporting a success it did not achieve.
    private static let unavailableHandlers = ActionHandlers(
        freeUpSpace: { _, completion in completion(notAuthenticated) },
        retryFailed: { _, completion in completion(notAuthenticated) },
        copyDriveLink: { _, completion in completion(notAuthenticated) }
    )

    private static func retryPayload(fileId: String) -> String {
        let escaped = fileId.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "{\"fileId\":\"\(escaped)\"}"
    }

    private static func record(store: ExtensionStoring, domainId: String, message: String) {
        // A failure to record a failure is not worth propagating over the failure itself.
        _ = try? store.recordError(
            domainId: domainId,
            errorClass: .remoteRejected,
            fileId: nil,
            message: message
        )
    }

    // MARK: - Thumbnails (SCR-0012)

    /// R1 — `NSFileProviderThumbnailing`, with **no `@available` gate**: the availability macro is
    /// `FILEPROVIDER_API_AVAILABILITY_V3_IOS` = `API_AVAILABLE(macos(11.0), ios(16.0))`, below the
    /// 14.0 deployment target in `project.yml`.
    ///
    /// R24 — this forwards four parameters and forwards results back. There is **no branch here on
    /// HTTP status, size, host, cache state or concurrency**; `ThumbnailSourceScanTests` asserts
    /// that over the source, with a positive control that the scan read the file.
    ///
    /// **`requestedSize` is accepted and discarded, and this is the one named site where a future
    /// documented size parameter would land.** No Drive parameter requests a thumbnail at a chosen
    /// size, so R3a fetches the link unmodified; keying a cache or a URL on the size would fragment
    /// it by a value Finder chooses and we cannot influence, every entry holding identical bytes.
    public func fetchThumbnails(
        for itemIdentifiers: [NSFileProviderItemIdentifier],
        requestedSize size: CGSize,
        perThumbnailCompletionHandler: @escaping (
            NSFileProviderItemIdentifier, Data?, Error?
        ) -> Void,
        completionHandler: @escaping (Error?) -> Void
    ) -> Progress {
        _ = size
        let perThumbnail = UncheckedSendable(perThumbnailCompletionHandler)
        let completion = UncheckedSendable(completionHandler)
        guard let thumbnails else {
            completion.value(Self.notAuthenticated)
            let progress = Progress(parent: nil, userInfo: nil)
            progress.totalUnitCount = Int64(itemIdentifiers.count)
            return progress
        }
        return thumbnails.fetchThumbnails(
            for: itemIdentifiers.map(\.rawValue),
            perThumbnail: { identifier, data, error in
                perThumbnail.value(NSFileProviderItemIdentifier(identifier), data, error)
            },
            completion: { error in completion.value(error) }
        )
    }

    private static func unavailable(_ name: String) -> NSError {        NSError(
            domain: NSCocoaErrorDomain,
            code: NSFeatureUnsupportedError,
            userInfo: [
                NSLocalizedDescriptionKey: "\(name) is not available in this Scrim build yet."
            ]
        )
    }

    private static func pasteboardRefused(_ itemName: String) -> NSError {
        NSError(
            domain: NSCocoaErrorDomain,
            code: NSFeatureUnsupportedError,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "macOS would not let Scrim copy the Drive link for “\(itemName)”."
            ]
        )
    }

    /// Named once, so a reader sees a single deliberate decision rather than six coincidences.
    private static let notImplemented = NSError(
        domain: NSCocoaErrorDomain,
        code: NSFeatureUnsupportedError,
        userInfo: [
            NSLocalizedDescriptionKey:
                "This Scrim build registers Finder locations but does not sync their contents yet."
        ]
    )

    private static let notAuthenticated = NSError(
        domain: NSFileProviderErrorDomain,
        code: NSFileProviderError.notAuthenticated.rawValue,
        userInfo: [
            NSLocalizedDescriptionKey:
                "Scrim has no signed-in account for this location yet."
        ]
    )
}

/// Carries a completion handler the ObjC header hands over without a `Sendable` annotation.
///
/// The handler is called at most once, by the latch that owns it, and is not stored beyond the
/// call — this states that rather than making the whole dispatch non-concurrent to satisfy a
/// nullability annotation the framework simply does not carry.
struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// SCR-0013 R1 and R2 — search, on macOS 26 and above only.
///
/// The conformance is declared on an availability-gated extension rather than on the class, so the
/// Swift runtime does not report it below macOS 26, the protocol is weak-linked, and no search
/// symbol is touched at launch on the macOS 14 target the rest of the product ships to.
///
/// **Conformance is not the opt-in.** `NSFileProviderDomain.supportsStringSearchRequest` defaults
/// to NO, and a domain registered without it is never asked for results — with no error anywhere.
/// SCR-0004's domain factory sets it at first `add`; that is the other half of this feature, and
/// the only half a device can observe.
@available(macOS 26.0, *)
extension FileProviderExtension: NSFileProviderSearching {
    /// R4 — returns immediately with an enumerator and performs no network work.
    ///
    /// Nothing here is `async` and nothing here touches Drive: the request is stored on a session
    /// that does its first work when the system asks for a page, and even then only after A3's
    /// debounce. A query the user is still typing is invalidated before it costs anything.
    public func searchEnumerator(
        for request: NSFileProviderStringSearchRequest
    ) -> NSFileProviderSearchEnumerator {
        guard let services else { return UnauthenticatedSearchEnumerator() }
        return DriveSearchEnumerator(
            session: SearchSession(
                request: SearchRequest(
                    query: request.query,
                    desiredNumberOfResults: request.desiredNumberOfResults
                ),
                domainId: services.domainId,
                domainIdentifier: services.domainIdentifier,
                store: services.store,
                client: services.client,
                budget: searchBudget,
                counters: StoreSearchCounters(
                    domainId: services.domainId,
                    store: services.store
                )
            )
        )
    }
}
