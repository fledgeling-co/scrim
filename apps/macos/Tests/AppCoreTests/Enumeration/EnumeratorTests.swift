#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore
    import XCTest

    @testable import AppCore

    /// The four enumerators, driven through the real `NSFileProviderEnumerator` protocol against a
    /// recording Drive client and a temp store.
    final class EnumeratorTests: XCTestCase {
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

        private var services: EnumerationServices {
            EnumerationServices(
                domainId: domain,
                domainIdentifier: domainIdentifier,
                store: store,
                client: client
            )
        }

        private func enumerator(
            for identifier: NSFileProviderItemIdentifier
        ) throws -> NSFileProviderEnumerator {
            try EnumeratorFactory.make(for: identifier, services: services)
        }

        private static let initialPage = NSFileProviderPage(
            NSFileProviderPage.initialPageSortedByName as Data
        )

        /// `enumerateChanges` and `currentSyncAnchor` are `@optional` protocol members, so they
        /// are not reachable through `any NSFileProviderEnumerator` without unwrapping. The
        /// shipping type is `DriveEnumerator`, so the cast reaches exactly the code the system
        /// would call — the header's own note is that these are "marked optional for historical
        /// reasons, but are really required".
        private func changeEnumerator(
            for identifier: NSFileProviderItemIdentifier
        ) throws -> DriveEnumerator {
            try XCTUnwrap(enumerator(for: identifier) as? DriveEnumerator)
        }

        // MARK: - AC1 (clause 2)

        func testRootYieldsMyDriveBothSharedDrivesAndTrashAndNoBlobFile() throws {
            client.sharedDrives = [
                DriveSharedDrive(id: "drive-a", name: "Team A"),
                DriveSharedDrive(id: "drive-b", name: "Team B"),
            ]
            // A file at the account's own root, to prove it does not surface at `.rootContainer`.
            client.fileListPages["root"] = [
                DriveFileListPage(files: [EnumerationFixtures.file(id: "blob", name: "loose.bin")])
            ]

            let observer = RecordingEnumerationObserver()
            try enumerator(for: .rootContainer)
                .enumerateItems(for: observer, startingAt: Self.initialPage)
            observer.wait(self)

            XCTAssertNil(observer.error)
            XCTAssertEqual(observer.items.count, 4, "My Drive, two shared drives and Trash")
            XCTAssertEqual(
                Set(observer.filenames),
                ["My Drive", "Team A", "Team B", "Trash"]
            )
            XCTAssertEqual(
                Set(observer.identifiers).count,
                4,
                "four children need four distinct identifiers"
            )
            XCTAssertFalse(
                observer.filenames.contains("loose.bin"),
                """
                no blob file at root: the account's own files live under My Drive, and emitting \
                them at root as well would show every one of them twice
                """
            )
            XCTAssertTrue(
                observer.items.allSatisfy { $0.contentType == .folder },
                "every root child is a container"
            )
            XCTAssertTrue(
                observer.items.contains { $0.itemIdentifier == .trashContainer },
                "Trash is addressed by the framework's own identifier"
            )
        }

        // MARK: - AC2 (clause 9, 11)

        func testAFiveThousandChildFolderPagesAndUsesTheObserversSuggestedSize() throws {
            let suggested = 500
            let pages = stride(from: 0, to: 5_000, by: suggested).map { offset -> DriveFileListPage in
                let files = (offset..<min(offset + suggested, 5_000)).map {
                    EnumerationFixtures.file(id: "f\($0)", name: "f\($0).bin", parents: ["big"])
                }
                let isLast = offset + suggested >= 5_000
                return DriveFileListPage(
                    files: files,
                    nextPageToken: isLast ? nil : "page-\(offset + suggested)"
                )
            }
            client.fileListPages["big"] = pages

            var emitted: [String] = []
            var page: NSFileProviderPage? = Self.initialPage
            var requests = 0
            while let current = page {
                let observer = RecordingEnumerationObserver(suggestedPageSize: suggested)
                // A fresh enumerator per page is the harder case: it proves the continuation
                // lives in the page rather than in the enumerator's memory.
                try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("big")))
                    .enumerateItems(for: observer, startingAt: current)
                observer.wait(self)
                XCTAssertNil(observer.error)
                emitted.append(contentsOf: observer.filenames)
                page = observer.finishedPages.last ?? nil
                requests += 1
                XCTAssertLessThan(requests, 20, "runaway paging")
            }

            XCTAssertGreaterThan(requests, 1, "a 5,000-child folder cannot be one `files.list`")
            XCTAssertEqual(emitted.count, 5_000)
            XCTAssertEqual(Set(emitted).count, 5_000, "every child exactly once across the pages")

            let sizes = client.snapshot().fileListRequests.map(\.pageSize)
            XCTAssertEqual(Set(sizes), [suggested], "each request takes the observer's suggestion")
            XCTAssertTrue(sizes.allSatisfy { $0 <= DriveLimits.maximumPageSize })
            XCTAssertEqual(
                try store.syncStatus(domainId: domain)?.lastPageSize,
                suggested,
                "clause 9 — the size actually used is readable from the shared store"
            )
        }

        func testAnObserverOfferingNoSuggestionGetsTheDefaultOfTwoHundred() throws {
            client.fileListPages["f1"] = [DriveFileListPage(files: [])]
            let observer = RecordingEnumerationObserver()  // `suggestedPageSize` reports 0.
            try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("f1")))
                .enumerateItems(for: observer, startingAt: Self.initialPage)
            observer.wait(self)

            XCTAssertEqual(client.snapshot().fileListRequests.map(\.pageSize), [200])
            XCTAssertEqual(try store.syncStatus(domainId: domain)?.lastPageSize, 200)
        }

        func testASuggestionAboveDrivesMaximumIsClampedRatherThanSent() throws {
            client.fileListPages["f1"] = [DriveFileListPage(files: [])]
            let observer = RecordingEnumerationObserver(suggestedPageSize: 9_000)
            try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("f1")))
                .enumerateItems(for: observer, startingAt: Self.initialPage)
            observer.wait(self)
            XCTAssertEqual(
                client.snapshot().fileListRequests.map(\.pageSize),
                [DriveLimits.maximumPageSize]
            )
        }

        // MARK: - AC9 (clause 6) through the enumerator

        func testCollidingSiblingsEnumerateWithDistinctNamesAndTheSameAssignmentEveryRun() throws {
            let files = [
                EnumerationFixtures.file(id: "b-id", name: "report.pdf", parents: ["dir"]),
                EnumerationFixtures.file(id: "a-id", name: "Report.pdf", parents: ["dir"]),
            ]
            client.fileListPages["dir"] = [DriveFileListPage(files: files)]

            let first = RecordingEnumerationObserver()
            try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("dir")))
                .enumerateItems(for: first, startingAt: Self.initialPage)
            first.wait(self)
            XCTAssertNil(first.error)
            XCTAssertEqual(Set(first.filenames).count, 2, "no filenameCollision may be provoked")
            XCTAssertEqual(Set(first.identifiers).count, 2)

            // A second machine: a fresh store and a fresh enumerator over the same corpus.
            let made = try EnumerationFixtures.makeStore()
            defer {
                made.store.close()
                try? FileManager.default.removeItem(at: made.directory)
            }
            let secondClient = RecordingDriveClient()
            secondClient.fileListPages["dir"] = [DriveFileListPage(files: files.reversed())]
            let second = RecordingEnumerationObserver()
            try EnumeratorFactory.make(
                for: NSFileProviderItemIdentifier(folderIdentifier("dir")),
                services: EnumerationServices(
                    domainId: domain,
                    domainIdentifier: domainIdentifier,
                    store: made.store,
                    client: secondClient
                )
            )
            .enumerateItems(for: second, startingAt: Self.initialPage)
            second.wait(self)

            func assignment(_ observer: RecordingEnumerationObserver) -> [String: String] {
                Dictionary(
                    uniqueKeysWithValues: observer.items.map {
                        ($0.itemIdentifier.rawValue, $0.filename)
                    }
                )
            }
            XCTAssertEqual(
                assignment(first),
                assignment(second),
                """
                the same account enumerated on a second machine must produce the identical \
                name-to-fileId assignment — distinctness alone would pass a scheme that renames \
                files under the user
                """
            )
        }

        // MARK: - AC3 / AC18 (clause 5) on the bytes the enumerator emits

        func testARenameChangesMetadataVersionAndLeavesEverythingElseIdentical() throws {
            let before = EnumerationFixtures.file(id: "f1", name: "before.bin", parents: ["dir"])
            client.fileListPages["dir"] = [DriveFileListPage(files: [before])]
            let firstObserver = RecordingEnumerationObserver()
            try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("dir")))
                .enumerateItems(for: firstObserver, startingAt: Self.initialPage)
            firstObserver.wait(self)
            let original = try XCTUnwrap(firstObserver.items.first)
            let originalVersion = original.itemVersion!

            var renamed = before
            renamed.name = "after.bin"
            renamed.version = 2
            client.fileListPages["dir"] = [DriveFileListPage(files: [renamed])]
            let secondObserver = RecordingEnumerationObserver()
            try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("dir")))
                .enumerateItems(for: secondObserver, startingAt: Self.initialPage)
            secondObserver.wait(self)
            let after = try XCTUnwrap(secondObserver.items.first)
            let afterVersion = after.itemVersion!

            XCTAssertEqual(after.itemIdentifier, original.itemIdentifier, "identity survives a rename")
            XCTAssertEqual(after.filename, "after.bin")
            XCTAssertEqual(
                afterVersion.contentVersion,
                originalVersion.contentVersion,
                """
                byte-identical contentVersion across a rename. Drive's `version` moves on every \
                server-side change, so a mapping that included it would make the system treat \
                every rename as a content change and re-fetch the bytes.
                """
            )
            XCTAssertNotEqual(afterVersion.metadataVersion, originalVersion.metadataVersion)
            XCTAssertEqual(after.documentSize, original.documentSize)
            XCTAssertEqual(after.parentItemIdentifier, original.parentItemIdentifier)
            XCTAssertLessThanOrEqual(afterVersion.contentVersion.count, 128)
            XCTAssertLessThanOrEqual(afterVersion.metadataVersion.count, 128)
        }

        func testAMoveChangesTheParentAndKeepsIdentityAndContentVersion() throws {
            let before = EnumerationFixtures.file(id: "f1", name: "f.bin", parents: ["dir-a"])
            client.fileListPages["dir-a"] = [DriveFileListPage(files: [before])]
            let firstObserver = RecordingEnumerationObserver()
            try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("dir-a")))
                .enumerateItems(for: firstObserver, startingAt: Self.initialPage)
            firstObserver.wait(self)
            let original = try XCTUnwrap(firstObserver.items.first)

            var moved = before
            moved.parents = ["dir-b"]
            moved.version = 2
            client.fileListPages["dir-b"] = [DriveFileListPage(files: [moved])]
            let secondObserver = RecordingEnumerationObserver()
            try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("dir-b")))
                .enumerateItems(for: secondObserver, startingAt: Self.initialPage)
            secondObserver.wait(self)
            let after = try XCTUnwrap(secondObserver.items.first)

            XCTAssertEqual(after.itemIdentifier, original.itemIdentifier)
            XCTAssertEqual(after.filename, original.filename)
            XCTAssertEqual(after.documentSize, original.documentSize)
            XCTAssertEqual(after.itemVersion!.contentVersion, original.itemVersion!.contentVersion)
            XCTAssertNotEqual(after.parentItemIdentifier, original.parentItemIdentifier)
            XCTAssertNotEqual(
                after.itemVersion!.metadataVersion,
                original.itemVersion!.metadataVersion,
                "clause 5 derives metadataVersion from `parents`, so a move must move it"
            )
        }

        // MARK: - AC17 (clause 7)

        func testAMultiParentFileLandsUnderTheSameCanonicalParentEveryTime() throws {
            let multi = EnumerationFixtures.file(
                id: "multi",
                name: "shared.bin",
                parents: ["zeta", "alpha", "middle"]
            )
            for attempt in 0..<3 {
                let made = try EnumerationFixtures.makeStore()
                defer {
                    made.store.close()
                    try? FileManager.default.removeItem(at: made.directory)
                }
                let localClient = RecordingDriveClient()
                localClient.fileListPages["alpha"] = [DriveFileListPage(files: [multi])]
                let observer = RecordingEnumerationObserver()
                try EnumeratorFactory.make(
                    for: NSFileProviderItemIdentifier(folderIdentifier("alpha")),
                    services: EnumerationServices(
                        domainId: domain,
                        domainIdentifier: domainIdentifier,
                        store: made.store,
                        client: localClient
                    )
                )
                .enumerateItems(for: observer, startingAt: Self.initialPage)
                observer.wait(self)

                let item = try XCTUnwrap(observer.items.first, "attempt \(attempt)")
                XCTAssertEqual(
                    item.parentItemIdentifier.rawValue,
                    folderIdentifier("alpha"),
                    """
                    attempt \(attempt): the canonical parent is the lowest-sorting parent id, and \
                    it must be the same one on every run — a non-deterministic choice makes items \
                    move between folders on successive enumerations
                    """
                )
            }
        }

        // MARK: - AC13 on the bytes handed to the observer

        func testTheAnchorAndEveryPageHandedToAnObserverAreInsideFiveHundredBytes() throws {
            // Ten shared drives, each with a maximum-length token, is the case that would break a
            // token-carrying anchor.
            client.sharedDrives = (0..<10).map { DriveSharedDrive(id: "drive-\($0)", name: "D\($0)") }
            let longToken = String(repeating: "t", count: 2_048)
            for index in 0..<11 {
                try store.persistChangeLogToken(
                    domainId: domain,
                    scope: index == 0
                        ? ChangeLogScope.userLog.storeScope
                        : ChangeLogScope.sharedDrive("drive-\(index - 1)").storeScope,
                    cursor: longToken
                )
            }
            client.fileListPages["dir"] = [
                DriveFileListPage(
                    files: [EnumerationFixtures.file(id: "f1", name: "f1.bin", parents: ["dir"])],
                    nextPageToken: longToken
                )
            ]

            let enumeration = RecordingEnumerationObserver()
            try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("dir")))
                .enumerateItems(for: enumeration, startingAt: Self.initialPage)
            enumeration.wait(self)
            let page = try XCTUnwrap(enumeration.finishedPages.last ?? nil)
            XCTAssertLessThanOrEqual(
                page.rawValue.count,
                PageCursor.pageByteLimit,
                "a page over 500 bytes silently interrupts the enumeration"
            )

            let anchorExpectation = expectation(description: "anchor")
            var anchorBytes: Data?
            try changeEnumerator(for: .workingSet).currentSyncAnchor { anchor in
                anchorBytes = anchor?.rawValue
                anchorExpectation.fulfill()
            }
            wait(for: [anchorExpectation], timeout: 5)
            let bytes = try XCTUnwrap(anchorBytes)
            XCTAssertLessThanOrEqual(
                bytes.count,
                EnumerationAnchor.syncAnchorByteLimit,
                """
                eleven change-log tokens serialised together are far past the cap, and an \
                oversized anchor is treated as permanently expired with no error reported — the \
                domain would re-enumerate forever and never say why
                """
            )
            XCTAssertEqual(bytes.count, EnumerationAnchor.encodedByteCount)
        }

        /// Clause 12 — nil before any token exists.
        func testTheAnchorIsNilUntilAChangeLogTokenExists() throws {
            let before = expectation(description: "before")
            var beforeAnchor: NSFileProviderSyncAnchor?
            try changeEnumerator(for: .workingSet).currentSyncAnchor {
                beforeAnchor = $0
                before.fulfill()
            }
            wait(for: [before], timeout: 5)
            XCTAssertNil(beforeAnchor)

            try store.persistChangeLogToken(
                domainId: domain,
                scope: ChangeLogScope.userLog.storeScope,
                cursor: "t"
            )
            let after = expectation(description: "after")
            var afterAnchor: NSFileProviderSyncAnchor?
            try changeEnumerator(for: .workingSet).currentSyncAnchor {
                afterAnchor = $0
                after.fulfill()
            }
            wait(for: [after], timeout: 5)
            XCTAssertNotNil(afterAnchor)
        }

        // MARK: - Clause 10

        func testAPageWhoseSpilledCursorIsGoneReportsPageExpiredRatherThanAnEmptyPage() throws {
            let unknown = PageCursor.encode(driveToken: String(repeating: "x", count: 4_000))
            let observer = RecordingEnumerationObserver()
            // The page names a spill key the store never received.
            try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("dir")))
                .enumerateItems(for: observer, startingAt: NSFileProviderPage(unknown.page))
            observer.wait(self)

            let error = try XCTUnwrap(observer.error as NSError?)
            XCTAssertEqual(error.domain, NSFileProviderErrorDomain)
            XCTAssertEqual(
                error.code,
                NSFileProviderError.pageExpired.rawValue,
                """
                asserted on the code's value and the call site: `.pageExpired` and \
                `.syncAnchorExpired` are the same raw value (-1002), so no test can tell them \
                apart by name
                """
            )
            XCTAssertEqual(
                NSFileProviderError.pageExpired.rawValue,
                NSFileProviderError.syncAnchorExpired.rawValue,
                "the SDK defines one as the other; a test that distinguished them would be lying"
            )
            XCTAssertTrue(
                observer.items.isEmpty,
                "never a partial or empty page — that would tell the system the folder had ended"
            )
        }

        // MARK: - AC5 (clause 17) at the enumerator

        func testAnAnchorFromBeforeADiscardedTokenIsAnsweredWithSyncAnchorExpired() throws {
            try store.persistChangeLogToken(
                domainId: domain,
                scope: ChangeLogScope.userLog.storeScope,
                cursor: "token"
            )
            try store.applyEnumerationDelta(
                EnumerationDelta(
                    domainId: domain,
                    upserts: [
                        ItemMapping.item(
                            from: EnumerationFixtures.file(id: "f1", name: "f1.bin"),
                            domainId: domain,
                            emittedName: "f1.bin",
                            driveId: nil
                        )
                    ]
                )
            )
            let stale = EnumerationAnchor(
                generation: try XCTUnwrap(try store.syncStatus(domainId: domain)).anchorGeneration
            )

            // Drive rejects the token: clause 17 discards it and every outstanding anchor with it.
            try store.discardChangeLogToken(
                domainId: domain,
                scope: ChangeLogScope.userLog.storeScope
            )

            let observer = RecordingChangeObserver()
            try changeEnumerator(for: .workingSet)
                .enumerateChanges(for: observer, from: NSFileProviderSyncAnchor(stale.data))
            observer.wait(self)

            let error = try XCTUnwrap(observer.error as NSError?)
            XCTAssertEqual(error.domain, NSFileProviderErrorDomain)
            XCTAssertEqual(error.code, -1002)
            XCTAssertEqual(error.code, NSFileProviderError.syncAnchorExpired.rawValue)
            XCTAssertNotNil(
                try store.item(domainId: domain, fileId: "f1"),
                "item rows survive the discard and are reconciled by the re-enumeration"
            )
        }

        func testAnAnchorInAForeignEncodingIsExpiredRatherThanMisread() throws {
            let observer = RecordingChangeObserver()
            try changeEnumerator(for: .workingSet)
                .enumerateChanges(
                    for: observer,
                    from: NSFileProviderSyncAnchor(Data("not-ours".utf8))
                )
            observer.wait(self)
            XCTAssertEqual((observer.error as NSError?)?.code, -1002)
        }

        // MARK: - AC8 / clause 15, 16 — delivery through the working set

        func testAMaterializedItemsChangeIsDeliveredThroughTheWorkingSetWithNoFolderListing()
            throws
        {
            let file = EnumerationFixtures.file(id: "mat", name: "mat.bin", parents: ["dir"])
            var row = ItemMapping.item(
                from: file,
                domainId: domain,
                emittedName: "mat.bin",
                driveId: nil
            )
            row.isMaterialized = true
            try store.applyEnumerationDelta(
                EnumerationDelta(domainId: domain, upserts: [row], workingSetAdditions: ["mat"])
            )
            try store.persistChangeLogToken(
                domainId: domain,
                scope: ChangeLogScope.userLog.storeScope,
                cursor: "token"
            )
            let anchorBefore = EnumerationAnchor(
                generation: try XCTUnwrap(try store.syncStatus(domainId: domain)).anchorGeneration
            )

            // The remote content changes: a new checksum, same identity.
            var changed = file
            changed.md5Checksum = "0000000000000000000000000000abcd"
            changed.headRevisionId = "rev-2"
            changed.version = 2
            let updated = ItemMapping.item(
                from: changed,
                domainId: domain,
                emittedName: "mat.bin",
                driveId: nil
            )
            try store.applyEnumerationDelta(
                EnumerationDelta(domainId: domain, upserts: [updated], workingSetAdditions: ["mat"])
            )

            let observer = RecordingChangeObserver()
            try changeEnumerator(for: .workingSet)
                .enumerateChanges(for: observer, from: NSFileProviderSyncAnchor(anchorBefore.data))
            observer.wait(self)

            XCTAssertNil(observer.error)
            XCTAssertEqual(observer.updated.map(\.filename), ["mat.bin"])
            XCTAssertNotEqual(
                observer.updated.first?.itemVersion?.contentVersion,
                row.contentVersion.data(using: .utf8),
                "the delivered item carries the new content version"
            )
            XCTAssertTrue(
                client.snapshot().fileListRequests.isEmpty,
                """
                no enumerator was created for the containing folder and no `files.list` was issued \
                against it — the working set is the delivery mechanism, not a folder refresh
                """
            )
            XCTAssertEqual(observer.anchors.last?.moreComing, false)
        }

        /// Clause 16 through the observer: a trash is a `didUpdate` re-parent, a permanent removal
        /// is a `didDeleteItems`. Conflating them is the defect this asserts against.
        func testTrashReportsAnUpdateAndPermanentRemovalReportsADelete() throws {
            for fileId in ["trashme", "deleteme"] {
                var row = ItemMapping.item(
                    from: EnumerationFixtures.file(id: fileId, name: "\(fileId).bin", parents: ["dir"]),
                    domainId: domain,
                    emittedName: "\(fileId).bin",
                    driveId: nil
                )
                row.isMaterialized = true
                try store.applyEnumerationDelta(
                    EnumerationDelta(
                        domainId: domain,
                        upserts: [row],
                        workingSetAdditions: [fileId]
                    )
                )
            }
            try store.persistChangeLogToken(
                domainId: domain,
                scope: ChangeLogScope.userLog.storeScope,
                cursor: "token"
            )
            let anchorBefore = EnumerationAnchor(
                generation: try XCTUnwrap(try store.syncStatus(domainId: domain)).anchorGeneration
            )

            let trashed = ItemMapping.item(
                from: EnumerationFixtures.file(
                    id: "trashme",
                    name: "trashme.bin",
                    parents: ["dir"],
                    trashed: true
                ),
                domainId: domain,
                emittedName: "trashme.bin",
                driveId: nil
            )
            try store.applyEnumerationDelta(
                EnumerationDelta(
                    domainId: domain,
                    upserts: [trashed],
                    deletions: ["deleteme"],
                    workingSetAdditions: ["trashme"]
                )
            )

            let observer = RecordingChangeObserver()
            try changeEnumerator(for: .workingSet)
                .enumerateChanges(for: observer, from: NSFileProviderSyncAnchor(anchorBefore.data))
            observer.wait(self)

            let update = try XCTUnwrap(observer.updated.first { $0.filename == "trashme.bin" })
            XCTAssertEqual(
                update.parentItemIdentifier,
                .trashContainer,
                "a trash is a re-parent reported through didUpdate, never a deletion"
            )
            XCTAssertTrue(
                observer.deleted.contains { $0.rawValue.hasSuffix(":deleteme") },
                "a permanent removal is reported through didDeleteItems"
            )
            XCTAssertFalse(
                observer.deleted.contains { $0.rawValue.hasSuffix(":trashme") },
                "the trashed file must not also be deleted, or it vanishes from the trash too"
            )
        }

        /// Clause 15 — intermediate batches carry `moreComing: true`, the last one `false`, and the
        /// batch never stops halfway through a generation.
        func testChangesArePagedWithMoreComingUntilTheFinalBatch() throws {
            try store.persistChangeLogToken(
                domainId: domain,
                scope: ChangeLogScope.userLog.storeScope,
                cursor: "token"
            )
            for index in 0..<6 {
                var row = ItemMapping.item(
                    from: EnumerationFixtures.file(id: "f\(index)", name: "f\(index).bin"),
                    domainId: domain,
                    emittedName: "f\(index).bin",
                    driveId: nil
                )
                row.isMaterialized = true
                try store.applyEnumerationDelta(
                    EnumerationDelta(
                        domainId: domain,
                        upserts: [row],
                        workingSetAdditions: ["f\(index)"]
                    )
                )
            }

            var anchor = NSFileProviderSyncAnchor(EnumerationAnchor(generation: 0).data)
            var seen: [String] = []
            var batches = 0
            var sawMoreComing = false
            while batches < 10 {
                let observer = RecordingChangeObserver(suggestedBatchSize: 2)
                try changeEnumerator(for: .workingSet).enumerateChanges(for: observer, from: anchor)
                // A `moreComing: true` batch does not fulfil the expectation, so the observer is
                // read directly rather than waited on.
                XCTAssertNil(observer.error)
                let last = try XCTUnwrap(observer.anchors.last)
                seen.append(contentsOf: observer.updated.map(\.filename))
                anchor = last.anchor
                batches += 1
                if last.moreComing { sawMoreComing = true } else { break }
            }

            XCTAssertTrue(sawMoreComing, "six changes at a batch size of two must page")
            XCTAssertEqual(Set(seen).count, 6, "every change is delivered exactly once")
            XCTAssertGreaterThan(batches, 1)
        }

        // MARK: - Trash (clause 1, A3)

        func testTheTrashEnumeratorQueriesTrashedFilesAndIsReadOnly() throws {
            client.trashPages = [
                DriveFileListPage(
                    files: [
                        EnumerationFixtures.file(
                            id: "t1",
                            name: "gone.bin",
                            parents: ["dir"],
                            trashed: true
                        )
                    ]
                )
            ]
            let observer = RecordingEnumerationObserver()
            try enumerator(for: .trashContainer)
                .enumerateItems(for: observer, startingAt: Self.initialPage)
            observer.wait(self)

            XCTAssertNil(observer.error)
            XCTAssertEqual(observer.filenames, ["gone.bin"])
            XCTAssertEqual(observer.items.first?.parentItemIdentifier, .trashContainer)
            XCTAssertEqual(
                client.snapshot().fileListRequests.first?.trashedOnly,
                true,
                "Drive's trash is a flag on the file, not a folder, so the query is corpus-wide"
            )
        }

        // MARK: - Clause 26/27

        func testProgressCountsAreWrittenAsPlainIntegersWithAnEstimateFlag() throws {
            client.fileListPages["dir"] = [
                DriveFileListPage(
                    files: [
                        EnumerationFixtures.file(id: "a", name: "a.bin", parents: ["dir"]),
                        EnumerationFixtures.file(
                            id: "sub",
                            name: "sub",
                            parents: ["dir"],
                            mimeType: DriveMimeType.folder,
                            md5: nil
                        ),
                    ]
                )
            ]
            let observer = RecordingEnumerationObserver()
            try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("dir")))
                .enumerateItems(for: observer, startingAt: Self.initialPage)
            observer.wait(self)

            let status = try XCTUnwrap(try store.syncStatus(domainId: domain))
            XCTAssertEqual(status.enumeratedCount, 2, "metadata records, counted plainly")
            XCTAssertEqual(status.containersKnown, 1, "the sub-folder is a container to come")
            XCTAssertEqual(status.containersEnumerated, 1)
            XCTAssertTrue(
                status.totalIsEstimate,
                "no Drive endpoint returns a total, so the surface must be able to say 'about'"
            )
            XCTAssertNotNil(status.estimatedTotal)
        }

        // MARK: - Factory

        func testAnUnknownContainerIdentifierIsNoSuchItemRatherThanAnEmptyEnumeration() {
            XCTAssertThrowsError(
                try enumerator(for: NSFileProviderItemIdentifier("not-ours"))
            ) { error in
                XCTAssertEqual((error as NSError).code, NSFileProviderError.noSuchItem.rawValue)
            }
        }

        func testEachContainerKindGetsItsOwnEnumerator() throws {
            XCTAssertTrue(try enumerator(for: .rootContainer) is RootEnumerator)
            XCTAssertTrue(try enumerator(for: .workingSet) is WorkingSetEnumerator)
            XCTAssertTrue(try enumerator(for: .trashContainer) is TrashEnumerator)
            XCTAssertTrue(
                try enumerator(for: NSFileProviderItemIdentifier(folderIdentifier("dir")))
                    is FolderEnumerator
            )
        }

        private func folderIdentifier(_ fileId: String) -> String {
            DriveItemIdentifier(
                domainIdentifier: domainIdentifier,
                driveId: nil,
                fileId: fileId
            )!
            .rawValue
        }
    }
#endif
