import Foundation
import SyncStore

/// How a Drive shortcut is presented once its target is known (clauses 23 and 24).
public enum ShortcutPresentation: Sendable, Equatable {
    /// Clause 23 — the target is in this domain. **Both halves are required**: the header scopes
    /// `symlinkTargetPath` to `contentType == public.symlink` — *"If a replicated extension expose
    /// an item with the contentType public.symlink (UTTypeSymbolicLink), this field should contain
    /// the target of the symlink"* — so setting the path on an item of any other type is ignored
    /// and produces no symlink at all.
    case symbolicLink(targetFileId: String)
    /// Clause 24 — out of domain, deleted, or a 403/404 on the `files.get`. A `.glink` stub
    /// opening the target's `webViewLink`, and **never a broken symlink**: a broken alias in
    /// Finder is a thing the user must repair, where a link that opens in the browser is a thing
    /// that works.
    case linkStub(url: String)
}

/// Clause 22 — shortcut resolution, its cache, and the three things that invalidate it.
///
/// **`shortcutDetails.targetMimeType` is never trusted for representation.** Google documents it
/// as "a snapshot at creation" and `targetId` as settable only at create time, so a shortcut whose
/// target was later replaced carries a type that is simply wrong. The live `files.get` is the only
/// authority, and the cache holds *that* answer.
///
/// **The cache is why this is not an N+1.** `files.get` costs 5 units against 325,000
/// units/min/user, so resolving on every enumeration would put one request per shortcut per
/// Finder window on a shortcut-heavy Drive. It is also, as the spec's Risks say, what makes a
/// mis-resolution persist across restarts — so the invalidation is the load-bearing part:
///
/// 1. a `changes.list` delta naming the **shortcut** — `invalidateShortcutResolutions`, a delete;
/// 2. a delta naming the **target** — the same call, which matches on both columns;
/// 3. a resolution older than 24 hours — this type, on read.
public struct ShortcutResolver {
    private let domainId: String
    private let store: ExtensionStoring
    private let client: DriveListing
    private let clock: DateProviding

    public init(
        domainId: String,
        store: ExtensionStoring,
        client: DriveListing,
        clock: DateProviding = SystemClock()
    ) {
        self.domainId = domainId
        self.store = store
        self.client = client
        self.clock = clock
    }

    /// The cached resolution where one is fresh, otherwise a `files.get` and a new cache row.
    ///
    /// A resolution failure is itself cached (`isUnresolvable`), which is what stops a permanently
    /// broken shortcut costing a request on every enumeration for the rest of the session.
    @discardableResult
    public func resolve(shortcut: DriveFile) async throws -> ShortcutResolution {
        let now = clock.now()
        if let cached = try store.shortcutResolution(
            domainId: domainId,
            shortcutFileId: shortcut.id
        ), !cached.isStale(at: now) {
            return cached
        }

        guard let targetId = shortcut.shortcutDetails?.targetId, !targetId.isEmpty else {
            // A shortcut with no `targetId` cannot be resolved and never will be. Cached as
            // unresolvable rather than retried forever.
            return try record(unresolvableFor: shortcut, targetId: nil)
        }

        do {
            let target = try await client.file(
                id: targetId,
                resourceKey: shortcut.shortcutDetails?.targetResourceKey
            )
            let resolution = ShortcutResolution(
                domainId: domainId,
                shortcutFileId: shortcut.id,
                targetFileId: target.id,
                targetMimeType: target.mimeType,
                targetWebViewLink: target.webViewLink,
                targetResourceKey: shortcut.shortcutDetails?.targetResourceKey,
                isUnresolvable: false,
                resolvedAt: now
            )
            try store.upsertShortcutResolution(resolution)
            return resolution
        } catch let failure as DriveFailure where Self.isPermanent(failure) {
            // Clause 24's doors: 403 and 404. Everything else — a rate limit, a 5xx, a dropped
            // connection — is *not* a resolution and must not be cached as one, or a minute of
            // Drive being unavailable would turn every shortcut in the domain into a `.glink`
            // stub for the next 24 hours.
            return try record(unresolvableFor: shortcut, targetId: targetId)
        }
    }

    /// Clause 23 / 24's branch, from a resolution and the store.
    ///
    /// "In domain" is asked of the store rather than inferred from the target's `driveId`: a
    /// target can live in a shared drive this account can read but has not enumerated, and a
    /// symlink to an item the domain does not contain is a broken alias.
    public func presentation(
        for resolution: ShortcutResolution,
        shortcut: DriveFile
    ) throws -> ShortcutPresentation {
        if let targetFileId = resolution.targetFileId,
            !resolution.isUnresolvable,
            try store.item(domainId: domainId, fileId: targetFileId) != nil
        {
            return .symbolicLink(targetFileId: targetFileId)
        }
        // Clause 24 — the target's link where the resolution produced one, and the shortcut's own
        // where it did not. A 404 on the target leaves us nothing else that opens.
        let url = resolution.targetWebViewLink ?? shortcut.webViewLink ?? ""
        return .linkStub(url: url)
    }

    private func record(
        unresolvableFor shortcut: DriveFile,
        targetId: String?
    ) throws -> ShortcutResolution {
        let resolution = ShortcutResolution(
            domainId: domainId,
            shortcutFileId: shortcut.id,
            targetFileId: targetId,
            targetMimeType: nil,
            targetWebViewLink: nil,
            targetResourceKey: shortcut.shortcutDetails?.targetResourceKey,
            isUnresolvable: true,
            resolvedAt: clock.now()
        )
        try store.upsertShortcutResolution(resolution)
        return resolution
    }

    /// The two statuses clause 24 names, and only those.
    ///
    /// Both land in `DriveFailure.transient` — a permission 403 and a 404 with no page token in
    /// the body are indistinguishable from any other transient failure at the classifier's level
    /// — so the status is what is matched here rather than the case. A rate-limit 403 is a
    /// *different* case (`.rateLimited`) and is correctly excluded: backing off is what that one
    /// asks for.
    ///
    /// `DriveErrorClassifier` deliberately calls an unrecognised 403 transient, on the grounds
    /// that retrying touches nothing. Clause 24 names 403 as a door to the `.glink` fallback, and
    /// it wins here for a reason specific to this path: the fallback still opens the document in
    /// a browser, so a wrong "unresolvable" costs the user a symlink, where a retry loop on a
    /// shortcut nobody can resolve costs 5 quota units per enumeration forever.
    static func isPermanent(_ failure: DriveFailure) -> Bool {
        guard case let .transient(status, _) = failure, let status else { return false }
        return status == 403 || status == 404
    }
}
