import AppCore
import SyncStore
import XCTest

// MARK: - Doubles

/// Records what it was asked to do, **in order**. The ordering is the point: AC13 and AC5 both turn
/// on when something happened relative to something else, and a double that only recorded totals
/// would pass an implementation that did the right things in the wrong sequence.
final class RecordingDrive: DriveWriting, @unchecked Sendable {
    struct Call: Equatable {
        let verb: String
        let detail: String
    }

    let lock = NSLock()
    private(set) var calls: [Call] = []
    /// Fails the resumable session open, the first chunk, or the finalising probe.
    enum FailurePoint: Equatable { case none, sessionOpen, chunk, finalise, wholeFile }
    var failAt: FailurePoint = .none
    var createdFile: DriveFile?
    /// `files.update` responses, and a step index to fail at (for AC14).
    var failUpdateAtCallIndex: Int?
    private var updateCount = 0

    func record(_ verb: String, _ detail: String) {
        lock.lock()
        calls.append(Call(verb: verb, detail: detail))
        lock.unlock()
    }

    var verbs: [String] {
        lock.lock()
        defer { lock.unlock() }
        return calls.map(\.verb)
    }

    func generateFileIds(count: Int) async throws -> [String] {
        record("generateIds", String(count))
        return (0..<count).map { "generated-\($0)" }
    }

    func createMetadata(_ patch: DriveMetadataPatch) async throws -> DriveFile {
        record("files.create", patch.name ?? "")
        return DriveFile(id: "created", name: patch.name ?? "")
    }

    func updateMetadata(
        fileId: String,
        patch: DriveMetadataPatch,
        addParents: [String],
        removeParents: [String]
    ) async throws -> DriveFile {
        record("files.update", "\(fileId)→\(patch.name ?? "")")
        lock.lock()
        let index = updateCount
        updateCount += 1
        let shouldFail = failUpdateAtCallIndex == index
        lock.unlock()
        if shouldFail { throw DriveWriteFailure(status: 500, message: "rename refused") }
        return DriveFile(id: fileId, name: patch.name ?? "")
    }

    func uploadWholeFile(
        fileId: String?,
        patch: DriveMetadataPatch,
        plan: UploadPlan,
        fileURL: URL,
        contentType: String,
        addParents: [String],
        removeParents: [String]
    ) async throws -> DriveFile {
        record("upload.whole", patch.name ?? "")
        if failAt == .wholeFile {
            throw DriveWriteFailure(status: 500, message: "upload refused")
        }
        return createdFile
            ?? DriveFile(
                id: "conflict-copy",
                name: patch.name ?? "",
                parents: patch.parents ?? [],
                size: 12
            )
    }

    func startResumableSession(
        fileId: String?,
        patch: DriveMetadataPatch,
        totalBytes: Int64,
        contentType: String,
        addParents: [String],
        removeParents: [String]
    ) async throws -> URL {
        record("session.open", patch.name ?? "")
        if failAt == .sessionOpen {
            throw DriveWriteFailure(status: 500, message: "session refused")
        }
        return URL(string: "https://upload.example/session")!
    }

    func putChunk(
        sessionUri: URL,
        fileURL: URL,
        byteRange: Range<Int64>,
        totalBytes: Int64
    ) async throws -> ResumableAnswer {
        record("session.chunk", "\(byteRange.lowerBound)-\(byteRange.upperBound)")
        if failAt == .chunk {
            throw DriveWriteFailure(status: 500, message: "chunk refused")
        }
        return ResumableAnswer(
            status: 200,
            file: createdFile ?? DriveFile(id: "conflict-copy", name: "copy", size: totalBytes)
        )
    }

    func probeSession(sessionUri: URL, totalBytes: Int64) async throws -> ResumableAnswer {
        record("session.probe", String(totalBytes))
        if failAt == .finalise {
            throw DriveWriteFailure(status: 500, message: "probe refused")
        }
        return ResumableAnswer(status: 200, file: DriveFile(id: "conflict-copy", name: "copy"))
    }

    func deleteFile(fileId: String) async throws {
        record("files.delete", fileId)
    }
}

/// An in-memory `ConflictRecordWriting`, recording call order.
final class FakeConflictRecords: ConflictRecordWriting, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var records: [Int64: Conflict] = [:]
    private(set) var log: [String] = []
    var openThrows = false
    private var nextId: Int64 = 1

    func note(_ entry: String) {
        lock.lock()
        log.append(entry)
        lock.unlock()
    }

    @discardableResult
    func open(_ conflict: Conflict) throws -> Conflict {
        note("open")
        if openThrows { throw StoreFailure.refused }
        lock.lock()
        defer { lock.unlock() }
        var stored = conflict
        stored.id = nextId
        nextId += 1
        records[stored.id!] = stored
        return stored
    }

    func close(id: Int64, resolution: ConflictResolution, at closedAt: Date) throws {
        note("close:\(resolution.rawValue)")
        lock.lock()
        defer { lock.unlock() }
        records[id]?.resolution = resolution
        records[id]?.closedAt = closedAt
    }

    func recordSwapStep(id: Int64, step: ConflictSwapStep?) throws {
        note("swapStep:\(step?.rawValue ?? "nil")")
        lock.lock()
        defer { lock.unlock() }
        records[id]?.swapStep = step
    }

    func reopen(id: Int64) throws {
        note("reopen")
        lock.lock()
        defer { lock.unlock() }
        records[id]?.resolution = .unresolved
        records[id]?.closedAt = nil
    }

    func markTrashed(id: Int64, side: ConflictSide, isTrashed: Bool) throws {
        note("trash:\(side.rawValue):\(isTrashed)")
        lock.lock()
        defer { lock.unlock() }
        switch side {
        case .conflictCopy: records[id]?.isLocalTrashed = isTrashed
        case .original: records[id]?.isRemoteTrashed = isTrashed
        }
    }

    func acknowledgeClosure(id: Int64, at acknowledgedAt: Date) throws {
        note("acknowledge")
        lock.lock()
        defer { lock.unlock() }
        records[id]?.closureAcknowledgedAt = acknowledgedAt
    }

    func conflicts(involving fileIds: [String], openOnly: Bool) throws -> [Conflict] {
        lock.lock()
        defer { lock.unlock() }
        let wanted = Set(fileIds)
        return records.values
            .filter { wanted.contains($0.localFileId) || wanted.contains($0.remoteFileId) }
            .filter { !openOnly || $0.isOpen }
            .sorted { ($0.id ?? 0) < ($1.id ?? 0) }
    }

    enum StoreFailure: Error { case refused }
}

/// Records the order of the two things clause 4 has to do before the copy is uploaded.
final class FakeCanceller: InFlightUploadCancelling, @unchecked Sendable {
    private let lock = NSLock()
    var inFlight = false
    private(set) var cancelled: [String] = []
    let shared: SharedLog

    init(shared: SharedLog) { self.shared = shared }

    func hasInFlightUpload(itemIdentifier: String) -> Bool { inFlight }

    func cancelInFlightUpload(itemIdentifier: String) -> Bool {
        lock.lock()
        cancelled.append(itemIdentifier)
        lock.unlock()
        shared.append("progress.cancel")
        shared.append("queueRow.terminal")
        return true
    }
}

/// One ordered log both the canceller and the uploader write to, so "before" is assertable rather
/// than inferred from two separate counts.
final class SharedLog: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var entries: [String] = []

    func append(_ entry: String) {
        lock.lock()
        entries.append(entry)
        lock.unlock()
    }
}

/// A `ConflictCopyUploading` that logs into the shared log and can fail.
struct LoggingUploader: ConflictCopyUploading {
    let shared: SharedLog
    var fails = false
    var file: DriveFile?

    func uploadCopy(
        cloneURL: URL,
        name: String,
        parentFileId: String,
        contentType: String
    ) async throws -> DriveFile {
        shared.append("copy.upload")
        if fails { throw DriveWriteFailure(status: 500, message: "refused") }
        return file
            ?? DriveFile(id: "copy-1", name: name, parents: [parentFileId], size: 9)
    }
}
