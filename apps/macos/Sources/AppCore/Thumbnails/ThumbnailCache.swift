import Foundation
import SyncStore

/// R7, R8, R12, R25 — the bounded, leased, per-domain disk cache.
public protocol ThumbnailCaching: Sendable {
    /// R8's half of a cache hit: takes the read lease **before** the bytes are opened, and returns
    /// nil when the entry is absent. Issues no network call by construction — there is no
    /// collaborator here that could.
    func openForReading(_ key: ThumbnailKey, domainId: String) -> ThumbnailReadLease?
    /// Reads a leased entry. The caller releases the lease on success *and* on failure.
    func bytes(of lease: ThumbnailReadLease) throws -> Data
    /// A scratch path the transport streams into. Not visible to `openForReading` until committed,
    /// so a fetch abandoned mid-stream (R11) leaves nothing a later batch could serve.
    func stagingLocation(for key: ThumbnailKey, domainId: String) throws -> URL
    /// Publishes a staged file and runs eviction (R12).
    func commit(staged: URL, key: ThumbnailKey, domainId: String) throws
    func discard(staged: URL)
    /// R25 — deletes every entry for a domain, durably.
    func purgeDomain(_ domainId: String) throws
    func totalBytes() throws -> Int64
    func entryCount(domainId: String) throws -> Int
}

public enum ThumbnailCacheError: Error, CustomStringConvertible {
    case entryVanished(URL)

    public var description: String {
        switch self {
        case let .entryVanished(url): return "thumbnail cache entry vanished: \(url.lastPathComponent)"
        }
    }
}

/// The shipping cache: files in the shared App Group container, **never inside the File Provider
/// replicated storage path** (R7) — anything written there is content the system believes it owns.
///
/// LRU order is the file's modification date, which the read path touches. Not `contentAccessDate`:
/// atime is mount-option dependent and can be frozen, which would make eviction order arbitrary
/// while looking like it worked.
public final class DiskThumbnailCache: ThumbnailCaching, DomainPurging, @unchecked Sendable {
    public static let directoryName = "Thumbnails"
    static let stagingSuffix = ".partial"

    private let location: AppGroupLocating
    private let configuration: ThumbnailConfiguration
    private let clock: DateProviding
    private let manager = FileManager.default
    private let lock = NSLock()
    /// Lease counts, keyed by resolved path. An entry with a positive count is skipped by eviction.
    private var leases: [String: Int] = [:]

    public init(
        location: AppGroupLocating,
        configuration: ThumbnailConfiguration = ThumbnailConfiguration(),
        clock: DateProviding = SystemClock()
    ) {
        self.location = location
        self.configuration = configuration
        self.clock = clock
    }

    // MARK: - Layout

    func root() throws -> URL {
        try location.storeDirectory().appendingPathComponent(Self.directoryName, isDirectory: true)
    }

    func directory(for domainId: String) throws -> URL {
        try root().appendingPathComponent(ThumbnailKey.sanitized(domainId), isDirectory: true)
    }

    func url(for key: ThumbnailKey, domainId: String) throws -> URL {
        try directory(for: domainId).appendingPathComponent(key.filename)
    }

    // MARK: - Reading

    public func openForReading(_ key: ThumbnailKey, domainId: String) -> ThumbnailReadLease? {
        guard let url = try? url(for: key, domainId: domainId) else { return nil }
        let path = Self.leaseKey(url)
        // The lease is taken first and dropped if the entry turns out to be absent, so eviction can
        // never win a race against a read that is about to open the file.
        lock.withLock { leases[path, default: 0] += 1 }
        guard manager.fileExists(atPath: path) else {
            releasePath(path)
            return nil
        }
        return ThumbnailReadLease(key: key, domainId: domainId, url: url) { [weak self] in
            self?.releasePath(path)
        }
    }

    public func bytes(of lease: ThumbnailReadLease) throws -> Data {
        guard let handle = try? FileHandle(forReadingFrom: lease.url) else {
            throw ThumbnailCacheError.entryVanished(lease.url)
        }
        defer { try? handle.close() }
        // Bounded by the same cap the transport enforces: nothing over it was ever committed, so a
        // larger file here means the container was written by something else.
        let data =
            (try? handle.read(upToCount: Int(configuration.maxThumbnailBytes))) ?? Data()
        guard !data.isEmpty else { throw ThumbnailCacheError.entryVanished(lease.url) }
        touch(lease.url)
        return data
    }

    // MARK: - Writing

    public func stagingLocation(for key: ThumbnailKey, domainId: String) throws -> URL {
        let directory = try directory(for: domainId)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(
            "\(key.filename)-\(UUID().uuidString)\(Self.stagingSuffix)"
        )
    }

    public func commit(staged: URL, key: ThumbnailKey, domainId: String) throws {
        let destination = try url(for: key, domainId: domainId)
        try manager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        _ = try? manager.replaceItemAt(destination, withItemAt: staged)
        if !manager.fileExists(atPath: destination.path) {
            try manager.moveItem(at: staged, to: destination)
        }
        touch(destination)
        try evictIfNeeded(protecting: destination)
    }

    public func discard(staged: URL) {
        try? manager.removeItem(at: staged)
    }

    // MARK: - R25

    /// Removal, never sign-out. SCR-0004 clause 16a leaves a signed-out domain registered and
    /// browsable — "signed out · local files kept" — so purging there would blank a still-mounted
    /// domain in icon view the moment the user signed out, which reads as "signing out deleted my
    /// files". Purge belongs to `purgeDomain`, where the account's rows and replica are gone too.
    public func purgeDomain(_ domainId: String) throws {
        guard let directory = try? directory(for: domainId) else { return }
        guard manager.fileExists(atPath: directory.path) else { return }
        try manager.removeItem(at: directory)
    }

    // MARK: - R12

    public func totalBytes() throws -> Int64 {
        try entries().reduce(0) { $0 + $1.size }
    }

    public func entryCount(domainId: String) throws -> Int {
        guard let directory = try? directory(for: domainId),
            manager.fileExists(atPath: directory.path)
        else { return 0 }
        return try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasSuffix(Self.stagingSuffix) }
            .count
    }

    struct Entry {
        var url: URL
        var size: Int64
        var modified: Date
    }

    func entries() throws -> [Entry] {
        let root = try root()
        guard manager.fileExists(atPath: root.path) else { return [] }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard
            let walker = manager.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )
        else { return [] }
        var found: [Entry] = []
        for case let url as URL in walker {
            guard url.lastPathComponent.hasSuffix(".img") else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            found.append(
                Entry(
                    url: url,
                    size: Int64(values?.fileSize ?? 0),
                    modified: values?.contentModificationDate ?? .distantPast
                )
            )
        }
        return found
    }

    /// **Eviction skips leased entries rather than blocking on them**, and where every candidate is
    /// leased it makes no progress and the cache is permitted to exceed the bound until a lease
    /// closes (R12). Blocking here would be worse than being over budget: the caller is the batch
    /// that is about to serve one of those leased reads.
    ///
    /// The entry just committed is protected for this pass. It is the most recently used by
    /// definition, and without the guard a commit made while every older entry is leased evicts its
    /// own work — the cache would stay under bound by never keeping anything.
    func evictIfNeeded(protecting protected: URL? = nil) throws {
        var candidates = try entries()
            .filter { $0.url.standardizedFileURL != protected?.standardizedFileURL }
            .sorted { $0.modified < $1.modified }
        var total = try entries().reduce(0) { $0 + $1.size }
        guard total > configuration.maxCacheBytes else { return }
        while total > configuration.maxCacheBytes, !candidates.isEmpty {
            let entry = candidates.removeFirst()
            let leased = lock.withLock { (leases[Self.leaseKey(entry.url)] ?? 0) > 0 }
            if leased { continue }
            guard (try? manager.removeItem(at: entry.url)) != nil else { continue }
            total -= entry.size
        }
    }

    // MARK: - Internals

    /// Lease identity, normalised.
    ///
    /// `/var` is a symlink to `/private/var` on macOS, and a directory enumeration resolves it while
    /// a composed path does not — so a lease taken under one spelling would be invisible to an
    /// eviction pass reading the other, and the leased entry would be deleted out from under an
    /// open read.
    static func leaseKey(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func releasePath(_ path: String) {
        lock.withLock {
            guard let count = leases[path] else { return }
            if count <= 1 {
                leases.removeValue(forKey: path)
            } else {
                leases[path] = count - 1
            }
        }
    }

    func leaseCount(for key: ThumbnailKey, domainId: String) -> Int {
        guard let url = try? url(for: key, domainId: domainId) else { return 0 }
        return lock.withLock { leases[Self.leaseKey(url)] ?? 0 }
    }

    private func touch(_ url: URL) {
        try? manager.setAttributes([.modificationDate: clock.now()], ofItemAtPath: url.path)
    }
}
