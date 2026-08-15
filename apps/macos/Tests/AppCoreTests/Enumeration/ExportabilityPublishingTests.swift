#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore
    import XCTest

    @testable import AppCore

    /// SCR-0011 clause 16 — an enumerated Workspace item carries the exportability boolean the
    /// `exportCopy` action's activation rule tests.
    ///
    /// This is the assertion whose absence let the whole export feature ship unreachable. A File
    /// Provider activation rule is a static `NSPredicate` in `Info.plist` and cannot call an API at
    /// menu time, so the answer has to be published onto the item during enumeration. Nothing
    /// published it: `EnumeratedItem.canExport` took its `false` default on every item, the rule
    /// `.isTrue(key: ItemUserInfoKey.canExport)` could never be satisfied, and Export Copy could not
    /// appear in a Finder menu whatever Drive reported.
    ///
    /// Every other piece was built and tested — the catalogue, the size guard, the session, the
    /// copy, the refusals — which is exactly why nothing failed. The gap was between them.
    final class ExportabilityPublishingTests: XCTestCase {
        private var store: ExtensionStore!
        private var directory: URL!
        private var client: RecordingDriveClient!

        private let domain = EnumerationFixtures.domainId
        private let domainIdentifier = EnumerationFixtures.domainIdentifier

        override func setUpWithError() throws {
            try super.setUpWithError()
            let made = try EnumerationFixtures.makeStore()
            store = made.store
            directory = made.directory
            client = RecordingDriveClient()
        }

        override func tearDownWithError() throws {
            store?.close()
            if let directory { try? FileManager.default.removeItem(at: directory) }
            store = nil
            directory = nil
            try super.tearDownWithError()
        }

        /// Emits one file from Drive into `dir` and reports the flag the enumerator published.
        ///
        /// Returns an optional so a **missing** item fails at the unwrap rather than reading as
        /// `false`. That distinction matters here more than usual: three of the four cases below
        /// expect `false`, and a helper that answered `false` for an item it never found would let
        /// them pass over an enumerator that emitted nothing at all.
        private func publishedFlag(mimeType: String) throws -> Bool? {
            client.fileListPages["dir"] = [
                DriveFileListPage(files: [
                    EnumerationFixtures.file(
                        id: "doc-1", name: "Report", parents: ["dir"], mimeType: mimeType
                    )
                ])
            ]
            let observer = RecordingEnumerationObserver()
            let services = EnumerationServices(
                domainId: domain,
                domainIdentifier: domainIdentifier,
                store: store,
                client: client
            )
            let raw = try XCTUnwrap(
                DriveItemIdentifier(
                    domainIdentifier: domainIdentifier, driveId: nil, fileId: "dir"
                )?.rawValue
            )
            try EnumeratorFactory.make(
                for: NSFileProviderItemIdentifier(raw), services: services
            )
            .enumerateItems(for: observer, startingAt: Self.initialPage)
            observer.wait(self)
            XCTAssertNil(observer.error)

            guard let item = observer.items.first else { return nil }
            guard let info = item.userInfo ?? nil else { return false }
            return (info[WorkspaceItemShape.canExportKey as AnyHashable] as? NSNumber)?.boolValue
                ?? false
        }

        private static let initialPage = NSFileProviderPage(
            NSFileProviderPage.initialPageSortedByName as Data
        )

        /// With the catalogue populated, a Doc publishes `true` and the action becomes possible.
        func testAWorkspaceDocPublishesTrueOnceTheCatalogueKnowsItsFormats() throws {
            try store.replaceExportFormats(
                domainId: domain,
                formats: ["application/vnd.google-apps.document": ["application/pdf"]]
            )
            XCTAssertEqual(
                try publishedFlag(mimeType: "application/vnd.google-apps.document"), true)
        }

        /// The empty catalogue is what an account has before `about.get` answers, and it must read
        /// as "not exportable" rather than as "unknown" — Export Copy absent beats Export Copy
        /// offered and then failing. This is also the state every item was permanently stuck in.
        func testAnEmptyCatalogueMeansNotExportable() throws {
            XCTAssertEqual(
                try publishedFlag(mimeType: "application/vnd.google-apps.document"), false)
        }

        /// A Workspace type Drive offers no export format for stays false, which is clause 16's
        /// stated reason for keying on the catalogue rather than on `isWorkspaceDoc`. Vids is the
        /// worked example: `files.export` rejects it with `fileNotExportable`, and no special case
        /// is written for it — the empty row is the whole mechanism.
        func testAWorkspaceTypeWithNoExportFormatsStaysFalse() throws {
            try store.replaceExportFormats(
                domainId: domain,
                formats: ["application/vnd.google-apps.document": ["application/pdf"]]
            )
            XCTAssertEqual(
                try publishedFlag(mimeType: "application/vnd.google-apps.video"), false)
        }

        /// And an ordinary binary is never exportable, whatever the catalogue says, because
        /// `EnumeratedItem` gates on the item being Workspace-native as well.
        func testABinaryFileIsNeverExportable() throws {
            try store.replaceExportFormats(
                domainId: domain,
                formats: ["application/octet-stream": ["application/pdf"]]
            )
            XCTAssertEqual(try publishedFlag(mimeType: "application/octet-stream"), false)
        }
    }
#endif
