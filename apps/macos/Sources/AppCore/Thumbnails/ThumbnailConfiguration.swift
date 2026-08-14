import Foundation

/// A4's injected bounds. **Every test reads from here, never from a literal**, so a retune does not
/// falsify a criterion.
///
/// None of these four numbers is a measured target. The 2-concurrent figure traces to
/// `openai-gpt56.md`'s scheduler table, which self-tags `<CONFIDENCE:LOW>`; the other three have no
/// source at all and are our judgement. The one most likely to move is
/// `maxInFlightThumbnails` — the header warns the system cancels a batch taking "more than a few
/// tens seconds", and two concurrent fetches over a 200-item icon-view batch cannot plausibly
/// finish inside that window.
public struct ThumbnailConfiguration: Sendable, Equatable {
    /// R13 — how many image GETs may be in flight on the thumbnail scheduler at once.
    public var maxInFlightThumbnails: Int
    /// R11 — a response over this is abandoned mid-stream and reported as *no thumbnail*.
    public var maxThumbnailBytes: Int64
    /// R12 — the LRU bound on the disk cache.
    public var maxCacheBytes: Int64
    /// R10 — the streaming chunk. The peak bytes any one in-flight fetch may hold.
    public var streamChunkBytes: Int
    /// R6's hard cap — **image GETs per item per batch, regardless of failure-class sequence**.
    /// Two, so a 401 followed by a 403 ends the item rather than buying a third request.
    public var maximumImageRequestsPerItem: Int
    /// R6's other half — `files.get` calls per item per batch.
    public var maximumMetadataRequestsPerItem: Int
    /// How long the scheduler waits before re-testing admission. Injected so a test can drive it
    /// fast; the default is short because the thing it waits on (R14) is a user download finishing.
    public var admissionPollInterval: TimeInterval
    /// R17 — the 429 ladder, applied to this scheduler alone.
    public var backoff: Backoff

    public init(
        maxInFlightThumbnails: Int = 2,
        maxThumbnailBytes: Int64 = 2 * 1024 * 1024,
        maxCacheBytes: Int64 = 200 * 1024 * 1024,
        streamChunkBytes: Int = 64 * 1024,
        maximumImageRequestsPerItem: Int = 2,
        maximumMetadataRequestsPerItem: Int = 1,
        admissionPollInterval: TimeInterval = 0.05,
        backoff: Backoff = Backoff(base: 0.5, cap: 64)
    ) {
        self.maxInFlightThumbnails = maxInFlightThumbnails
        self.maxThumbnailBytes = maxThumbnailBytes
        self.maxCacheBytes = maxCacheBytes
        self.streamChunkBytes = streamChunkBytes
        self.maximumImageRequestsPerItem = maximumImageRequestsPerItem
        self.maximumMetadataRequestsPerItem = maximumMetadataRequestsPerItem
        self.admissionPollInterval = admissionPollInterval
        self.backoff = backoff
    }
}

extension Backoff: Equatable {
    public static func == (lhs: Backoff, rhs: Backoff) -> Bool {
        lhs.base == rhs.base && lhs.cap == rhs.cap
    }
}
