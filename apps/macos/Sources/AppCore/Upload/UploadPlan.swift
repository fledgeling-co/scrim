import Foundation

/// The numbers Drive fixes, and the one this feature fixes.
public enum DriveUploadLimits {
    /// Drive's rule: every resumable chunk except the last is a multiple of 256 KB.
    public static let chunkMultiple: Int64 = 256 * 1024

    /// **Ours**, and fixed at 8 MiB (R7). The quota question that once blocked it is closed —
    /// a chunk `PUT` goes to the session URI and is not priced as a `files.update`, so only
    /// the initiate request costs units. What is left is throughput against retry granularity:
    /// 256 KB is conforming and pathological at roughly 4,000 requests per GB, while 8 MiB is
    /// roughly 128 and re-sends at most 8 MiB after a dropped connection.
    public static let chunkBytes: Int64 = 32 * chunkMultiple

    /// The floor above which `resumable` is required (R6). Not a ceiling forbidding it below:
    /// the cited guidance calls resumable "a good default… costing one additional HTTP request
    /// per upload", so a small transfer on a flaky link may use it too.
    public static let resumableThreshold: Int64 = 5 * 1024 * 1024

    /// Drive rejects a file above 5 TB. Checked before the first byte rather than discovered
    /// after hours of uploading (R25).
    public static let maximumFileBytes: Int64 = 5 * 1024 * 1024 * 1024 * 1024

    /// A Drive resumable session URI "expires after one week", and after a week of inactivity.
    public static let sessionLifetime: TimeInterval = 7 * 24 * 60 * 60

    public static func overLimitReason(totalBytes: Int64) -> String {
        "This file is \(totalBytes) bytes. Google Drive does not accept files above 5 TB."
    }
}


import SyncStore

/// R4, R5, R6, R17, R24, R25 as one decision table.
///
/// **Trash resolves here.** A Move to Trash arrives as a `modifyItem` whose
/// `.parentItemIdentifier` becomes `.trashContainer`, and resolving it to `.trash` before any
/// transport exists is what stops it being handled as an ordinary move that tries to
/// `addParents` a container which is not a Drive folder and has no `fileId`. That conflation
/// is this spec's worst historical defect and the shape here is what prevents its return.
public enum UploadPlan: Sendable, Equatable {
    /// A `.contents` change on a Workspace-native stub. Completed successfully with
    /// `shouldFetchContent`, which restores the stub over the edit; no Drive request, no
    /// conflict copy, and none of the error codes that destroy or stall (R24).
    case restoreStub
    /// Over 5 TB. The row fails before the first byte (R25).
    case rejectedOverLimit(Int64)
    /// `files.update` with `trashed: true`. Metadata, not a delete.
    case trash
    /// `files.update` with `trashed: false` plus `addParents` of the destination.
    case untrash
    /// One `PATCH` with a small JSON body and **no** `uploadType` parameter.
    case metadataOnly
    case media
    case multipart
    case resumable

    public var movesContent: Bool {
        switch self {
        case .media, .multipart, .resumable: return true
        case .restoreStub, .rejectedOverLimit, .trash, .untrash, .metadataOnly: return false
        }
    }

    public var uploadTypeParameter: String? {
        switch self {
        case .media: return "media"
        case .multipart: return "multipart"
        case .resumable: return "resumable"
        case .restoreStub, .rejectedOverLimit, .trash, .untrash, .metadataOnly: return nil
        }
    }

    /// The queue row's `operation`, which is the same decision seen from the store's side.
    public func operation(isCreate: Bool) -> TransferOperationSelection {
        switch self {
        case .restoreStub: return .none
        case .trash: return .some(.trash)
        case .untrash: return .some(.untrash)
        case .rejectedOverLimit: return .some(isCreate ? .create : .modifyContent)
        case .metadataOnly: return .some(isCreate ? .create : .modifyMetadata)
        case .media, .multipart, .resumable:
            return .some(isCreate ? .create : .modifyContent)
        }
    }
}

/// `Optional<TransferOperation>` spelled out, because `.none` here means "this plan writes no
/// queue row at all" rather than "the operation is unknown".
public typealias TransferOperationSelection = TransferOperation?

#if canImport(FileProvider)
    import FileProvider

    /// Everything the dispatch decision reads, gathered at the callback boundary so the decision
    /// itself is a function of values.
    public struct UploadRequestFacts: Sendable, Equatable {
        public var changedFields: NSFileProviderItemFields
        /// Nil when the callback supplied no content URL.
        public var totalBytes: Int64?
        /// A Google Workspace-native document — a web-shortcut stub with no byte stream.
        public var isWorkspaceStub: Bool
        /// The connection has recently failed, so the extra round trip a resumable session costs
        /// is worth paying below the 5 MB floor (R6).
        public var recentLinkFailure: Bool
        public var destinationIsTrash: Bool
        public var sourceIsTrash: Bool
        public var isCreate: Bool

        public init(
            changedFields: NSFileProviderItemFields,
            totalBytes: Int64? = nil,
            isWorkspaceStub: Bool = false,
            recentLinkFailure: Bool = false,
            destinationIsTrash: Bool = false,
            sourceIsTrash: Bool = false,
            isCreate: Bool = false
        ) {
            self.changedFields = changedFields
            self.totalBytes = totalBytes
            self.isWorkspaceStub = isWorkspaceStub
            self.recentLinkFailure = recentLinkFailure
            self.destinationIsTrash = destinationIsTrash
            self.sourceIsTrash = sourceIsTrash
            self.isCreate = isCreate
        }

        public var carriesContent: Bool { changedFields.contains(.contents) }

        /// Any changed field other than the bytes. A create always carries some — it has a name
        /// and a parent — which is why a create is never a bare `media` upload.
        public var carriesMetadata: Bool {
            isCreate || !changedFields.subtracting(.contents).isEmpty
        }
    }


    /// The decision itself, which needs the framework's field set.
    extension UploadPlan {
        public static func choose(_ facts: UploadRequestFacts) -> UploadPlan {
            // SCR-0011 owns stub semantics; this follows its disposition. It is checked first
            // because a stub edit must never reach a Drive write of any shape.
            if facts.isWorkspaceStub, facts.carriesContent, !facts.isCreate {
                return .restoreStub
            }
            if let total = facts.totalBytes, total > DriveUploadLimits.maximumFileBytes {
                return .rejectedOverLimit(total)
            }
            // The trash pair, before the ordinary move path can claim either of them.
            if facts.destinationIsTrash, !facts.isCreate { return .trash }
            if facts.sourceIsTrash, !facts.destinationIsTrash, !facts.isCreate { return .untrash }

            guard facts.carriesContent else { return .metadataOnly }
            // A create of a Workspace stub uploads no content (R24's last line).
            if facts.isWorkspaceStub { return .metadataOnly }

            let total = facts.totalBytes ?? 0
            if total > DriveUploadLimits.resumableThreshold { return .resumable }
            if facts.recentLinkFailure { return .resumable }
            return facts.carriesMetadata ? .multipart : .media
        }
    }
#endif

/// The chunk boundaries of a resumable upload (R7, AC9).
public enum ChunkPlan {
    /// Every chunk except the last is `chunkBytes`; the last is the remainder. The result is
    /// empty for a zero-byte file, which Drive uploads with a single empty final chunk.
    public static func ranges(
        totalBytes: Int64,
        from offset: Int64 = 0,
        chunkBytes: Int64 = DriveUploadLimits.chunkBytes
    ) -> [Range<Int64>] {
        guard totalBytes > offset else { return [] }
        var ranges: [Range<Int64>] = []
        var start = max(0, offset)
        while start < totalBytes {
            let end = min(start + chunkBytes, totalBytes)
            ranges.append(start..<end)
            start = end
        }
        return ranges
    }

    /// Drive's `Content-Range` for one chunk: `bytes <first>-<last>/<total>`.
    public static func contentRange(_ range: Range<Int64>, totalBytes: Int64) -> String {
        "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(totalBytes)"
    }

    /// The resume probe: an empty `PUT` carrying `bytes */TOTAL`.
    public static func probeRange(totalBytes: Int64) -> String {
        "bytes */\(totalBytes)"
    }
}
