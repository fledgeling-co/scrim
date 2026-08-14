#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore
    import XCTest

    @testable import AppCore

    /// Clause 1 and clause 13's other half: the resolved array has to arrive on the item the
    /// system actually receives.
    ///
    /// The resolver suite proves the decision; this proves the wiring. They are different failures
    /// with the same symptom — an unbadged file in Finder — and the resolver tests cannot see this
    /// one at all: an emit path that forgot to resolve returns an item with no decorations and no
    /// error, which from outside is indistinguishable from an item that has nothing to show.
    final class ItemDecorationsTests: XCTestCase {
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

        private func row(_ fileId: String, isShared: Bool = false, isOwnedByMe: Bool = true) -> Item {
            Item(
                fileId: fileId,
                domainId: domain,
                parentId: "root",
                name: "\(fileId).bin",
                mimeType: DriveMimeType.binary,
                contentVersion: "aa",
                metadataVersion: "bb",
                isShared: isShared,
                isOwnedByMe: isOwnedByMe
            )
        }

        private func decorations(of item: NSFileProviderItem) -> [String] {
            ((item as? NSFileProviderItemDecorating)?.decorations ?? []).map(\.rawValue)
        }

        // MARK: - The conformance

        /// The protocol refines `NSFileProviderItem`, so this is a fact about the item type. An
        /// earlier reading put the conformance on the extension class, where there is nothing for
        /// it to describe.
        func testTheItemTypeIsWhatConformsToTheDecoratingProtocol() {
            let item = EnumeratedItem(row: row("f1"), domainIdentifier: domainIdentifier)
            XCTAssertTrue(item is NSFileProviderItemDecorating)
        }

        /// Nil rather than an empty array when there is nothing to draw: the property is declared
        /// nullable and an empty array is a claim where no claim is needed.
        func testAnUndecoratedItemReportsNilRatherThanAnEmptyArray() {
            let item = EnumeratedItem(row: row("f1"), domainIdentifier: domainIdentifier)
            XCTAssertNil(item.decorations)
        }

        func testTheIdentifiersSurviveTheBridgeToTheFrameworkType() {
            let item = EnumeratedItem(
                row: row("f1"),
                domainIdentifier: domainIdentifier,
                decorations: [
                    ShippedDecorations.needsAttention.identifier,
                    ShippedDecorations.shared.identifier,
                ]
            )
            XCTAssertEqual(
                item.decorations?.map(\.rawValue),
                [
                    ShippedDecorations.needsAttention.identifier,
                    ShippedDecorations.shared.identifier,
                ]
            )
        }

        // MARK: - The emit paths

        /// A folder listing — the ordinary case, and the one a user sees first.
        func testAFolderEnumerationEmitsResolvedDecorations() throws {
            try store.upsertItems([row("pinned-child"), row("shared-child", isShared: true)])
            try store.addPin(
                Pin(fileId: "root", domainId: domain, accountId: "account"),
                members: ["root", "pinned-child"]
            )
            client.fileListPages = [
                "root": [
                    DriveFileListPage(
                        files: [EnumerationFixtures.file(id: "pinned-child", name: "a.bin")]
                    )
                ]
            ]

            let observer = RecordingEnumerationObserver()
            let enumerator = try EnumeratorFactory.make(
                for: NSFileProviderItemIdentifier(
                    "gdrive:\(domainIdentifier):myDrive:root"
                ),
                services: EnumerationServices(
                    domainId: domain,
                    domainIdentifier: domainIdentifier,
                    store: store,
                    client: client
                )
            )
            enumerator.enumerateItems(
                for: observer,
                startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)
            )
            observer.wait(self)

            let emitted = try XCTUnwrap(
                observer.items.first { $0.filename == "a.bin" },
                "the enumeration must have emitted the pinned child"
            )
            XCTAssertEqual(
                decorations(of: emitted),
                [ShippedDecorations.keptOffline.identifier],
                "the pin is in the store, so the emitted item has to carry its badge"
            )
        }

        /// The working set — the container clause 13's signal actually moves, so an item that
        /// arrives here undecorated is the exact shape of the bug this feature is about.
        func testTheWorkingSetEmitsResolvedDecorations() throws {
            try store.upsertItems([row("f1")])
            _ = try store.recordError(
                domainId: domain,
                errorClass: .driveQuotaExceeded,
                fileId: "f1",
                message: "Drive is full"
            )
            try store.addWorkingSetReason(domainId: domain, fileId: "f1", reason: .attention)

            let observer = RecordingEnumerationObserver()
            let enumerator = try EnumeratorFactory.make(
                for: .workingSet,
                services: EnumerationServices(
                    domainId: domain,
                    domainIdentifier: domainIdentifier,
                    store: store,
                    client: client
                )
            )
            enumerator.enumerateItems(
                for: observer,
                startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)
            )
            observer.wait(self)

            let emitted = try XCTUnwrap(observer.items.first)
            XCTAssertEqual(
                decorations(of: emitted),
                [ShippedDecorations.needsAttention.identifier]
            )
        }

        /// `enumerateChanges` is the path a *change* travels, and it is a separate call site.
        /// Emitting an undecorated item here would mean the badge appeared once and never updated.
        func testAChangeReportEmitsResolvedDecorations() throws {
            try store.applyEnumerationDelta(
                EnumerationDelta(
                    domainId: domain,
                    upserts: [row("f1")],
                    workingSetAdditions: ["f1"],
                    anchorScope: ChangeLogScope.userLog.storeScope,
                    anchorCursor: "cursor-1"
                )
            )
            try store.addPin(
                Pin(fileId: "f1", domainId: domain, accountId: "account"),
                members: ["f1"]
            )

            let observer = RecordingChangeObserver()
            let enumerator = try XCTUnwrap(
                try EnumeratorFactory.make(
                    for: .workingSet,
                    services: EnumerationServices(
                        domainId: domain,
                        domainIdentifier: domainIdentifier,
                        store: store,
                        client: client
                    )
                ) as? DriveEnumerator
            )
            enumerator.enumerateChanges(
                for: observer,
                from: NSFileProviderSyncAnchor(EnumerationAnchor(generation: 0).data)
            )
            observer.wait(self)

            let updated = try XCTUnwrap(observer.updated.first)
            XCTAssertEqual(
                decorations(of: updated),
                [ShippedDecorations.keptOffline.identifier]
            )
        }
    }
#endif
