import Foundation
import SyncStore

/// The observer seam. No framework type crosses it.
///
/// `NSFileProviderSearchEnumerationObserver` is `@available(macOS 26.0, *)` and macOS-only, so a
/// session written against it would be untestable on any host below 26 and unreachable from
/// `swift test` at all without an extension host. Everything that can be wrong about this feature —
/// the slice to the crash bound, the terminal flag, the budget, the single retry, paging, mapping —
/// lives on this side of the seam, and the `@objc` adapter on the other side holds no logic.
public protocol SearchResultSink: Sendable {
    /// `NSFileProviderSearchEnumerationObserver.maximumNumberOfResultsPerPage`. Read per
    /// enumeration, and **exceeding it crashes the extension process**.
    var maximumResultsPerPage: Int { get }
    /// `didEnumerate(_:)` — the Swift name. The ObjC selector `didEnumerateSearchResults:` is
    /// `@available(swift, obsoleted: 3, renamed: "didEnumerate(_:)")` in the framework's apinotes,
    /// which the header text does not show; it does not compile from Swift.
    func deliver(_ hits: [SearchHit])
    /// `finishEnumerating(upTo:)`. Nil ends the enumeration.
    func finishEnumerating(upTo page: Data?)
    /// `finishEnumeratingWithError(_:)`. Reserved for R19's `notAuthenticated`: the system stops
    /// asking for pages and does not retry, so anything that is merely a bad moment — rate
    /// limiting, an empty budget, a transient failure — must not come through here.
    func finishEnumerating(error: Error)
}
