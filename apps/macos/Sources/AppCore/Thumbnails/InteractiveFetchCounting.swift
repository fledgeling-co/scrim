import Foundation

/// R14's channel — and **it carries a scalar, not a capability**.
///
/// R2/AC1 and R14 pull opposite ways in the prose: one forbids all contact with the content path,
/// the other requires knowing what that path is doing. The resolution is this protocol's shape.
/// Nothing the thumbnail module holds can start, resume, cancel or read a content fetch; it can
/// read one `Int`. That is why "zero calls to the content collaborator" and "knows what is
/// downloading" are not in tension in the build.
///
/// `isSystemRequest` is documented as valid on exactly `fetchContents`
/// (`NSFileProviderRequest.h` L19–38) and does not exist on the thumbnail method at all, so
/// SCR-0006's `ContentFetcher` is the only place the distinction is observable. **This file owns
/// the protocol only**; the production conformance is SCR-0006's.
public protocol InteractiveFetchCounting: Sendable {
    /// How many **non-system** `fetchContents` calls are in flight right now.
    var interactiveFetchesInFlight: Int { get }
}

#if canImport(FileProvider)
    /// SCR-0006's `ContentFetcher` already vends exactly this count. The conformance is the whole
    /// adapter.
    extension ContentFetcher: InteractiveFetchCounting {}
#endif

/// The settable double, and the state R14 is inert in until SCR-0006's fetcher is wired: zero.
///
/// Inert-at-zero is a **visible, testable state** rather than a silent one — AC7's fixture drives
/// this to 1 and asserts the freeze, and AC7b drives a system fetch and asserts no freeze.
public final class MutableInteractiveFetchCount: InteractiveFetchCounting, @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int

    public init(_ count: Int = 0) { self.count = count }

    public var interactiveFetchesInFlight: Int { lock.withLock { count } }

    public func set(_ value: Int) { lock.withLock { count = max(0, value) } }
}
