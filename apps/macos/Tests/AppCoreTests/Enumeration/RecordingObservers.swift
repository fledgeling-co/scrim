#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore
    import XCTest

    @testable import AppCore

    /// Records what an enumeration reported, and lets a test choose whether it offers a suggested
    /// size — `suggestedPageSize` is an `@optional` protocol property, so "the observer offers
    /// none" is a case the extension must handle and a case a double must be able to express.
    final class RecordingEnumerationObserver: NSObject, NSFileProviderEnumerationObserver {
        private(set) var items: [NSFileProviderItem] = []
        private(set) var finishedPages: [NSFileProviderPage?] = []
        private(set) var error: Error?
        private let suggestion: Int?
        private let finished = XCTestExpectation(description: "enumeration finished")

        init(suggestedPageSize: Int? = nil) {
            self.suggestion = suggestedPageSize
            super.init()
        }

        var suggestedPageSize: Int { suggestion ?? 0 }

        func didEnumerate(_ updatedItems: [NSFileProviderItemProtocol]) {
            items.append(contentsOf: updatedItems)
        }

        func finishEnumerating(upTo nextPage: NSFileProviderPage?) {
            finishedPages.append(nextPage)
            finished.fulfill()
        }

        func finishEnumeratingWithError(_ error: Error) {
            self.error = error
            finished.fulfill()
        }

        func wait(_ test: XCTestCase, timeout: TimeInterval = 5) {
            test.wait(for: [finished], timeout: timeout)
        }

        var filenames: [String] { items.map(\.filename) }
        var identifiers: [String] { items.map(\.itemIdentifier.rawValue) }
    }

    final class RecordingChangeObserver: NSObject, NSFileProviderChangeObserver {
        private(set) var updated: [NSFileProviderItem] = []
        private(set) var deleted: [NSFileProviderItemIdentifier] = []
        private(set) var anchors: [(anchor: NSFileProviderSyncAnchor, moreComing: Bool)] = []
        private(set) var error: Error?
        private let suggestion: Int?
        private let finished = XCTestExpectation(description: "changes finished")

        init(suggestedBatchSize: Int? = nil) {
            self.suggestion = suggestedBatchSize
            super.init()
        }

        var suggestedBatchSize: Int { suggestion ?? 0 }

        func didUpdate(_ updatedItems: [NSFileProviderItemProtocol]) {
            updated.append(contentsOf: updatedItems)
        }

        func didDeleteItems(withIdentifiers deletedItemIdentifiers: [NSFileProviderItemIdentifier]) {
            deleted.append(contentsOf: deletedItemIdentifiers)
        }

        func finishEnumeratingChanges(
            upTo anchor: NSFileProviderSyncAnchor,
            moreComing: Bool
        ) {
            anchors.append((anchor, moreComing))
            if !moreComing { finished.fulfill() }
        }

        func finishEnumeratingWithError(_ error: Error) {
            self.error = error
            finished.fulfill()
        }

        func wait(_ test: XCTestCase, timeout: TimeInterval = 5) {
            test.wait(for: [finished], timeout: timeout)
        }
    }
#endif
