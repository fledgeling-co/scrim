#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore
    import UniformTypeIdentifiers

    /// Clause 2 — `.rootContainer`.
    ///
    /// Returns "My Drive", one container per shared drive the account can see, and Trash, as
    /// distinct children. **No blob file is emitted at root**: a Drive account's own files live
    /// under My Drive, and emitting them at root as well would make every one of them appear twice.
    ///
    /// My Drive and the shared drives are rows in the store rather than a list assembled here, so
    /// a shared drive appearing or disappearing travels through the change journal like any other
    /// change and `enumerateChanges` needs no special case for the root. Trash is appended because
    /// it always exists and never changes; a row for it would be a fact nobody could ever update.
    public final class RootEnumerator: DriveEnumerator {
        public override func enumerateItems(
            for observer: NSFileProviderEnumerationObserver,
            startingAt page: NSFileProviderPage
        ) {
            Task {
                do {
                    try await self.refreshSharedDrives()
                    let rows = try self.store.itemPage(
                        domainId: self.domainId,
                        parentId: EnumerationContainer.rootSentinel,
                        after: nil,
                        limit: StoreTuning.defaultPageSize
                    )
                    var children: [NSFileProviderItem] = rows.map {
                        EnumeratedItem(row: $0, domainIdentifier: self.domainIdentifier)
                    }
                    children.append(TrashContainerItem())
                    observer.didEnumerate(children)
                    self.recordContainerComplete()
                    // Root is bounded by the number of shared drives an account can see, so it is
                    // one page by construction rather than by a decision to stop early.
                    observer.finishEnumerating(upTo: nil)
                } catch {
                    observer.finishEnumeratingWithError(error)
                }
            }
        }

        override func includes(_ entry: ChangeJournalEntry) -> Bool {
            entry.parentId == EnumerationContainer.rootSentinel
        }

        private func refreshSharedDrives() async throws {
            var discovered: [DriveSharedDrive] = []
            var pageToken: String?
            repeat {
                let page = try await client.listSharedDrives(pageToken: pageToken, pageSize: 100)
                discovered.append(contentsOf: page.drives)
                pageToken = page.nextPageToken
            } while pageToken != nil

            let existing = try store.itemPage(
                domainId: domainId,
                parentId: EnumerationContainer.rootSentinel,
                after: nil,
                limit: StoreTuning.defaultPageSize
            )
            let byId = Dictionary(uniqueKeysWithValues: existing.map { ($0.fileId, $0) })
            let wanted = RootChildren.rows(domainId: domainId, sharedDrives: discovered)

            var delta = EnumerationDelta(domainId: domainId)
            for row in wanted where !RootChildren.matches(byId[row.fileId], row) {
                delta.upserts.append(row)
            }
            for row in existing where !wanted.contains(where: { $0.fileId == row.fileId }) {
                delta.deletions.append(row.fileId)
            }
            if !delta.isEmpty { try store.applyEnumerationDelta(delta) }
        }
    }

    /// The Trash child of root. Synthetic: it has no Drive resource behind it, so it is built
    /// rather than stored, and its identifier is the framework's own `.trashContainer` — which is
    /// what makes a trashed item's `parentItemIdentifier` point at something the system already
    /// understands.
    public final class TrashContainerItem: NSObject, NSFileProviderItem {
        public var itemIdentifier: NSFileProviderItemIdentifier { .trashContainer }
        public var parentItemIdentifier: NSFileProviderItemIdentifier { .rootContainer }
        public var filename: String { "Trash" }
        public var contentType: UTType { .folder }
        public var capabilities: NSFileProviderItemCapabilities {
            // A3 — trash is read-only in this release: it enumerates, and restore and permanent
            // delete are not built. Advertising more would let Finder offer actions that fail.
            [.allowsReading, .allowsContentEnumerating]
        }
        public var itemVersion: NSFileProviderItemVersion {
            NSFileProviderItemVersion(
                contentVersion: Data("trash".utf8),
                metadataVersion: Data("trash".utf8)
            )
        }
    }

    /// Clause 9 — a Drive folder, or a shared drive's own root.
    public final class FolderEnumerator: DriveEnumerator {
        private let driveId: String?

        public init(
            folderId: String,
            domainId: String,
            domainIdentifier: String,
            driveId: String?,
            store: ExtensionStoring,
            client: DriveListing
        ) {
            self.driveId = driveId
            super.init(
                container: .folder(folderId),
                domainId: domainId,
                domainIdentifier: domainIdentifier,
                store: store,
                client: client
            )
        }

        public override func enumerateItems(
            for observer: NSFileProviderEnumerationObserver,
            startingAt page: NSFileProviderPage
        ) {
            guard case let .folder(folderId) = container else {
                observer.finishEnumeratingWithError(Self.unsupported)
                return
            }
            // Clause 9 — the observer's suggestion when it offers one, 200 when it does not, and
            // never above Drive's maximum of 1,000. `suggestedPageSize` is an `@optional` protocol
            // property: absent and reported as `0` are both normal, and both land on the default.
            let pageSize = DriveLimits.pageSize(suggested: observer.suggestedPageSize)
            let token = driveToken(from: page)
            // A page that named a spilled cursor the store no longer holds cannot be continued.
            // Clause 10 — that is `pageExpired`, never a partial or empty page, which would tell
            // the system the folder had ended.
            if token == nil, !PageCursor.isInitialPage(page.rawValue) {
                observer.finishEnumeratingWithError(Self.pageExpired)
                return
            }

            Task {
                do {
                    let listing = try await self.client.listFiles(
                        DriveFileListRequest(
                            parentId: folderId,
                            pageSize: pageSize,
                            pageToken: token,
                            driveId: self.driveId
                        )
                    )
                    // Clause 11 — written and handed on before the next page is asked for. The
                    // enumerator holds one page, never a folder.
                    let items = try self.persist(
                        listing.files,
                        parentId: folderId,
                        driveId: self.driveId,
                        pageSize: pageSize
                    )
                    observer.didEnumerate(items)
                    let next = self.encodePage(driveToken: listing.nextPageToken)
                    if next == nil { self.recordContainerComplete() }
                    observer.finishEnumerating(upTo: next)
                } catch {
                    observer.finishEnumeratingWithError(error)
                }
            }
        }
    }

    /// Clause 1 and A3 — `.trashContainer`, read-only.
    ///
    /// A trashed item is a re-parent rather than a deletion, so this container's members are the
    /// rows whose stored parent is the trash sentinel. The Drive query is a corpus-wide
    /// `trashed = true` rather than a listing of a folder, because Drive's trash is a flag on the
    /// file and not a place.
    public final class TrashEnumerator: DriveEnumerator {
        public override func enumerateItems(
            for observer: NSFileProviderEnumerationObserver,
            startingAt page: NSFileProviderPage
        ) {
            let pageSize = DriveLimits.pageSize(suggested: observer.suggestedPageSize)
            let token = driveToken(from: page)
            if token == nil, !PageCursor.isInitialPage(page.rawValue) {
                observer.finishEnumeratingWithError(Self.pageExpired)
                return
            }

            Task {
                do {
                    let listing = try await self.client.listFiles(
                        DriveFileListRequest(
                            parentId: EnumerationContainer.trashSentinel,
                            pageSize: pageSize,
                            pageToken: token,
                            trashedOnly: true
                        )
                    )
                    let items = try self.persist(
                        listing.files,
                        parentId: EnumerationContainer.trashSentinel,
                        driveId: nil,
                        pageSize: pageSize
                    )
                    observer.didEnumerate(items)
                    let next = self.encodePage(driveToken: listing.nextPageToken)
                    if next == nil { self.recordContainerComplete() }
                    observer.finishEnumerating(upTo: next)
                } catch {
                    observer.finishEnumeratingWithError(error)
                }
            }
        }

        override func includes(_ entry: ChangeJournalEntry) -> Bool {
            entry.parentId == EnumerationContainer.trashSentinel
        }
    }

    /// Clause 20 and 21 — `.workingSet`.
    ///
    /// The working set is a **membership set, not a folder**, and it is the delivery mechanism for
    /// every change the user sees: on a replicated extension the system ignores per-container
    /// signals and "will automatically propagate working set changes to the UI"
    /// (`NSFileProviderManager.h`). A change to an item that is in no working set therefore
    /// reaches the UI only when its folder is next enumerated — which is why clause 20's
    /// membership rules are load-bearing for correctness rather than for tidiness.
    ///
    /// It enumerates entirely out of the store: every item in the set is one this extension has
    /// already written a row for, so there is no Drive call here and none is wanted — the working
    /// set is enumerated in the background and must not cost a round trip per pass.
    public final class WorkingSetEnumerator: DriveEnumerator {
        public override func enumerateItems(
            for observer: NSFileProviderEnumerationObserver,
            startingAt page: NSFileProviderPage
        ) {
            let pageSize = DriveLimits.pageSize(suggested: observer.suggestedPageSize)
            // The working set pages out of the store, so the cursor is the last `file_id` emitted
            // rather than a Drive token — the same encoding, a different meaning, and it never
            // leaves this class.
            let after = driveToken(from: page)
            do {
                let fileIds = try store.workingSetPage(
                    domainId: domainId,
                    after: after,
                    limit: pageSize
                )
                let rows = try fileIds.compactMap {
                    try store.item(domainId: domainId, fileId: $0)
                }
                observer.didEnumerate(
                    rows.map { EnumeratedItem(row: $0, domainIdentifier: domainIdentifier) }
                )
                let next = fileIds.count == pageSize ? fileIds.last : nil
                observer.finishEnumerating(upTo: encodePage(driveToken: next))
            } catch {
                observer.finishEnumeratingWithError(error)
            }
        }

        /// Everything the delta touched that is a working-set member — including a deletion, whose
        /// membership the journal captured before the row went.
        override func includes(_ entry: ChangeJournalEntry) -> Bool {
            entry.inWorkingSet
        }
    }
#endif
