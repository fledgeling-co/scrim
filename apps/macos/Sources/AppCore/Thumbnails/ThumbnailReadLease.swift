import Foundation

/// R12 — the handle that protects one cache entry from eviction while its bytes are being read.
///
/// **Released from `deinit` as well as explicitly**, because a leaked lease is not a slow leak: it
/// is an entry that can never be evicted again, and eviction skips leased entries rather than
/// blocking on them (R12), so one leak permanently lowers the cache's usable size.
public final class ThumbnailReadLease: @unchecked Sendable {
    public let key: ThumbnailKey
    public let domainId: String
    public let url: URL
    private let onRelease: @Sendable () -> Void
    private let lock = NSLock()
    private var released = false

    init(key: ThumbnailKey, domainId: String, url: URL, onRelease: @escaping @Sendable () -> Void) {
        self.key = key
        self.domainId = domainId
        self.url = url
        self.onRelease = onRelease
    }

    /// Idempotent — the read path releases on both success and failure, and `deinit` releases
    /// again for whichever path forgot.
    public func release() {
        let first: Bool = lock.withLock {
            if released { return false }
            released = true
            return true
        }
        guard first else { return }
        onRelease()
    }

    public var isReleased: Bool { lock.withLock { released } }

    deinit { release() }
}
