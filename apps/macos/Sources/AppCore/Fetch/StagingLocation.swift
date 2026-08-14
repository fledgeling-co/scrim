import Foundation

/// Where a download is staged, and the lock that says it is still being written.
///
/// The `fetch-` prefix is load-bearing: it is the whole of what `StagingSweeper` (clause 12) is
/// allowed to touch, so it is a constant here and referenced from the sweep rather than retyped
/// there. SCR-0007's upload staging lands in the same directory and must stay out of range.
public enum StagingLocation {
    /// Clause 2. Changing this changes what the sweeper deletes, so it lives in one place.
    public static let prefix = "fetch-"
    public static let fileExtension = "partial"

    /// `fetch-<fileId>-<uuid>.partial`.
    ///
    /// The file id is reduced to the characters a path component can carry. Drive ids are
    /// URL-safe today; a component that is not is a path escape, not a naming inconvenience.
    public static func filename(fileId: String, uuid: UUID = UUID()) -> String {
        "\(prefix)\(sanitized(fileId))-\(uuid.uuidString).\(fileExtension)"
    }

    /// True for a name this feature minted — the sweeper's whole predicate.
    public static func isStagingFilename(_ name: String) -> Bool {
        name.hasPrefix(prefix) && name.hasSuffix(".\(fileExtension)")
    }

    static func sanitized(_ fileId: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let mapped = String(fileId.map { allowed.contains($0) ? $0 : "_" })
        // A Drive id is ~33 characters; the cap is only here so a pathological identifier cannot
        // push the composed name past a filesystem limit.
        return String(mapped.prefix(64))
    }

    /// Creates the staging file inside `directory` and takes the exclusive `flock` clause 12
    /// depends on.
    public static func create(in directory: URL, fileId: String) throws -> StagedFile {
        let url = directory.appendingPathComponent(filename(fileId: fileId), isDirectory: false)
        return try StagedFile(url: url)
    }
}

/// One staging file, holding its own lock.
///
/// The lock is what makes clause 12's sweep safe on a ≥5 GB transfer: a modification-date
/// threshold cannot express "still in flight" for a fetch that runs for an hour, and a
/// `URLSessionDownloadTask` writes to its own private location, so the staging path is not touched
/// while the transfer runs and its mtime says nothing at all.
public final class StagedFile: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var descriptor: Int32?

    public enum StagingError: Error, CustomStringConvertible {
        case cannotCreate(path: String, errno: Int32)
        case cannotLock(path: String, errno: Int32)
        case cannotAdopt(path: String, errno: Int32)

        public var description: String {
            switch self {
            case let .cannotCreate(path, code):
                return "could not create staging file \(path): \(String(cString: strerror(code)))"
            case let .cannotLock(path, code):
                return "could not lock staging file \(path): \(String(cString: strerror(code)))"
            case let .cannotAdopt(path, code):
                return "could not move the download into \(path): \(String(cString: strerror(code)))"
            }
        }
    }

    init(url: URL) throws {
        self.url = url
        // O_EXCL: the uuid makes a collision impossible in practice, and silently reusing an
        // existing file would be a way to serve one fetch another's bytes.
        let fd = open(url.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
        guard fd >= 0 else { throw StagingError.cannotCreate(path: url.path, errno: errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            unlink(url.path)
            throw StagingError.cannotLock(path: url.path, errno: code)
        }
        descriptor = fd
    }

    /// Re-takes the lock once the transport has written the body.
    ///
    /// The transport may deliver by moving a completed download onto this path, which unlinks the
    /// placeholder inode this object locked and puts a *different* one at `url` — so the lock has
    /// to be taken again, or clause 12's guarantee would end at the last byte rather than at the
    /// completion handler. The old descriptor is released first: `flock` is per open file
    /// description, so a transport that wrote in place would otherwise have this object blocked
    /// on its own lock. The window between the two is not covered and does not need to be — the
    /// sweep runs once, from `init(domain:)`, when no fetch of this instance is in flight.
    func relock() throws {
        releaseLock()
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw StagingError.cannotAdopt(path: url.path, errno: errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            throw StagingError.cannotLock(path: url.path, errno: code)
        }
        lock.withLock { descriptor = fd }
    }

    /// The staged length, for clause 16's check and clause 8's `documentSize`.
    public var byteLength: Int64 {
        guard
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attributes[.size] as? NSNumber
        else { return 0 }
        return size.int64Value
    }

    /// Clause 11 — every non-success path deletes its own staging file *before* the completion
    /// handler is called.
    public func discard() {
        unlink(url.path)
        releaseLock()
    }

    /// Clause 12 — the lock is held until the completion handler returns, and released after.
    /// The file itself is left alone: on success the system clones and unlinks it (L347–350).
    public func releaseLock() {
        lock.lock()
        let fd = descriptor
        descriptor = nil
        lock.unlock()
        guard let fd else { return }
        flock(fd, LOCK_UN)
        close(fd)
    }

    deinit { releaseLock() }
}
