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
public final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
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

    /// The system instantiates one of these **per registered domain** — that is what makes
    /// multi-account isolation a property of the platform rather than of our code, and why every
    /// sync-state write in the shared store is domain-scoped.
    public required init(domain: NSFileProviderDomain) {
        self.domain = domain
        self.services = nil
        self.contentFetcher = nil
        self.localChanges = nil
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
    /// `contentFetcher` and `localChanges` arrived from two branches and are independent — the
    /// read path and the write path. Every parameter defaults, so each branch's existing call
    /// sites still compile.
    public init(
        domain: NSFileProviderDomain,
        services: EnumerationServices?,
        contentFetcher: ContentFetcher? = nil,
        localChanges: LocalChangeCoordinator? = nil,
        stagingDirectory: (() throws -> URL)? = nil
    ) {
        self.domain = domain
        self.services = services
        self.contentFetcher = contentFetcher
        self.localChanges = localChanges
        super.init()
        if let stagingDirectory {
            guard let directory = try? stagingDirectory() else { return }
            StagingSweeper.sweep(directory: directory)
        } else {
            Self.sweepStagingDirectory(for: domain)
        }
    }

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

    /// Called "just before terminating your extension process" — which is also why the host's
    /// `purgeDomain` writes its tombstone *before* `removeDomain` rather than trusting that
    /// completion to mean this instance has gone.
    public func invalidate() {}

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
