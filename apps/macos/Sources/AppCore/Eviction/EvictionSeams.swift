import Foundation
import SyncStore

/// `NSFileProviderManager.evictItem(identifier:completionHandler:)` — the **only** way this
/// feature reclaims disk (clause 1).
///
/// One protocol method, because what the acceptance criteria assert is which identifiers were
/// asked for and in what order, and a recorder answers that where a real manager cannot.
///
/// Two properties of the real call the engine is built around, both from
/// `NSFileProviderManager.h` / `NSFileProviderError.h`:
///
/// - on a directory it *"recursively evicts the directory's content"*, and *"if the system
///   encounters a nonevictable child, eviction stops immediately… The system may have evicted
///   other materialized items, based on the traversal order"*. So one call is neither a success
///   nor a failure; it is a partial outcome whose extent the caller has to go and measure.
/// - the failure names its offenders by URL and the list is capped, so the error is a sample of
///   the blockers rather than the set of them.
public protocol ItemEvicting: Sendable {
    /// Throws the system's error verbatim. Nothing here interprets it — that is the mapper's job,
    /// and an implementation that pre-digested the error would decide the taxonomy in the seam.
    func evictItem(itemIdentifier: String) async throws
}

/// `getIdentifierForUserVisibleFileAtURL:`, reduced to what the mapper needs.
///
/// It is a seam rather than a direct call because a live `~/Library/CloudStorage` URL cannot be
/// manufactured under `swift test`, and the path convention is not documented API.
public protocol UserVisibleFileResolving: Sendable {
    /// The Drive `fileId` the URL names, or nil when it cannot be translated — which is a state
    /// the run survives (R6), not an error that aborts it.
    func fileId(forUserVisibleFileAt url: URL) async -> String?
}

/// A resolver that translates nothing.
///
/// The honest default where no domain is registered: every offender falls back to its URL's last
/// path component, which is a real name from the user's own filesystem rather than an invented
/// one.
public struct UnresolvedUserVisibleFiles: UserVisibleFileResolving {
    public init() {}
    public func fileId(forUserVisibleFileAt url: URL) async -> String? { nil }
}

/// Clause 7's bounds, injected rather than hard-coded so a test can drive the cap in three passes
/// instead of eight and a measurement can move them without a code change (R1).
public struct EvictionBounds: Sendable, Equatable {
    public var maximumPasses: Int
    public var maximumItemsExamined: Int

    public static let `default` = EvictionBounds(maximumPasses: 8, maximumItemsExamined: 50_000)

    public init(maximumPasses: Int = 8, maximumItemsExamined: Int = 50_000) {
        self.maximumPasses = maximumPasses
        self.maximumItemsExamined = maximumItemsExamined
    }
}

/// Clause 11's ordered pin clear, seen from this feature.
///
/// **Unpinning ends a commitment; it does not free disk.** SCR-0019 clause 29 is explicit about
/// that, and this feature is the one that frees disk. They are kept apart deliberately: the
/// engine calls this *first and to completion*, then evicts, because a pin still in force makes
/// every descendant a `nonEvictable` blocker and the report meaningless — and because a repair
/// button that deleted a user's offline files as a side effect of unpinning would be the worst
/// defect this product could ship.
public protocol PinClearing: Sendable {
    /// SCR-0019's `clearPin(root:)` — ends the commitment, signals the working set and waits for
    /// stabilization before returning. Returns the roots actually cleared.
    func clearPin(root: String) async throws
}

/// SyncStore's wall clock, spelled unambiguously.
///
/// `AppCore` already declares a `SystemClock` (`Auth/Backoff.swift`) that conforms to
/// `DateProviding` rather than to `StoreClock`, and module-qualifying the other one does not
/// resolve: the `SyncStore` module also contains a *class* called `SyncStore`, so
/// `SyncStore.SystemClock` is read as a member of the class. A named value is the unambiguous
/// form, and it keeps the ambiguity out of every call site instead of in each one.
public struct EvictionWallClock: StoreClock {
    public init() {}
    public func now() -> Date { Date() }
}
