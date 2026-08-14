import Foundation
import SyncStore

/// Clause 4's mechanism, as a seam: **SCR-0007 clause 22's cancel, called rather than
/// reimplemented.**
///
/// Cancelling the `Progress` the callback returned cancels the underlying `URLSessionTask`, marks
/// the queue row terminal, and "leaves no partially-created Drive file beyond an abandoned
/// resumable session, which expires on its own".
public protocol InFlightUploadCancelling: Sendable {
    /// Whether a live upload existed for this item. Returns after the `Progress` has been
    /// cancelled **and** the queue row is terminal — AC13 asserts both precede the first
    /// conflict-copy request, so both have to be inside this call.
    func cancelInFlightUpload(itemIdentifier: String) -> Bool
    /// Whether a non-terminal upload row exists for this item, read without cancelling anything.
    func hasInFlightUpload(itemIdentifier: String) -> Bool
}

/// Uploads the clone as a **new** Drive file in a parent (clause 5).
public protocol ConflictCopyUploading: Sendable {
    func uploadCopy(
        cloneURL: URL,
        name: String,
        parentFileId: String,
        contentType: String
    ) async throws -> DriveFile
}

/// Everything the sequencer needs about the item being modified. All values, so the whole ordering
/// is drivable from a test with no domain.
public struct ConflictContext: Sendable {
    public let itemIdentifier: String
    public let fileId: String
    public let parentFileId: String
    public let displayName: String
    public let mimeType: String
    /// SCR-0005's canonical `contentVersion` for the current Drive record, hex. **Read**, never
    /// re-derived (B1).
    public let remoteContentVersionHex: String
    public let remoteChecksum: String?
    public let remoteModifiedAt: Date?
    /// The content component of the system's `baseVersion`, hex. Nil where none was supplied.
    public let baseContentComponentHex: String?
    /// Our own copy of the bytes the system handed us (`CloneStore`). Nil for a metadata-only
    /// modification, which never reaches the conflict path.
    public let cloneURL: URL?
    public let localModifiedAt: Date?
    /// Names already taken in the parent, from **SCR-0001's `items` table** keyed
    /// `(domain_id, parent_id)`. Q5: no `files.list` on the conflict path — a network call there
    /// would put a Drive round trip inside a rename.
    public let siblingNames: [String]
    public let machineName: String

    public init(
        itemIdentifier: String,
        fileId: String,
        parentFileId: String,
        displayName: String,
        mimeType: String,
        remoteContentVersionHex: String,
        remoteChecksum: String?,
        remoteModifiedAt: Date?,
        baseContentComponentHex: String?,
        cloneURL: URL?,
        localModifiedAt: Date?,
        siblingNames: [String],
        machineName: String
    ) {
        self.itemIdentifier = itemIdentifier
        self.fileId = fileId
        self.parentFileId = parentFileId
        self.displayName = displayName
        self.mimeType = mimeType
        self.remoteContentVersionHex = remoteContentVersionHex
        self.remoteChecksum = remoteChecksum
        self.remoteModifiedAt = remoteModifiedAt
        self.baseContentComponentHex = baseContentComponentHex
        self.cloneURL = cloneURL
        self.localModifiedAt = localModifiedAt
        self.siblingNames = siblingNames
        self.machineName = machineName
    }
}

/// What the caller does with the completion handler.
///
/// **`conflictResolved` is the only case that permits returning the server item, and it cannot be
/// constructed without a `ConflictCopyReceipt`.** That is R2 as a property of the type system: the
/// header is explicit that the clone URL "is unlinked after the completion handler is called" and
/// that returning the server's `contentVersion` makes the system "call fetchContents … and replace
/// them on disk", so returning the server item *is* the discard. There is no spelling of it that
/// does not first hold proof the bytes are durable in Drive.
public enum ConflictOutcome: Sendable {
    /// Clause 1's match, or a modification the conflict path does not apply to.
    case proceedNormally
    /// Clause 2 — identity moved, bytes did not.
    case metadataOnlyReconciliation
    /// Clause 13 — Workspace-native, excluded before any checksum is read.
    case workspaceNativeExcluded
    /// Clauses 8 and 9 — the copy is committed, the record is open, the server item may be
    /// returned as the final state for the original identifier.
    case conflictResolved(receipt: ConflictCopyReceipt, record: Conflict)
    /// **The single failure arm.** Every exit that is not a durable copy lands here: our upload
    /// failing, the naming failing, the clone being unreadable. The caller returns **no item** and
    /// an error the system treats as transient, so it retains the local copy and retries.
    case copyFailed(reason: String)
}

/// The ordering, and the only assembly in this feature.
///
/// cancel any in-flight upload (clause 4) → decide (clauses 1, 2, 3, 13) → hash (clause 2a) →
/// name (clauses 6, 6a, 7) → upload the copy (clause 5) → receipt → record (clause 14) → let the
/// caller complete (clauses 8, 9).
///
/// Everything above it is pure and lives in `swift test`; this is the only part that needs a
/// device, and the only part that can lose data by getting the order wrong.
public struct ConflictSequencer: Sendable {
    private let domainId: String
    private let records: ConflictRecordWriting
    private let uploader: ConflictCopyUploading
    private let canceller: InFlightUploadCancelling
    private let checksums: LocalChecksum
    private let clock: DateProviding

    public init(
        domainId: String,
        records: ConflictRecordWriting,
        uploader: ConflictCopyUploading,
        canceller: InFlightUploadCancelling,
        checksums: LocalChecksum = LocalChecksum(),
        clock: DateProviding = SystemClock()
    ) {
        self.domainId = domainId
        self.records = records
        self.uploader = uploader
        self.canceller = canceller
        self.checksums = checksums
        self.clock = clock
    }

    public func resolve(_ context: ConflictContext) async -> ConflictOutcome {
        // Clause 13 first and cheapest: classify by `mimeType` and return without reading a
        // checksum, opening a record or issuing a single Drive request (AC8).
        if ConflictDecision.isWorkspaceNative(context.mimeType) {
            return .workspaceNativeExcluded
        }

        let versionOnly = ConflictDecision.Inputs(
            baseContentComponentHex: context.baseContentComponentHex,
            remoteContentVersionHex: context.remoteContentVersionHex,
            mimeType: context.mimeType
        )
        // Clause 2a's reason for existing: hash only where the answer can change the verdict.
        guard ConflictDecision.needsChecksumComparison(versionOnly) else {
            return .proceedNormally
        }

        let localChecksum = context.cloneURL.flatMap(checksums.checksum(ofFileAt:))
        let hasUploadInFlight = canceller.hasInFlightUpload(
            itemIdentifier: context.itemIdentifier
        )
        let verdict = ConflictDecision.decide(
            ConflictDecision.Inputs(
                baseContentComponentHex: context.baseContentComponentHex,
                remoteContentVersionHex: context.remoteContentVersionHex,
                localChecksum: localChecksum,
                remoteChecksum: context.remoteChecksum,
                mimeType: context.mimeType,
                hasUploadInFlight: hasUploadInFlight
            )
        )

        switch verdict {
        case .proceedNormally:
            return .proceedNormally
        case .metadataOnlyReconciliation:
            return .metadataOnlyReconciliation
        case .workspaceNativeExcluded:
            return .workspaceNativeExcluded
        case let .conflict(cause):
            return await preserve(context, cause: cause)
        }
    }

    private func preserve(_ context: ConflictContext, cause: ConflictCause) async -> ConflictOutcome {
        guard let cloneURL = context.cloneURL else {
            // No clone means no bytes to preserve, and preserving nothing while returning the
            // server item is exactly the loss this feature exists to prevent.
            return .copyFailed(reason: "no local copy of the modified bytes was available")
        }

        // Clause 4 — the cancel is issued **before** the conflict copy is uploaded, so the
        // in-flight transfer cannot land on top of the remote change we just observed. AC13
        // asserts this on the ordered request log, not as two independent facts.
        if cause == .uploadRace {
            _ = canceller.cancelInFlightUpload(itemIdentifier: context.itemIdentifier)
        }

        let now = clock.now()
        let name = ConflictCopyName.uniqueName(
            originalName: context.displayName,
            machineName: context.machineName,
            date: now,
            takenNames: context.siblingNames
        )

        let file: DriveFile
        do {
            file = try await uploader.uploadCopy(
                cloneURL: cloneURL,
                name: name,
                parentFileId: context.parentFileId,
                contentType: context.mimeType
            )
        } catch {
            return .copyFailed(reason: String(describing: error))
        }

        guard
            let receipt = ConflictCopyReceipt.confirmed(
                driveFile: file,
                parentFileId: context.parentFileId
            )
        else {
            // An upload that "succeeded" without naming a file is not a durable copy. Refusing to
            // mint a receipt here is what stops it buying the success arm.
            return .copyFailed(reason: "Drive confirmed the upload without returning a file")
        }

        // `local*` is the conflict copy, `remote*` is the original. The columns read backwards and
        // the comment on `Conflict` says so; getting them the wrong way round would badge the file
        // the user did not create.
        let record = Conflict(
            domainId: domainId,
            localFileId: receipt.fileId,
            localDisplayName: receipt.committedName,
            remoteFileId: context.fileId,
            remoteDisplayName: context.displayName,
            discoveredAt: now,
            resolution: .bothPresented,
            parentFileId: context.parentFileId,
            machineName: ConflictCopyName.sanitisedMachineName(context.machineName),
            localModifiedAt: context.localModifiedAt,
            remoteModifiedAt: context.remoteModifiedAt,
            cause: cause
        )

        do {
            let stored = try records.open(record)
            return .conflictResolved(receipt: receipt, record: stored)
        } catch {
            // **The copy is already durable in Drive**, so R2's loss state is closed and the
            // success arm is still the right answer. Failing the handler instead would retry the
            // whole conflict path and mint a *second* copy of the same bytes on the next save —
            // A6's pathological loop, bought for a menu-bar row. The store failure surfaces
            // through SCR-0018's error rows; what it costs the user is a missing list entry, and
            // what the alternative costs is a folder of duplicates.
            return .conflictResolved(receipt: receipt, record: record)
        }
    }
}

/// The shipping uploader: SCR-0007's own verbs and chunk plan, aimed at a new file.
///
/// It carries **no transfer-queue row**, and that is the one deliberate difference from
/// `LocalChangeCoordinator.uploadContent`. A queue row exists so a killed extension can resume;
/// this upload lives entirely inside one `modifyItem` callback, and the header's recovery for a
/// callback that never completed is to **replay the whole callback**, which re-runs the detection
/// from the top. A row here would leave a second driver for a file the replay is already driving —
/// the same hazard SCR-0007 clause 22a names for creates.
public struct DriveConflictCopyUploader: ConflictCopyUploading, @unchecked Sendable {
    private let drive: DriveWriting
    private let maximumAttempts: Int

    public init(drive: DriveWriting, maximumAttempts: Int = 5) {
        self.drive = drive
        self.maximumAttempts = maximumAttempts
    }

    public func uploadCopy(
        cloneURL: URL,
        name: String,
        parentFileId: String,
        contentType: String
    ) async throws -> DriveFile {
        let totalBytes = Self.byteCount(cloneURL) ?? 0
        let patch = DriveMetadataPatch(name: name, parents: [parentFileId])

        guard totalBytes > DriveUploadLimits.resumableThreshold else {
            return try await drive.uploadWholeFile(
                fileId: nil,
                patch: patch,
                plan: .multipart,
                fileURL: cloneURL,
                contentType: contentType,
                addParents: [],
                removeParents: []
            )
        }

        var sessionUri = try await drive.startResumableSession(
            fileId: nil,
            patch: patch,
            totalBytes: totalBytes,
            contentType: contentType,
            addParents: [],
            removeParents: []
        )
        var offset: Int64 = 0
        var attempt = 0

        while true {
            let ranges = ChunkPlan.ranges(totalBytes: totalBytes, from: offset)
            if ranges.isEmpty {
                let answer = try await drive.probeSession(
                    sessionUri: sessionUri,
                    totalBytes: totalBytes
                )
                if let file = answer.file { return file }
                throw answer.failure
                    ?? DriveWriteFailure(
                        status: answer.status,
                        message: "the conflict copy's session ended without a file"
                    )
            }
            for range in ranges {
                let answer = try await drive.putChunk(
                    sessionUri: sessionUri,
                    fileURL: cloneURL,
                    byteRange: range,
                    totalBytes: totalBytes
                )
                if let file = answer.file { return file }

                let decision = ResumeArbiter.decide(
                    status: answer.status,
                    rangeHeader: answer.rangeHeader,
                    confirmedOffset: offset,
                    isRateLimited: answer.failure?.isRateLimited ?? false
                )
                switch decision {
                case let .resume(from, afterBackoff):
                    offset = from
                    if afterBackoff {
                        attempt += 1
                        guard attempt < maximumAttempts else {
                            throw answer.failure
                                ?? DriveWriteFailure(
                                    status: answer.status,
                                    message: "the conflict copy kept failing"
                                )
                        }
                    }
                case .restart, .freshSessionNoProbe:
                    // "Any 4xx mid-session restarts the whole upload" (clause 5). A fresh session
                    // rather than a probe of a session Drive has already refused.
                    attempt += 1
                    guard attempt < maximumAttempts else {
                        throw answer.failure
                            ?? DriveWriteFailure(
                                status: answer.status,
                                message: "the conflict copy kept restarting"
                            )
                    }
                    sessionUri = try await drive.startResumableSession(
                        fileId: nil,
                        patch: patch,
                        totalBytes: totalBytes,
                        contentType: contentType,
                        addParents: [],
                        removeParents: []
                    )
                    offset = 0
                }
                if offset != range.upperBound { break }
            }
        }
    }

    static func byteCount(_ url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize.map(Int64.init)
    }
}
