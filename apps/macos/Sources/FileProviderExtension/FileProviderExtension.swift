import FileProvider
import Foundation

/// R1 — the File Provider extension's principal class.
///
/// **It is deliberately empty of item behaviour.** This spec owns the domain lifecycle: whether a
/// Finder sidebar entry exists, what it is called, and what happens when it is removed. What
/// lives *inside* the entry — enumeration and sync anchors (SCR-0005), fetching contents
/// (SCR-0006), local changes (SCR-0007) — is other features' work, and the honest way to ship
/// that boundary is an extension that mounts and then says it cannot do the rest.
///
/// So every item method returns `NSFeatureUnsupportedError` rather than an empty success. The
/// difference matters: an empty enumerator would tell Finder the account's Drive is empty, which
/// is a claim about the user's data, and a wrong one. An unsupported error is a claim about us.
///
/// The class exists as much for what it makes runnable as for what it does. A domain cannot be
/// registered against a provider that is not installed, so SCR-0001's entitled lane and every
/// device criterion in this spec were unrunnable until this target existed.
public final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    private let domain: NSFileProviderDomain

    /// The system instantiates one of these **per registered domain** — that is what makes
    /// multi-account isolation a property of the platform rather than of our code, and why every
    /// sync-state write in the shared store is domain-scoped.
    public required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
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

    public func fetchContents(
        for itemIdentifier: NSFileProviderItemIdentifier,
        version requestedVersion: NSFileProviderItemVersion?,
        request: NSFileProviderRequest,
        completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        completionHandler(nil, nil, Self.notImplemented)
        return Progress()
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
        completionHandler(nil, [], false, Self.notImplemented)
        return Progress()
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
        completionHandler(nil, [], false, Self.notImplemented)
        return Progress()
    }

    public func deleteItem(
        identifier: NSFileProviderItemIdentifier,
        baseVersion version: NSFileProviderItemVersion,
        options: NSFileProviderDeleteItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (Error?) -> Void
    ) -> Progress {
        completionHandler(Self.notImplemented)
        return Progress()
    }

    public func enumerator(
        for containerItemIdentifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest
    ) throws -> NSFileProviderEnumerator {
        throw Self.notImplemented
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
}
