import CryptoKit
import Foundation

/// Clause 2a — the local clone's `md5Checksum`, streamed and cached.
///
/// Two structural rules, both load-bearing:
///
/// - **Streamed, never buffered.** `SYNTHESIS.md`: "stream to disk, never buffer file bodies". The
///   same rule SCR-0007's R14 puts on the upload path applies here for the same reason — the clone
///   can be gigabytes, and the extension is a memory-constrained process. No whole-file read
///   appears in this type, and a source scan in `LocalChecksumTests` asserts that none ever does.
/// - **Cached by `(size, mtime, inode)`.** Clause 2 runs on every save of an item whose remote
///   identity moved, which for a file being edited repeatedly is every save. Re-hashing an
///   unchanged multi-gigabyte clone each time is a foreseeable stall rather than an edge case. The
///   key is the triple rather than the path, because a clone path is reused and mtime alone has
///   one-second granularity on some filesystems.
public struct LocalChecksum: Sendable {
    /// 1 MiB. Large enough that syscall overhead disappears, small enough that the resident set
    /// does not follow the file size.
    public static let chunkBytes = 1 << 20

    public struct Key: Hashable, Sendable {
        public let size: Int64
        public let modifiedAt: TimeInterval
        public let inode: UInt64

        public init(size: Int64, modifiedAt: TimeInterval, inode: UInt64) {
            self.size = size
            self.modifiedAt = modifiedAt
            self.inode = inode
        }
    }

    private let cache: Cache

    public init(cache: Cache = Cache()) {
        self.cache = cache
    }

    /// The clone's MD5 as lowercase hex — the same spelling Drive's `md5Checksum` uses, so the two
    /// compare directly.
    ///
    /// Returns nil when the file cannot be read at all. Nil is "cannot decide", and
    /// `ConflictDecision` takes the conservative arm on it rather than treating it as agreement.
    public func checksum(ofFileAt url: URL) -> String? {
        guard let key = Self.key(for: url) else { return nil }
        if let cached = cache.value(for: key) { return cached }
        guard let digest = Self.streamedDigest(url) else { return nil }
        cache.store(digest, for: key)
        return digest
    }

    static func key(for url: URL) -> Key? {
        guard
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attributes[.size] as? NSNumber,
            let modified = attributes[.modificationDate] as? Date,
            let inode = attributes[.systemFileNumber] as? NSNumber
        else { return nil }
        return Key(
            size: size.int64Value,
            modifiedAt: modified.timeIntervalSince1970,
            inode: inode.uint64Value
        )
    }

    /// Chunked through a `FileHandle`. The whole file never exists in this process at once.
    static func streamedDigest(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: chunkBytes)
            } catch {
                return nil
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Shared across callbacks, so a second `modifyItem` for the same unchanged clone is free.
    public final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [Key: String] = [:]
        private let capacity: Int

        public init(capacity: Int = 64) {
            self.capacity = capacity
        }

        func value(for key: Key) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return entries[key]
        }

        func store(_ value: String, for key: Key) {
            lock.lock()
            defer { lock.unlock() }
            // A bounded map rather than an unbounded one: this lives for the life of the extension
            // process, and a cache with no ceiling is a leak with a nicer name. Eviction is
            // wholesale because the entries are interchangeable — the cost of a miss is one rehash.
            if entries.count >= capacity { entries.removeAll(keepingCapacity: true) }
            entries[key] = value
        }
    }
}
