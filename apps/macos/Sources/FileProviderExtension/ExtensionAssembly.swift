import AppCore
import FileProvider
import Foundation
import SyncStore

/// SCR-0020 R3/R4 — everything `FileProviderExtension.init(domain:)` builds once it can resolve
/// an account for its domain.
///
/// **This is the half of the composition root that lives in the other process.** The host's root
/// is `AppComposition.HostComposition`; nothing it builds is reachable from here, because a File
/// Provider extension is a separate process with its own address space. The two meet at the
/// shared store, which is exactly why SCR-0020's first commit had to make the account record
/// durable before any of this could be assembled at all.
///
/// It is a free function over injectable inputs rather than work inside the initialiser so that
/// `swift test` can drive it: `init(domain:)` needs an App Group container and a registered
/// domain, and an SPM test process has neither.
public struct AssembledExtension {
    public let services: EnumerationServices
    public let contentFetcher: ContentFetcher
    public let localChanges: LocalChangeCoordinator
    public let thumbnails: ThumbnailService
    public let deltaLoop: DeltaLoop
    public let commandDrain: CommandDrain
    /// SCR-0011 clause 16's other half. The catalogue the enumerator reads is empty until
    /// `about.get` has answered, and nothing ever asked it — so every Workspace item enumerated
    /// as unexportable and Export Copy could not appear.
    public let exportFormats: ExportFormatRefresh
    /// SCR-0016 clause 11 needs a pin clearer on the **Finder action** path, which builds its own
    /// eviction engine in `FileProviderExtension.handlers`. Carried here so that engine can have
    /// one without assembling a second `PinEngine` — two would be two things holding the same
    /// commitment, and clause 11 turns on the clear having completed before the first evict.
    public let pins: PinEngine
    /// The long-lived coordinators this assembly constructed, by the type name of the **object**
    /// rather than a literal — SCR-0020 AC1 compares this against the types the sources declare
    /// as composed, and a hand-written string here could claim something that was never built.
    public var inventory: Set<String> {
        [
            String(describing: type(of: deltaLoop)),
            String(describing: type(of: thumbnails)),
            String(describing: type(of: commandDrain)),
        ]
    }
}

public enum ExtensionAssembly {
    /// The production path: open the extension-role store, resolve this domain's account, and
    /// build the graph. Returns `nil` on every failure, which is R3's fallback — the extension
    /// then reports `notAuthenticated` exactly as it does today rather than an empty Drive.
    ///
    /// **Nothing here throws and nothing waits on a network.** The system calls `init(domain:)`
    /// and an initialiser that threw would take the extension process down on a machine whose
    /// only fault is that nobody has signed in yet. The store open does perform local I/O — it
    /// runs migrations under an advisory file lock — and there is no way around that: the record
    /// this reads is the reason the extension exists in a signed-in state at all.
    public static func assemble(domain: NSFileProviderDomain) -> AssembledExtension? {
        guard
            let store = try? ExtensionStore.open(
                locator: AppGroupLocator(groupIdentifier: SharedIdentifiers.appGroup)
            ),
            let containerURL = FileRefreshLock.appGroupContainerURL()
        else { return nil }
        guard case let .success(clientID) = ClientID.fromBundle(.main) else {
            // R2's named state, arriving in the extension. A build with no client id cannot
            // refresh a token, so there is no honest graph to assemble — and `notAuthenticated`
            // is the right report, because the account genuinely cannot be used.
            store.close()
            return nil
        }
        let clientSecret = ClientID.secretFromBundle(.main)
        guard
            let assembled = assemble(
                domain: domain,
                store: store,
                clientID: clientID,
                clientSecret: clientSecret,
                containerURL: containerURL
            )
        else {
            store.close()
            return nil
        }
        return assembled
    }

    /// The injectable form, which is what the SPM lane drives.
    ///
    /// `domainId` and `domainIdentifier` are both the domain's own raw identifier in production:
    /// `HostStore.purgeDomain` is called with `DomainIdentifier.rawValue`, so that string is what
    /// every domain-scoped row is keyed on. They stay two parameters because the enumerators use
    /// them for different things and the tests give them different values.
    public static func assemble(
        domain: NSFileProviderDomain,
        store: ExtensionStore,
        clientID: String,
        clientSecret: String? = nil,
        containerURL: URL,
        stagingDirectory: (@Sendable () throws -> URL)? = nil
    ) -> AssembledExtension? {
        let domainId = domain.identifier.rawValue
        let records = StoreAccountRecords(reader: store, latch: store)
        guard
            let identifier = DomainIdentifier(rawValue: domainId),
            let record = try? records.record(forDomain: identifier)
        else { return nil }

        let log = AuthLog(sink: OSLogSink())
        let http = URLSessionHTTPClient()
        let config = OAuthClientConfig(clientID: clientID, clientSecret: clientSecret)
        let tokens = TokenProvider(
            config: config,
            credentials: KeychainCredentialStore(),
            // R2 — read-only apart from one transition. The extension resolves tokens and never
            // re-states the account row; the single write it may make is the reauthorization
            // latch, which `StoreAccountRecords` routes to a three-column UPDATE.
            records: records,
            endpoint: TokenEndpointClient(config: config, http: http),
            refreshLock: FileRefreshLock(containerURL: containerURL),
            broadcast: DarwinAuthStateBroadcast(),
            log: log
        )
        let accountID = record.accountID
        let accessToken: @Sendable () async throws -> String = {
            try await tokens.validAccessToken(for: accountID).rawValue
        }

        let client = DriveClient(http: http, accessToken: accessToken)
        let services = EnumerationServices(
            domainId: domainId,
            domainIdentifier: domainId,
            store: store,
            client: client
        )
        let drive = DriveWriter(
            client: client,
            transport: URLSessionUploadTransport(),
            scratchDirectory: containerURL
        )

        let resolveStaging: @Sendable () throws -> URL =
            stagingDirectory
            ?? {
                guard let manager = NSFileProviderManager(for: domain) else {
                    throw NSError(
                        domain: NSFileProviderErrorDomain,
                        code: NSFileProviderError.providerNotFound.rawValue
                    )
                }
                return try manager.temporaryDirectoryURL()
            }

        let contentFetcher = ContentFetcher(
            domainId: domainId,
            domainIdentifier: domainId,
            store: store,
            transport: URLSessionContentDownloader(),
            accessToken: { _ in try await accessToken() },
            stagingDirectory: resolveStaging,
            log: FetchLog(sink: OSLogSink())
        )

        let localChanges = LocalChangeCoordinator(
            services: LocalChangeServices(
                domainId: domainId,
                domainIdentifier: domainId,
                store: store,
                drive: drive,
                clones: DirectoryCloneStore(container: containerURL)
            )
        )

        let cache = DiskThumbnailCache(
            location: AppGroupLocator(groupIdentifier: SharedIdentifiers.appGroup)
        )
        let thumbnails = ThumbnailService(
            domainId: domainId,
            domainIdentifier: domainId,
            store: store,
            drive: client,
            cache: cache,
            scheduler: ThumbnailScheduler(
                label: "thumbnails.\(domainId)",
                transport: URLSessionThumbnailStreamer()
            ),
            tokens: AccessTokenThumbnailTokens(accountID: accountID, provider: tokens),
            metadataRecorder: store
        )

        let deltaLoop = DeltaLoop(
            domainId: domainId,
            store: store,
            client: client,
            signalling: FileProviderSignalling(domain: domain)
        )

        let exportFormats = ExportFormatRefresh(
            domainId: domainId,
            store: store,
            client: client
        )
        let pins = PinEngine(
            domainId: domainId,
            domainIdentifier: domainId,
            accountId: accountID,
            store: store,
            signalling: FileProviderSignalling(domain: domain),
            requester: FileProviderDownloadRequester(domain: domain),
            freeSpace: VolumeFreeSpace(),
            sizing: PinnableSize(domainId: domainId, store: store, client: client),
            stabilizer: FileProviderStabilizer(domain: domain)
        )

        return AssembledExtension(
            services: services,
            contentFetcher: contentFetcher,
            localChanges: localChanges,
            thumbnails: thumbnails,
            deltaLoop: deltaLoop,
            commandDrain: CommandDrain(
                domainId: domainId,
                store: store,
                handlers: handlers(
                    domain: domain,
                    domainId: domainId,
                    store: store,
                    client: client,
                    drive: drive,
                    accountID: accountID,
                    services: services,
                    pins: pins
                )
            ),
            exportFormats: exportFormats,
            pins: pins
        )
    }

    /// R7 — the three features that own a command name, each draining its own rows.
    ///
    /// Every one of these was built and none was ever called: `ConflictCommandExecutor` says so in
    /// its header, and `PinEngine.drainCommands` and `EvictionEntryPoints.drainCommands` are each
    /// a drain with no caller. `retryTransfer` and `cancelTransfer` are deliberately absent —
    /// SCR-0007's transfer queue owns them, and a row this build has no executor for is left
    /// pending rather than acknowledged, so wiring them later loses nothing.
    static func handlers(
        domain: NSFileProviderDomain,
        domainId: String,
        store: ExtensionStore,
        client: DriveClient,
        drive: DriveWriting,
        accountID: String,
        services: EnumerationServices,
        pins: PinEngine
    ) -> [CommandDrain.Handler] {
        let conflicts = ConflictCommandExecutor(
            domainId: domainId,
            store: store,
            records: StoreConflictRecords(domainId: domainId, store: store),
            drive: drive
        )
        let eviction = EvictionEntryPoints(
            domainId: domainId,
            engine: EvictionEngine(
                domainId: domainId,
                domainIdentifier: domainId,
                store: store,
                evictor: FileProviderEvictor(domain: domain),
                observer: FileProviderMaterializedSet(
                    domain: domain,
                    domainIdentifier: domainId
                ),
                resolver: FileProviderUserVisibleFiles(domainIdentifier: domainId),
                // SCR-0016 clause 11, wired here for the first time. The spec recorded this as
                // deliberately unwired because assembling SCR-0019's `PinEngine` needed the Drive
                // client and the pre-flight sizing, which the Finder action did not have. It has
                // them now: `pins` is built four lines above, for the command drain.
                //
                // Without a clearer, Free Up Space on a pinned folder reported every descendant as
                // a `keptOffline` blocker. That was the honest report rather than a silent unpin,
                // and it was not the criterion: clause 11 asks for clear, then evict, in that
                // order and to completion, because a pin still in force makes every descendant
                // non-evictable and the report meaningless.
                pins: PinEnginePinClearing(engine: pins)
            ),
            store: store
        )

        return [
            CommandDrain.Handler(names: [.keepMine, .keepTheirs]) {
                // The one executor that takes a row rather than draining for itself, so the read
                // is its own — narrowed to the two names, for the reason every drain here is.
                let rows = try store.commandPage(
                    domainId: domainId,
                    names: [.keepMine, .keepTheirs],
                    states: [.pending],
                    after: nil,
                    limit: 200
                )
                for row in rows {
                    let result = await conflicts.execute(row)
                    conflicts.acknowledge(row, result: result)
                }
            },
            CommandDrain.Handler(names: [.pinRoot, .unpinRoot]) {
                _ = try await pins.drainCommands()
            },
            CommandDrain.Handler(names: [.freeUpSpace]) {
                _ = try await eviction.drainCommands()
            },
        ]
    }
}

/// SCR-0012's `ThumbnailTokenProviding` over SCR-0002's `TokenProvider`.
///
/// `forcingRefresh` is honoured: it reaches `validAccessToken(for:forcingRefresh:)`, which skips
/// the pre-lock cache and, after taking the refresh lock, returns another process's newer token if
/// one arrived and refreshes otherwise. That last part is what keeps R18's single flight intact —
/// two callers each told their token is dead still cost one network call between them.
///
/// This was a named gap until 2026-08-15. The parameter existed and was dropped on the floor, so
/// SCR-0012 R6's post-401 retry re-presented the token that had just been rejected and failed the
/// same way until it expired on its own. A parameter that is accepted and ignored is worse than one
/// that is absent, because the call site reads as correct.
struct AccessTokenThumbnailTokens: ThumbnailTokenProviding {
    let accountID: String
    let provider: TokenProvider

    func accessToken(forcingRefresh: Bool) async throws -> String {
        try await provider.validAccessToken(for: accountID, forcingRefresh: forcingRefresh).rawValue
    }
}
