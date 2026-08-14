import AppCore
import FileProvider
import Foundation
import SyncStore
import UniformTypeIdentifiers

/// R1, R2, R4, R9 and R10 — the `@objc` shell over `SearchSession`, and nothing else.
///
/// Everything here is `@available(macOS 26.0, *)`: `NSFileProviderSearching` and every type it
/// names are `API_AVAILABLE(macos(26.0))` and unavailable on every other platform, while this
/// product's deployment target is macOS 14. The conformance is declared on an availability-gated
/// extension so no search symbol is touched at launch on 14 or 15.
///
/// **These are classes, not structs.** `NSFileProviderSearchResult` is a protocol whose properties
/// are all `readonly`, so the extension supplies its own conforming type — and an `@objc` protocol
/// cannot be satisfied by a value type.
///
/// The Swift names are the ones the compiler accepts, which are not the ones the header shows:
/// `didEnumerateSearchResults:` is `@available(swift, obsoleted: 3, renamed: "didEnumerate(_:)")`
/// in the framework's apinotes, and apinotes are invisible in the header text. Settled by
/// type-checking a probe against the shipping SDK rather than by reading.

/// One search result, as the protocol needs it.
@available(macOS 26.0, *)
final class DriveSearchResult: NSObject, NSFileProviderSearchResult {
    private let hit: SearchHit

    init(hit: SearchHit) {
        self.hit = hit
        super.init()
    }

    var itemIdentifier: NSFileProviderItemIdentifier {
        NSFileProviderItemIdentifier(hit.identifier.rawValue)
    }
    var filename: String { hit.filename }
    var creationDate: Date? { hit.creationDate }
    var contentModificationDate: Date? { hit.contentModificationDate }
    var lastUsedDate: Date? { hit.lastUsedDate }
    var contentType: UTType { hit.contentType }
    /// Nil for anything Drive reports no `size` for — a folder, a shortcut. Left nil rather than
    /// zeroed: a search result claiming a file is empty is a claim about the user's data.
    var documentSize: NSNumber? { hit.documentSize.map(NSNumber.init(value:)) }
}

/// The adapter from the framework's observer onto `SearchResultSink`. It holds no logic — every
/// decision about *what* to deliver was taken before anything reaches here.
@available(macOS 26.0, *)
final class ObserverSink: SearchResultSink, @unchecked Sendable {
    private let observer: NSFileProviderSearchEnumerationObserver

    init(observer: NSFileProviderSearchEnumerationObserver) {
        self.observer = observer
    }

    var maximumResultsPerPage: Int { observer.maximumNumberOfResultsPerPage }

    func deliver(_ hits: [SearchHit]) {
        observer.didEnumerate(hits.map(DriveSearchResult.init(hit:)))
    }

    func finishEnumerating(upTo page: Data?) {
        observer.finishEnumerating(upTo: page.map(NSFileProviderPage.init(rawValue:)))
    }

    func finishEnumerating(error: Error) {
        observer.finishEnumeratingWithError(error)
    }
}

/// The enumerator the system drives. One per query string: the header documents `invalidate` as
/// "the user has changed their query", so a new one arrives per query and the previous one is told
/// to stop.
@available(macOS 26.0, *)
public final class DriveSearchEnumerator: NSObject, NSFileProviderSearchEnumerator {
    private let session: SearchSession

    init(session: SearchSession) {
        self.session = session
        super.init()
    }

    public func invalidate() {
        session.invalidate()
    }

    public func enumerateSearchResults(
        for observer: NSFileProviderSearchEnumerationObserver,
        startingAt page: NSFileProviderPage?
    ) {
        session.enumerate(for: ObserverSink(observer: observer), startingAt: page?.rawValue)
    }
}

/// The enumerator for a domain with no account resolved yet (R19).
///
/// It reports `notAuthenticated` rather than an empty page, for the same reason
/// `enumerator(for:)` throws rather than enumerating nothing: an empty result is a claim about the
/// user's Drive, and a wrong one.
@available(macOS 26.0, *)
final class UnauthenticatedSearchEnumerator: NSObject, NSFileProviderSearchEnumerator {
    func invalidate() {}

    func enumerateSearchResults(
        for observer: NSFileProviderSearchEnumerationObserver,
        startingAt page: NSFileProviderPage?
    ) {
        observer.finishEnumeratingWithError(
            NSError(
                domain: NSFileProviderErrorDomain,
                code: NSFileProviderError.notAuthenticated.rawValue,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Scrim has no signed-in account for this location yet."
                ]
            )
        )
    }
}
