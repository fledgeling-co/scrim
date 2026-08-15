#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// The shared machinery behind the four enumerator kinds (clause 1).
    ///
    /// Enumerators are deliberately thin. Everything interesting — change application, name
    /// disambiguation, the anchor encoding, the signalling decision — lives in the pure layer and
    /// is tested there; what is left here is paging, the two observer protocols, and the rule that
    /// decides when an anchor is too old to answer.
    ///
    /// **Nothing accumulates a container in memory** (clause 11). Each page is written to the
    /// shared store and handed to the observer before the next is requested, so peak memory is a
    /// page rather than a folder — which is what makes a 100,000-item domain enumerable inside an
    /// extension with no documented memory limit and therefore no safety margin to spend.
    public class DriveEnumerator: NSObject, NSFileProviderEnumerator {
        let container: EnumerationContainer
        let domainId: String
        let domainIdentifier: String
        let store: ExtensionStoring
        let client: DriveListing

        public init(
            container: EnumerationContainer,
            domainId: String,
            domainIdentifier: String,
            store: ExtensionStoring,
            client: DriveListing
        ) {
            self.container = container
            self.domainId = domainId
            self.domainIdentifier = domainIdentifier
            self.store = store
            self.client = client
            super.init()
        }

        public func invalidate() {}

        /// SCR-0009 clause 13 — rows to items, carrying their decorations.
        ///
        /// **Every item the extension emits goes through here.** A decoration change is a metadata
        /// change and reaches Finder by the item being re-read, so an emit path that skipped this
        /// would return an item with no badge and no error — indistinguishable, from outside, from
        /// an item that has nothing to show.
        ///
        /// Three statements per page, not per item (A5, and SCR-0005 AC8's page budget). A
        /// failure to read is not a failure to enumerate: the row is still the user's file, so it
        /// is emitted undecorated rather than dropped.
        func decorated(_ rows: [Item]) -> [EnumeratedItem] {
            let inputs =
                (try? StoreDecorationSource(store: store).inputs(domainId: domainId, rows: rows))
                ?? [:]
            // SCR-0019 R5 — one statement per page, like the decoration reads beside it, and a
            // read of `pins` rather than of `pin_membership`: the eager content policy belongs to
            // the root and every descendant answers `.inherited`.
            let roots =
                (try? store.pinRoots(domainId: domainId, fileIds: rows.map(\.fileId))) ?? []
            // SCR-0011 clause 16 — the exportability question is answered *here*, ahead of the
            // menu, because a File Provider activation rule is a static `NSPredicate` in
            // `Info.plist` and cannot call an API at menu time. One read per page, like the two
            // above it.
            //
            // Nothing passed this before, so `canExport` took its `false` default on every item
            // and the `exportCopy` action's own rule (`.isTrue(key: canExport)`) could never be
            // satisfied: the menu item was unreachable no matter what Drive reported. The empty
            // catalogue still means "not exportable", which is the safe direction and is what an
            // account sees until `ExportFormatRefresh` has answered.
            let exports =
                (try? ExportFormatCatalog(formats: store.exportFormats(domainId: domainId)))
                ?? .empty
            return rows.map { row in
                EnumeratedItem(
                    row: row,
                    domainIdentifier: domainIdentifier,
                    decorations: inputs[row.fileId].map(DecorationResolver.decorations(for:)) ?? [],
                    canExport: exports.canExport(mimeType: row.mimeType),
                    isPinRoot: roots.contains(row.fileId)
                )
            }
        }

        public func enumerateItems(
            for observer: NSFileProviderEnumerationObserver,
            startingAt page: NSFileProviderPage
        ) {
            observer.finishEnumeratingWithError(Self.unsupported)
        }

        /// Clause 12 — nil before any change-log token exists, and the fixed-width generation key
        /// once one does. **Never the tokens themselves**: an account with ten shared drives has
        /// eleven of them, they would exceed the 500-byte cap, and an oversized anchor is treated
        /// as permanently expired with no error reported.
        public func currentSyncAnchor(
            completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void
        ) {
            guard let anchors = try? store.changeLogAnchors(domainId: domainId), !anchors.isEmpty
            else {
                completionHandler(nil)
                return
            }
            let generation = (try? store.syncStatus(domainId: domainId))?.anchorGeneration ?? 0
            completionHandler(
                NSFileProviderSyncAnchor(EnumerationAnchor(generation: generation).data)
            )
        }

        /// Clause 15 and 16 — the journal, replayed from the caller's anchor.
        ///
        /// Intermediate batches report `moreComing: true`; the final one reports `false` with the
        /// current generation. An anchor older than the retained window — because the journal was
        /// pruned, or because clause 17 discarded a rejected token — is answered with
        /// `syncAnchorExpired`, which is honest and expensive: the system responds by dropping all
        /// of its own cached data and re-enumerating from nil.
        public func enumerateChanges(
            for observer: NSFileProviderChangeObserver,
            from syncAnchor: NSFileProviderSyncAnchor
        ) {
            guard let anchor = EnumerationAnchor(data: syncAnchor.rawValue) else {
                observer.finishEnumeratingWithError(Self.syncAnchorExpired)
                return
            }
            guard let status = try? store.syncStatus(domainId: domainId) else {
                // No status row means nothing has ever been applied, so there is nothing this
                // anchor could be behind on.
                observer.finishEnumeratingChanges(
                    upTo: NSFileProviderSyncAnchor(EnumerationAnchor(generation: 0).data),
                    moreComing: false
                )
                return
            }
            guard anchor.generation >= status.oldestRetainedGeneration else {
                observer.finishEnumeratingWithError(Self.syncAnchorExpired)
                return
            }

            let batchSize = DriveLimits.pageSize(suggested: observer.suggestedBatchSize)
            let entries: [ChangeJournalEntry]
            do {
                entries = try store.changeJournalPage(
                    domainId: domainId,
                    afterGeneration: anchor.generation,
                    limit: batchSize
                )
            } catch {
                observer.finishEnumeratingWithError(error)
                return
            }

            guard !entries.isEmpty else {
                observer.finishEnumeratingChanges(
                    upTo: NSFileProviderSyncAnchor(
                        EnumerationAnchor(generation: status.anchorGeneration).data
                    ),
                    moreComing: false
                )
                return
            }

            // A generation is atomic: a batch must not stop halfway through one, or the anchor it
            // reports would claim changes it did not deliver. When the page filled up, the last
            // (possibly incomplete) generation is dropped — unless dropping it would leave nothing,
            // in which case the whole generation goes out and the batch is simply larger than the
            // suggested size.
            var batch = entries
            var upTo = entries[entries.count - 1].generation
            if entries.count >= batchSize {
                let trimmed = entries.filter { $0.generation < upTo }
                if let last = trimmed.last {
                    batch = trimmed
                    upTo = last.generation
                }
            }

            report(batch, to: observer)
            observer.finishEnumeratingChanges(
                upTo: NSFileProviderSyncAnchor(EnumerationAnchor(generation: upTo).data),
                moreComing: upTo < status.anchorGeneration
            )
        }

        /// Which journal entries this container reports. Overridden per kind; the base reports
        /// entries whose recorded parent is this container, which covers a move *out* as well as a
        /// move in — the journal stores the parent the item had at the moment of the change.
        func includes(_ entry: ChangeJournalEntry) -> Bool {
            guard let parent = container.storeParentId else { return false }
            return entry.parentId == parent
        }

        private func report(_ entries: [ChangeJournalEntry], to observer: NSFileProviderChangeObserver) {
            var updates: [NSFileProviderItem] = []
            var deletions: [NSFileProviderItemIdentifier] = []
            for entry in entries where includes(entry) {
                switch entry.kind {
                case .update:
                    // The journal records that a change happened; the row is the truth about what
                    // it now is. A row that has since gone is reported as a deletion rather than
                    // skipped, so the system does not keep an item nothing can describe.
                    if let row = (try? store.item(domainId: domainId, fileId: entry.fileId)) ?? nil {
                        updates.append(contentsOf: decorated([row]))
                    } else if let identifier = identifier(for: entry) {
                        deletions.append(identifier)
                    }
                case .delete:
                    if let identifier = identifier(for: entry) { deletions.append(identifier) }
                }
            }
            if !updates.isEmpty { observer.didUpdate(updates) }
            if !deletions.isEmpty { observer.didDeleteItems(withIdentifiers: deletions) }
        }

        private func identifier(for entry: ChangeJournalEntry) -> NSFileProviderItemIdentifier? {
            DriveItemIdentifier(
                domainIdentifier: domainIdentifier,
                driveId: entry.driveId,
                fileId: entry.fileId
            )
            .map { NSFileProviderItemIdentifier($0.rawValue) }
        }

        // MARK: - Shared paging helpers

        /// Clause 8 — one page per call, and a non-nil `NSFileProviderPage` whenever more remain.
        ///
        /// The page carries the Drive token and nothing that can grow unboundedly. Where the
        /// composed page would exceed the 500-byte cap the continuation is written to the store and
        /// the page carries a fixed-width key instead: an oversized page does not error, it
        /// *silently interrupts the enumeration*.
        func encodePage(driveToken: String?) -> NSFileProviderPage? {
            guard let driveToken else { return nil }
            let (data, spillKey) = PageCursor.encode(driveToken: driveToken)
            if let spillKey {
                try? store.upsertPageCursor(
                    PageCursorRecord(
                        domainId: domainId,
                        cursorKey: spillKey,
                        driveCursor: driveToken
                    )
                )
            }
            return NSFileProviderPage(data)
        }

        /// The Drive token a page stands for, or nil to start from the beginning.
        func driveToken(from page: NSFileProviderPage) -> String? {
            let raw = page.rawValue
            guard !PageCursor.isInitialPage(raw), let decoded = PageCursor.decode(raw) else {
                return nil
            }
            switch decoded {
            case let .inline(token):
                return token
            case let .spilled(key):
                return (try? store.pageCursor(domainId: domainId, cursorKey: key))?.driveCursor
            }
        }

        /// A page whose continuation the extension can no longer honour. Clause 10 —
        /// `NSFileProviderError.pageExpired`, never a partial or empty page.
        ///
        /// `.pageExpired` and `.syncAnchorExpired` are the **same raw value** (`-1002`) —
        /// `NSFileProviderError.h` defines one as the other — so no assertion can tell them apart
        /// by name and the two clauses differ by call site, not by code.
        static var pageExpired: NSError {
            NSError(domain: NSFileProviderErrorDomain, code: NSFileProviderError.pageExpired.rawValue)
        }

        static var syncAnchorExpired: NSError {
            NSError(
                domain: NSFileProviderErrorDomain,
                code: NSFileProviderError.syncAnchorExpired.rawValue
            )
        }

        static var unsupported: NSError {
            NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)
        }

        /// Writes one page of Drive files to the store and returns them as items, disambiguating
        /// names against the siblings the parent already holds (clause 6).
        ///
        /// The write happens before the observer sees the page, so an enumeration interrupted
        /// halfway leaves a store that agrees with what Finder was shown.
        func persist(
            _ files: [DriveFile],
            parentId: String,
            driveId: String?,
            pageSize: Int
        ) throws -> [NSFileProviderItem] {
            // Bounded by design (clause 11), and the bound is chosen so the part that must be
            // right stays right. Disambiguation orders colliding siblings by ascending `file_id`
            // and this read is ordered the same way, so the sibling that **keeps** its name is
            // always inside the window. In a folder with more than `defaultPageSize` children the
            // suffix a later colliding sibling receives could differ from what a whole-folder view
            // would assign; reading the whole folder to close that is exactly the accumulation
            // clause 11 forbids, so the narrower guarantee is the one taken.
            let known =
                (try? store.itemPage(
                    domainId: domainId,
                    parentId: parentId,
                    after: nil,
                    limit: StoreTuning.defaultPageSize
                ))
                ?? []
            var siblings = known.map { NameDisambiguator.Sibling(fileId: $0.fileId, name: $0.name) }
            for file in files {
                siblings.removeAll(where: { $0.fileId == file.id })
                siblings.append(NameDisambiguator.Sibling(fileId: file.id, name: file.name))
            }
            let names = NameDisambiguator.assign(siblings)

            let rows = files.map { file in
                ItemMapping.item(
                    from: file,
                    domainId: domainId,
                    emittedName: names[file.id] ?? file.name,
                    driveId: driveId ?? file.driveId
                )
            }
            // No journal entries: these rows are being handed to the system by this very call,
            // so nothing is behind on them. Journaling a first sync's 100,000 rows would double
            // its write volume for a replay nobody will ever ask for.
            try store.applyEnumerationDelta(
                EnumerationDelta(domainId: domainId, upserts: rows, recordsJournalEntries: false)
            )
            // Clause 26/27 — plain integers, and the page size actually used (clause 9/AC2).
            try store.recordEnumerationProgress(
                domainId: domainId,
                addingRecords: Int64(rows.count),
                addingContainersKnown: Int64(rows.filter { $0.mimeType == DriveMimeType.folder }.count),
                addingContainersEnumerated: 0,
                lastPageSize: pageSize
            )
            return decorated(rows)
        }

        /// Counts this container as enumerated once its last page has gone out, which is what
        /// moves clause 26's denominator.
        func recordContainerComplete() {
            try? store.recordEnumerationProgress(
                domainId: domainId,
                addingRecords: 0,
                addingContainersKnown: 0,
                addingContainersEnumerated: 1,
                lastPageSize: nil
            )
        }
    }
#endif
