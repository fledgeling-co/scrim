#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// Everything the three callbacks need, assembled once per extension instance.
    public struct LocalChangeServices: @unchecked Sendable {
        public let domainId: String
        public let domainIdentifier: String
        public let store: ExtensionStoring
        public let drive: DriveWriting
        public let clones: CloneStoring
        public let clock: DateProviding
        public let sleeper: Sleeping
        public let jitter: JitterSource
        public let backoff: Backoff
        /// The lease owner written on every row this instance claims.
        public let owner: String
        /// How many times one open callback retries before giving the failure back to the system.
        /// The system is the outer retry engine; this is the inner one, and it is small on
        /// purpose.
        public let maximumAttempts: Int
        /// SCR-0017's branch. Nil leaves the SCR-0007 path exactly as it was — which is what every
        /// pre-existing test asserts — and a wired gate puts clause 1's detection in front of every
        /// `.contents` modification.
        public let conflicts: ConflictResolving?

        public init(
            domainId: String,
            domainIdentifier: String,
            store: ExtensionStoring,
            drive: DriveWriting,
            clones: CloneStoring,
            clock: DateProviding = SystemClock(),
            sleeper: Sleeping = TaskSleeper(),
            jitter: JitterSource = SystemJitter(),
            backoff: Backoff = Backoff(base: 1, cap: 64),
            owner: String = "fileprovider-\(ProcessInfo.processInfo.processIdentifier)",
            maximumAttempts: Int = 5,
            conflicts: ConflictResolving? = nil
        ) {
            self.domainId = domainId
            self.domainIdentifier = domainIdentifier
            self.store = store
            self.drive = drive
            self.clones = clones
            self.clock = clock
            self.sleeper = sleeper
            self.jitter = jitter
            self.backoff = backoff
            self.owner = owner
            self.maximumAttempts = maximumAttempts
            self.conflicts = conflicts
        }
    }

    /// What a `createItem` or `modifyItem` completion carries.
    public struct WriteOutcome: @unchecked Sendable {
        public var item: NSFileProviderItem?
        public var stillPendingFields: NSFileProviderItemFields
        public var shouldFetchContent: Bool
        public var error: NSError?

        public init(
            item: NSFileProviderItem? = nil,
            stillPendingFields: NSFileProviderItemFields = [],
            shouldFetchContent: Bool = false,
            error: NSError? = nil
        ) {
            self.item = item
            self.stillPendingFields = stillPendingFields
            self.shouldFetchContent = shouldFetchContent
            self.error = error
        }
    }

    /// The only thing the extension calls. Assembly: every decision above it is already made.
    public final class LocalChangeCoordinator: @unchecked Sendable {
        private let services: LocalChangeServices
        private let journal: TransferJournal
        /// SCR-0017 clause 4 — the live `Progress` per item identifier, so a conflict detected
        /// while our own upload is still running can cancel it. SCR-0007 clause 22's mechanism is
        /// `Progress.cancel()`, which cancels the underlying `URLSessionTask`; without a handle on
        /// the object there is nothing to call it on, and clause 4 would be a comment.
        private let liveProgress = LiveProgressRegistry()

        /// Readable by the callback wrapper, which has to reach a row it already owns in order to
        /// cancel it.
        var transferJournal: TransferJournal { journal }
        var progressRegistry: LiveProgressRegistry { liveProgress }

        func discardClone(atPath path: String?) {
            path.map(services.clones.discard(atPath:))
        }

        public init(services: LocalChangeServices) {
            self.services = services
            self.journal = TransferJournal(
                domainId: services.domainId,
                owner: services.owner,
                store: services.store,
                clock: services.clock
            )
        }

        // MARK: - createItem

        public func performCreate(
            template: NSFileProviderItem,
            fields: NSFileProviderItemFields,
            contents: URL?,
            options: NSFileProviderCreateItemOptions
        ) async -> WriteOutcome {
            let itemIdentifier = template.itemIdentifier.rawValue
            // `options` is read for its meaning rather than branched on, and the reason is worth
            // stating. `MayAlreadyExist` asks the extension to assess whether the item is a disk
            // representation of one already on the server, "cheapest to most expensive" — and the
            // cheapest assessment available is the completed-row lookup by item identifier that
            // `attach` performs unconditionally, so the flag changes nothing here.
            // `DeletionConflicted` (the create that follows a remote delete of a locally edited
            // file) has no clause in this spec and its ownership is shared with SCR-0017; it is
            // recorded as an open gap rather than given invented semantics.
            do {
                switch try journal.attach(itemIdentifier: itemIdentifier) {
                case let .alreadyCompleted(fileId, _):
                    // Clause 12 — the key is already on a completed row. Complete with the
                    // recorded Drive id and issue **no** HTTP at all: no `files.create`, and
                    // specifically no `files.list`, which is how you find a file whose id you lost
                    // rather than how you avoid losing it.
                    return WriteOutcome(item: try storedItem(fileId: fileId))
                case let .resumed(row):
                    return await continueCreate(row: row, template: template, contents: contents)
                case .none:
                    return await beginCreate(
                        template: template,
                        fields: fields,
                        contents: contents,
                        itemIdentifier: itemIdentifier
                    )
                }
            } catch {
                return WriteOutcome(error: Self.wrap(error, operation: .create))
            }
        }

        private func beginCreate(
            template: NSFileProviderItem,
            fields: NSFileProviderItemFields,
            contents: URL?,
            itemIdentifier: String
        ) async -> WriteOutcome {
            let totalBytes = contents.flatMap(Self.byteCount)
            // `fields` names which of the template's fields are meaningful; the bytes are only
            // really present when the system also handed over a URL, so the two are intersected
            // rather than either being trusted alone.
            let changedFields =
                contents == nil
                ? fields.subtracting(.contents)
                : fields.union(.contents)
            let facts = UploadRequestFacts(
                changedFields: changedFields,
                totalBytes: totalBytes,
                isWorkspaceStub: false,
                isCreate: true
            )
            let plan = UploadPlan.choose(facts)

            do {
                // The id is minted **before** the row so the row can carry it, and before any
                // create is sent so a replay can re-send it. A crash between the two is safe:
                // nothing was created, so the replay simply mints another id.
                let fileId = try await services.drive.generateFileIds(count: 1)[0]
                let clonePath = try contents.map {
                    try services.clones.clone($0, itemIdentifier: itemIdentifier).path
                }
                let row = try journal.commit(
                    itemIdentifier: itemIdentifier,
                    fileId: fileId,
                    operation: .create,
                    requestedVersion: "",
                    totalBytes: totalBytes,
                    clonePath: clonePath,
                    idempotencyKey: fileId
                )
                if case let .rejectedOverLimit(bytes) = plan {
                    try journal.failOverSizeLimit(row: row, totalBytes: bytes)
                    return WriteOutcome(error: WriteErrorMapper.overSizeLimit(totalBytes: bytes))
                }
                return await runCreate(
                    row: row,
                    template: template,
                    plan: plan,
                    clonePath: clonePath
                )
            } catch {
                return WriteOutcome(error: Self.wrap(error, operation: .create))
            }
        }

        /// A replayed create. The row already holds the pre-generated id, so this re-sends exactly
        /// that id and reads Drive's `409` as "already made, here it is".
        private func continueCreate(
            row: Transfer,
            template: NSFileProviderItem,
            contents: URL?
        ) async -> WriteOutcome {
            let plan: UploadPlan =
                row.totalBytes.map {
                    UploadPlan.choose(
                        UploadRequestFacts(
                            changedFields: [.contents],
                            totalBytes: $0,
                            isCreate: true
                        )
                    )
                } ?? .metadataOnly
            return await runCreate(
                row: row,
                template: template,
                plan: plan,
                clonePath: row.clonePath
            )
        }

        private func runCreate(
            row: Transfer,
            template: NSFileProviderItem,
            plan: UploadPlan,
            clonePath: String?
        ) async -> WriteOutcome {
            let patch = DriveMetadataPatch(
                id: row.idempotencyKey ?? row.fileId,
                name: template.filename,
                mimeType: Self.mimeType(for: template),
                parents: Self.parentFileId(template.parentItemIdentifier).map { [$0] },
                modifiedTime: template.contentModificationDate.flatMap { $0 }.map(Self.rfc3339)
            )
            do {
                let file: DriveFile
                if plan.movesContent, let clonePath {
                    file = try await uploadContent(
                        row: row,
                        fileId: nil,
                        patch: patch,
                        plan: plan,
                        clonePath: clonePath,
                        contentType: patch.mimeType ?? DriveMimeType.binary,
                        addParents: [],
                        removeParents: []
                    )
                } else {
                    file = try await services.drive.createMetadata(patch)
                }
                let item = try persist(file: file)
                try journal.complete(row: row)
                clonePath.map(services.clones.discard(atPath:))
                // Clause 13 — `false` suppresses the redundant `fetchContents` that would
                // otherwise follow the upload we just performed.
                return WriteOutcome(item: item, shouldFetchContent: false)
            } catch let failure as DriveWriteFailure where failure.isConflict {
                // Clause 12's whole point. Drive refuses to issue this id twice, so the conflict
                // *is* the confirmation: the file exists, it has this id, and no bytes moved.
                do {
                    try journal.complete(row: row)
                    clonePath.map(services.clones.discard(atPath:))
                    return WriteOutcome(
                        item: try storedItem(fileId: row.idempotencyKey ?? row.fileId),
                        shouldFetchContent: false
                    )
                } catch {
                    return WriteOutcome(error: Self.wrap(error, operation: .create))
                }
            } catch {
                return await failOut(row: row, error: error, operation: .create)
            }
        }

        // MARK: - modifyItem

        public func performModify(
            item: NSFileProviderItem,
            baseVersion: NSFileProviderItemVersion,
            changedFields: NSFileProviderItemFields,
            contents: URL?,
            options: NSFileProviderModifyItemOptions
        ) async -> WriteOutcome {
            let itemIdentifier = item.itemIdentifier.rawValue
            guard let parsed = DriveItemIdentifier(rawValue: itemIdentifier) else {
                return WriteOutcome(
                    error: NSError(
                        domain: NSFileProviderErrorDomain,
                        code: NSFileProviderError.noSuchItem.rawValue
                    )
                )
            }
            let stored = (try? services.store.item(
                domainId: services.domainId,
                fileId: parsed.fileId
            )) ?? nil

            let facts = UploadRequestFacts(
                changedFields: changedFields,
                totalBytes: contents.flatMap(Self.byteCount) ?? stored?.remoteSize,
                isWorkspaceStub: stored?.isWorkspaceDoc ?? false,
                destinationIsTrash: changedFields.contains(.parentItemIdentifier)
                    && item.parentItemIdentifier == .trashContainer,
                sourceIsTrash: stored?.parentId == EnumerationContainer.trashSentinel,
                isCreate: false
            )
            let plan = UploadPlan.choose(facts)

            // R24 — a `.contents` change on a Workspace-native stub is rejected by restoring the
            // stub, not by returning an error. It completes **successfully** with
            // `shouldFetchContent`, issues no Drive request and creates no conflict copy; the
            // fetch that follows puts the stub back over the edit.
            //
            // Two error codes were proposed for this and both are wrong. `excludedFromSync` has
            // the system download the item and every descendant and then issue `deleteItem` — and
            // clause 18 maps that to `files.delete`, so a user who merely edited a Google Doc
            // would lose it. `notAuthenticated` makes the system "back off until the next time it
            // is signalled", so one TextEdit save on a Doc would tell a signed-in user they are
            // signed out and stall every other modification in the domain.
            if plan == .restoreStub, let stored {
                return WriteOutcome(
                    item: storedItemValue(stored),
                    stillPendingFields: [],
                    shouldFetchContent: true
                )
            }

            // Fields with no Drive representation at all. Persisted locally (R23) and completed
            // without a Drive write — issuing a 50-unit `files.update` carrying nothing Drive
            // stores would be a request with no effect.
            if plan == .metadataOnly, Self.isLocalOnly(changedFields) {
                persistLocalAttributes(item: item, fileId: parsed.fileId, fields: changedFields)
                return WriteOutcome(item: stored.map { storedItemValue($0) })
            }

            // The clone taken before the queue row exists, and therefore owned by nobody until a
            // row references it. Held out here so **every** exit before that point can drop it: a
            // clone is a full copy of the file, and one orphaned per failed attempt is unbounded
            // growth in the App Group container. It goes to nil the moment a row takes ownership,
            // because from then on the rule is SCR-0007's — a `failed` row keeps its clone for the
            // retry, and dropping it there would delete the bytes the retry resumes from.
            var unownedClonePath: String?
            do {
                // Cloned **only** when the conflict gate is wired and the plan actually moves
                // content, so a build without SCR-0017 takes byte-for-byte the SCR-0007 path it
                // always took. The clone comes before the queue row because the row would
                // otherwise describe an upload the conflict path then never sends.
                //
                // The clone at all, and this early: the header is explicit that the file at
                // `contents` "is owned by the system and is unlinked after the completion handler
                // is called", and the conflict path has to hash it *and* upload it. Both outlive
                // the read of `contents`; only our own copy does.
                let clonePathForConflict: String? =
                    services.conflicts != nil && plan.movesContent
                    ? try contents.map {
                        try services.clones.clone($0, itemIdentifier: itemIdentifier).path
                    }
                    : nil
                unownedClonePath = clonePathForConflict

                if let conflicts = services.conflicts, clonePathForConflict != nil {
                    let outcome = await conflicts.evaluate(
                        conflictRequest(
                            item: item,
                            parsed: parsed,
                            baseVersion: baseVersion,
                            clonePath: clonePathForConflict
                        )
                    )
                    if let resolved = conflictOutcome(
                        outcome,
                        stored: stored,
                        clonePath: clonePathForConflict
                    ) {
                        return resolved
                    }
                }

                switch try journal.attach(itemIdentifier: itemIdentifier) {
                case .alreadyCompleted:
                    // A modify has no idempotency key of its own — the completed row belongs to an
                    // earlier operation on this item, not to this one. Fall through to a fresh
                    // row rather than reporting someone else's success as ours.
                    break
                case let .resumed(row):
                    // The resumed row carries the clone the earlier attempt made; ours would be a
                    // second copy of the same bytes nobody reads.
                    discardClone(atPath: clonePathForConflict)
                    unownedClonePath = nil
                    return await runModify(
                        row: row,
                        item: item,
                        stored: stored,
                        parsed: parsed,
                        plan: plan,
                        changedFields: changedFields,
                        clonePath: row.clonePath
                    )
                case .none:
                    break
                }

                let totalBytes = contents.flatMap(Self.byteCount)
                if case let .rejectedOverLimit(bytes) = plan {
                    discardClone(atPath: clonePathForConflict)
                    unownedClonePath = nil
                    let row = try journal.commit(
                        itemIdentifier: itemIdentifier,
                        fileId: parsed.fileId,
                        operation: .modifyContent,
                        requestedVersion: stored?.contentVersion ?? "",
                        totalBytes: bytes,
                        clonePath: nil,
                        idempotencyKey: nil
                    )
                    try journal.failOverSizeLimit(row: row, totalBytes: bytes)
                    return WriteOutcome(error: WriteErrorMapper.overSizeLimit(totalBytes: bytes))
                }

                let clonePath =
                    try clonePathForConflict
                    ?? contents.map {
                        try services.clones.clone($0, itemIdentifier: itemIdentifier).path
                    }
                let row = try journal.commit(
                    itemIdentifier: itemIdentifier,
                    fileId: parsed.fileId,
                    operation: plan.operation(isCreate: false) ?? .modifyMetadata,
                    requestedVersion: stored?.contentVersion ?? "",
                    totalBytes: totalBytes,
                    clonePath: clonePath,
                    idempotencyKey: nil
                )
                // The row references it now, so SCR-0007's rule takes over: a `failed` row keeps
                // its clone for the retry to resume from.
                unownedClonePath = nil
                return await runModify(
                    row: row,
                    item: item,
                    stored: stored,
                    parsed: parsed,
                    plan: plan,
                    changedFields: changedFields,
                    clonePath: clonePath
                )
            } catch {
                // Nothing took ownership, so nothing else will ever remove it.
                discardClone(atPath: unownedClonePath)
                return WriteOutcome(error: Self.wrap(error, operation: .modify))
            }
        }

        private func runModify(
            row: Transfer,
            item: NSFileProviderItem,
            stored: Item?,
            parsed: DriveItemIdentifier,
            plan: UploadPlan,
            changedFields: NSFileProviderItemFields,
            clonePath: String?
        ) async -> WriteOutcome {
            var patch = DriveMetadataPatch()
            var addParents: [String] = []
            var removeParents: [String] = []

            // Clause 17 — trash and untrash are metadata, and **neither ever passes
            // `.trashContainer` to `addParents` or `removeParents`**: that identifier is not a
            // Drive folder and has no `fileId`.
            switch plan {
            case .trash:
                patch.trashed = true
            case .untrash:
                patch.trashed = false
                if let destination = Self.parentFileId(item.parentItemIdentifier) {
                    addParents = [destination]
                }
            default:
                if changedFields.contains(.parentItemIdentifier),
                    let destination = Self.parentFileId(item.parentItemIdentifier)
                {
                    addParents = [destination]
                    // The canonical parent is SCR-0005's choice, consumed rather than remade.
                    if let previous = stored?.parentId,
                        previous != EnumerationContainer.trashSentinel,
                        previous != EnumerationContainer.rootSentinel,
                        previous != destination
                    {
                        removeParents = [previous]
                    }
                }
            }
            // The header says `.contents` and `.filename` "should be synced together" or other
            // devices observe a name/bytes mismatch, so the name rides the same request as the
            // bytes rather than being a second one.
            if changedFields.contains(.filename) { patch.name = item.filename }
            if changedFields.contains(.contentModificationDate) {
                patch.modifiedTime = item.contentModificationDate.flatMap { $0 }.map(Self.rfc3339)
            }

            do {
                let file: DriveFile
                if plan.movesContent, let clonePath {
                    file = try await uploadContent(
                        row: row,
                        fileId: parsed.fileId,
                        patch: patch,
                        plan: plan,
                        clonePath: clonePath,
                        contentType: stored?.mimeType ?? DriveMimeType.binary,
                        addParents: addParents,
                        removeParents: removeParents
                    )
                } else {
                    file = try await services.drive.updateMetadata(
                        fileId: parsed.fileId,
                        patch: patch,
                        addParents: addParents,
                        removeParents: removeParents
                    )
                }
                persistLocalAttributes(
                    item: item,
                    fileId: parsed.fileId,
                    fields: changedFields
                )
                let mapped = try persist(file: file)
                try journal.complete(row: row)
                clonePath.map(services.clones.discard(atPath:))
                return WriteOutcome(item: mapped, shouldFetchContent: false)
            } catch {
                return await failOut(row: row, error: error, operation: .modify, item: item)
            }
        }

        // MARK: - deleteItem

        /// Clause 18 — **permanent** removal. The header: *"This is called when the user deletes
        /// an item that was already in the Trash."* So this is Empty Trash, not Move to Trash;
        /// Move to Trash arrives as a `modifyItem` reparent and never reaches here.
        public func performDelete(
            identifier: NSFileProviderItemIdentifier,
            baseVersion: NSFileProviderItemVersion,
            options: NSFileProviderDeleteItemOptions
        ) async -> NSError? {
            guard let parsed = DriveItemIdentifier(rawValue: identifier.rawValue) else {
                return NSError(
                    domain: NSFileProviderErrorDomain,
                    code: NSFileProviderError.noSuchItem.rawValue
                )
            }
            let stored = (try? services.store.item(
                domainId: services.domainId,
                fileId: parsed.fileId
            )) ?? nil

            // Without `NSFileProviderDeleteItemRecursive`, a non-empty directory is rejected
            // rather than passed to `files.delete` — which would take every descendant with it.
            if !options.contains(.recursive), stored?.mimeType == DriveMimeType.folder {
                let children =
                    (try? services.store.itemPage(
                        domainId: services.domainId,
                        parentId: parsed.fileId,
                        after: nil,
                        limit: 1
                    )) ?? []
                if !children.isEmpty { return WriteErrorMapper.directoryNotEmpty() }
            }

            do {
                let row = try journal.commit(
                    itemIdentifier: identifier.rawValue,
                    fileId: parsed.fileId,
                    operation: .delete,
                    requestedVersion: stored?.contentVersion ?? "",
                    totalBytes: nil,
                    clonePath: nil,
                    idempotencyKey: nil
                )
                do {
                    try await services.drive.deleteFile(fileId: parsed.fileId)
                    try services.store.deleteItems(
                        domainId: services.domainId,
                        fileIds: [parsed.fileId]
                    )
                    try journal.complete(row: row)
                    return nil
                } catch let failure as DriveWriteFailure {
                    // Already absent is success, per the header's already-deleted-remotely
                    // guidance: the outcome the caller asked for holds. The shipping client
                    // absorbs a 404 itself; this repeats the rule at the callback because it is
                    // the callback's answer that Finder acts on, and a second `DriveWriting`
                    // implementation must not be able to turn a 404 into a failed delete.
                    //
                    // This is also exactly the path clause 11a warns about: without
                    // `supportsAllDrives` every Shared Drive delete 404s, and this rule would read
                    // each one as "already gone". That parameter is asserted on the composed
                    // request rather than trusted here.
                    if failure.status == 404 {
                        try? services.store.deleteItems(
                            domainId: services.domainId,
                            fileIds: [parsed.fileId]
                        )
                        try? journal.complete(row: row)
                        return nil
                    }
                    try? journal.fail(row: row, failure: failure)
                    return WriteErrorMapper.error(
                        for: failure,
                        operation: .delete,
                        item: stored.map { storedItemValue($0) }
                    )
                }
            } catch {
                return Self.wrap(error, operation: .delete)
            }
        }

        // MARK: - Content transfer

        private func uploadContent(
            row: Transfer,
            fileId: String?,
            patch: DriveMetadataPatch,
            plan: UploadPlan,
            clonePath: String,
            contentType: String,
            addParents: [String],
            removeParents: [String]
        ) async throws -> DriveFile {
            let clone = URL(fileURLWithPath: clonePath)
            guard plan == .resumable else {
                return try await services.drive.uploadWholeFile(
                    fileId: fileId,
                    patch: patch,
                    plan: plan,
                    fileURL: clone,
                    contentType: contentType,
                    addParents: addParents,
                    removeParents: removeParents
                )
            }
            let totalBytes = row.totalBytes ?? Self.byteCount(clone) ?? 0
            var session = try await resumableSession(
                row: row,
                fileId: fileId,
                patch: patch,
                totalBytes: totalBytes,
                contentType: contentType,
                addParents: addParents,
                removeParents: removeParents
            )
            var offset = session.offset
            var attempt = 0

            while true {
                let ranges = ChunkPlan.ranges(totalBytes: totalBytes, from: offset)
                if ranges.isEmpty {
                    // Nothing left to send but no terminal response seen — ask the server where
                    // it thinks we are rather than assuming.
                    let answer = try await services.drive.probeSession(
                        sessionUri: session.uri,
                        totalBytes: totalBytes
                    )
                    if let file = answer.file { return file }
                    throw answer.failure
                        ?? DriveWriteFailure(
                            status: answer.status,
                            message: "the resumable session ended without a file"
                        )
                }
                for range in ranges {
                    let answer = try await services.drive.putChunk(
                        sessionUri: session.uri,
                        fileURL: clone,
                        byteRange: range,
                        totalBytes: totalBytes
                    )
                    if let file = answer.file { return file }

                    let decision = ResumeArbiter.decide(
                        status: answer.status,
                        rangeHeader: answer.rangeHeader,
                        confirmedOffset: row.confirmedOffset > offset ? row.confirmedOffset : offset,
                        isRateLimited: answer.failure?.isRateLimited ?? false
                    )
                    switch decision {
                    case let .resume(from, afterBackoff):
                        if answer.status == 308 {
                            // The offset advances **only** from the server's `Range`. This is the
                            // whole of Risk 1: an offset taken from bytes we believe we wrote
                            // resumes past bytes Drive never received, and Drive answers `200`
                            // over the result.
                            try journal.recordServerConfirmed(row: row, confirmedOffset: from)
                        }
                        offset = from
                        if afterBackoff {
                            attempt += 1
                            guard attempt < services.maximumAttempts else {
                                throw answer.failure
                                    ?? DriveWriteFailure(
                                        status: answer.status,
                                        message: "the upload kept failing"
                                    )
                            }
                            try await services.sleeper.sleep(
                                services.backoff.delay(forAttempt: attempt, jitter: services.jitter)
                            )
                        }
                    case .restart, .freshSessionNoProbe:
                        attempt += 1
                        guard attempt < services.maximumAttempts else {
                            throw answer.failure
                                ?? DriveWriteFailure(
                                    status: answer.status,
                                    message: "the upload kept restarting"
                                )
                        }
                        try journal.discardSession(row: row)
                        session = try await freshSession(
                            row: row,
                            fileId: fileId,
                            patch: patch,
                            totalBytes: totalBytes,
                            contentType: contentType,
                            addParents: addParents,
                            removeParents: removeParents
                        )
                        offset = 0
                    }
                    if offset != range.upperBound { break }
                }
            }
        }

        private struct Session {
            var uri: URL
            var offset: Int64
        }

        /// R9 and R10 together: reuse a live session, probe it for where to resume, and never
        /// probe one the clock already says is dead.
        private func resumableSession(
            row: Transfer,
            fileId: String?,
            patch: DriveMetadataPatch,
            totalBytes: Int64,
            contentType: String,
            addParents: [String],
            removeParents: [String]
        ) async throws -> Session {
            if let stored = row.sessionUri, let uri = URL(string: stored) {
                let expired = ResumeArbiter.isSessionExpired(
                    openedAt: row.sessionUriExpiresAt?
                        .addingTimeInterval(-DriveUploadLimits.sessionLifetime),
                    lastUsedAt: row.leaseHeartbeatAt,
                    now: services.clock.now()
                )
                if expired {
                    // Discarded **without a probe**: there is nothing to ask a dead session.
                    try journal.discardSession(row: row)
                } else {
                    let answer = try await services.drive.probeSession(
                        sessionUri: uri,
                        totalBytes: totalBytes
                    )
                    switch ResumeArbiter.decide(
                        status: answer.status,
                        rangeHeader: answer.rangeHeader,
                        confirmedOffset: row.confirmedOffset,
                        isRateLimited: answer.failure?.isRateLimited ?? false
                    ) {
                    case let .resume(from, _):
                        try journal.recordServerConfirmed(row: row, confirmedOffset: from)
                        return Session(uri: uri, offset: from)
                    case .restart, .freshSessionNoProbe:
                        try journal.discardSession(row: row)
                    }
                }
            }
            return try await freshSession(
                row: row,
                fileId: fileId,
                patch: patch,
                totalBytes: totalBytes,
                contentType: contentType,
                addParents: addParents,
                removeParents: removeParents
            )
        }

        private func freshSession(
            row: Transfer,
            fileId: String?,
            patch: DriveMetadataPatch,
            totalBytes: Int64,
            contentType: String,
            addParents: [String],
            removeParents: [String]
        ) async throws -> Session {
            let uri = try await services.drive.startResumableSession(
                fileId: fileId,
                patch: patch,
                totalBytes: totalBytes,
                contentType: contentType,
                addParents: addParents,
                removeParents: removeParents
            )
            try journal.recordServerConfirmed(
                row: row,
                confirmedOffset: 0,
                sessionUri: uri.absoluteString,
                sessionOpenedAt: services.clock.now()
            )
            return Session(uri: uri, offset: 0)
        }

        // MARK: - Shared

        private func failOut(
            row: Transfer,
            error: Error,
            operation: WriteOperationKind,
            item: NSFileProviderItem? = nil
        ) async -> WriteOutcome {
            if let failure = error as? DriveWriteFailure {
                try? journal.fail(row: row, failure: failure)
                return WriteOutcome(
                    error: WriteErrorMapper.error(for: failure, operation: operation, item: item)
                )
            }
            try? journal.fail(
                row: row,
                failure: DriveWriteFailure(
                    message: String(describing: error),
                    isTransportFailure: true
                )
            )
            return WriteOutcome(error: Self.wrap(error, operation: operation))
        }

        /// Clause 16 — the completed item's versions come from **SCR-0005's** derivation, read
        /// from the row that mapping wrote. Deriving them a second time here is SCR-0017's blocker
        /// B1: two orders emit different `NSData`, so a `baseVersion` minted by the enumerator and
        /// a `contentVersion` minted here would stop being comparable and conflicts would be
        /// reported on files that never diverged.
        private func persist(file: DriveFile) throws -> NSFileProviderItem {
            let row = ItemMapping.item(
                from: file,
                domainId: services.domainId,
                emittedName: file.name,
                driveId: file.driveId
            )
            try services.store.upsertItems([row])
            return storedItemValue(row)
        }

        private func storedItem(fileId: String) throws -> NSFileProviderItem? {
            guard
                let row = try services.store.item(domainId: services.domainId, fileId: fileId)
            else { return nil }
            return storedItemValue(row)
        }

        private func storedItemValue(_ row: Item) -> NSFileProviderItem {
            EnumeratedItem(row: row, domainIdentifier: services.domainIdentifier)
        }

        /// R23 — extended attributes and Finder tags are persisted in the shared store, keyed by
        /// Drive `fileId`. They are never synthesised into Drive's own metadata fields: Drive
        /// `appProperties` is the cross-device alternative and costs a Drive write per tag change,
        /// which is not worth paying for a single-device client.
        private func persistLocalAttributes(
            item: NSFileProviderItem,
            fileId: String,
            fields: NSFileProviderItemFields
        ) {
            var attributes: [String: Data] = [:]
            if fields.contains(.extendedAttributes) {
                for (key, value) in item.extendedAttributes ?? [:] {
                    attributes[ItemAttribute.extendedAttributePrefix + key] = value
                }
            }
            if fields.contains(.tagData), let tags = item.tagData ?? nil {
                attributes[ItemAttribute.tagDataKey] = tags as Data
            }
            guard !attributes.isEmpty else { return }
            try? services.store.setItemAttributes(
                domainId: services.domainId,
                fileId: fileId,
                attributes: attributes
            )
        }

        /// Fields Drive has no representation for at all.
        static func isLocalOnly(_ fields: NSFileProviderItemFields) -> Bool {
            let localOnly: NSFileProviderItemFields = [
                .extendedAttributes, .tagData, .lastUsedDate, .favoriteRank, .fileSystemFlags,
                .typeAndCreator,
            ]
            return !fields.isEmpty && fields.subtracting(localOnly).isEmpty
        }

        /// Clause 17 — `.trashContainer` resolves to nothing, because it is not a Drive folder.
        static func parentFileId(_ identifier: NSFileProviderItemIdentifier) -> String? {
            switch identifier {
            case .rootContainer: return EnumerationContainer.myDriveFileId
            case .trashContainer: return nil
            case .workingSet: return nil
            default: return DriveItemIdentifier(rawValue: identifier.rawValue)?.fileId
            }
        }

        static func byteCount(_ url: URL) -> Int64? {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            return values?.fileSize.map(Int64.init)
        }

        static func mimeType(for item: NSFileProviderItem) -> String? {
            if item.contentType == .folder { return DriveMimeType.folder }
            return item.contentType?.preferredMIMEType
        }

        static func rfc3339(_ date: Date) -> String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.string(from: date)
        }

        // MARK: - SCR-0017

        /// Everything the gate needs that only this callback knows.
        private func conflictRequest(
            item: NSFileProviderItem,
            parsed: DriveItemIdentifier,
            baseVersion: NSFileProviderItemVersion,
            clonePath: String?
        ) -> ConflictRequest {
            ConflictRequest(
                itemIdentifier: item.itemIdentifier.rawValue,
                fileId: parsed.fileId,
                baseContentComponentHex: ItemMapping.hex(baseVersion.contentVersion),
                cloneURL: clonePath.map { URL(fileURLWithPath: $0) },
                localModifiedAt: item.contentModificationDate.flatMap { $0 }
            )
        }

        /// The outcome, as a completion. **Nil means "carry on with the SCR-0007 path"** — the two
        /// verdicts that are not conflicts do not short-circuit the ordinary upload.
        ///
        /// The success arm is reachable only through `.conflictResolved`, whose payload is a
        /// `ConflictCopyReceipt` no code path can fabricate. That is clause 8's ordering as a type
        /// property rather than as a rule a reviewer has to hold in mind (R2).
        private func conflictOutcome(
            _ outcome: ConflictOutcome,
            stored: Item?,
            clonePath: String?
        ) -> WriteOutcome? {
            switch outcome {
            case .proceedNormally, .workspaceNativeExcluded:
                return nil
            case .metadataOnlyReconciliation:
                // Clause 2 — nothing was uploaded and no record opened. The clone goes because
                // nothing will read it.
                discardClone(atPath: clonePath)
                return WriteOutcome(item: stored.map { storedItemValue($0) })
            case .conflictResolved:
                // Clause 9 — the **server's** item, with the versions SCR-0005's derivation put on
                // the row. `shouldFetchContent` is the header's own instruction for this exact
                // case: "If the content of the item as described by createdItem does not match the
                // content from url, the provider should set shouldFetchContent … The content from
                // the provider will then be fetched and propagated to disk."
                discardClone(atPath: clonePath)
                return WriteOutcome(
                    item: stored.map { storedItemValue($0) },
                    shouldFetchContent: true
                )
            case .copyFailed:
                // Clause 8's failure path. **No item is returned**, so the system keeps the local
                // copy and retries.
                //
                // Our clone goes, and the distinction matters: the copy clause 8 relies on is the
                // *system's*, and the retry arrives as a replayed callback carrying a fresh
                // `contents` URL. Keeping ours would buy nothing and leave one full-size orphan in
                // the container per failed attempt.
                discardClone(atPath: clonePath)
                return WriteOutcome(error: WriteErrorMapper.conflictingWithServer())
            }
        }

        /// Every error leaving these callbacks is in `NSCocoaErrorDomain` or
        /// `NSFileProviderErrorDomain` — the header closes the list, and anything else is
        /// reconstructed by the system as `NSCocoaErrorDomain` / `NSXPCConnectionReplyInvalid`
        /// with the original discarded. Wrapping it here keeps the original under
        /// `NSUnderlyingErrorKey`.
        static func wrap(_ error: Error, operation: WriteOperationKind) -> NSError {
            if let failure = error as? DriveWriteFailure {
                return WriteErrorMapper.error(for: failure, operation: operation)
            }
            let raw = error as NSError
            if WriteErrorDomainRule.isReturnable(raw) { return raw }
            return NSError(
                domain: NSCocoaErrorDomain,
                code: NSXPCConnectionReplyInvalid,
                userInfo: [
                    NSUnderlyingErrorKey: raw,
                    NSLocalizedDescriptionKey: raw.localizedDescription,
                ]
            )
        }
    }
#endif
