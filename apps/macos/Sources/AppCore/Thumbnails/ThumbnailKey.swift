import Foundation

/// R7 — the disk-cache key, **two components**: `{driveFileId, thumbnailVersion}`.
///
/// **`requestedSize` is deliberately absent, and this file is the one place it would return.** No
/// documented Drive parameter requests a thumbnail at a chosen size (spec Decisions, "Can a
/// thumbnail be requested at a chosen size?"), so R3a fetches the link unmodified and every size
/// Finder asks for yields *identical bytes*. A size component would therefore multiply the 200 MB
/// budget by a number nobody can predict, control or observe, storing the same image under each.
/// The research corpus proposes a three-component key; it assumed a size parameter that does not
/// exist.
///
/// The structural consequence is what makes AC3 hard to fake: **no initialiser here takes a size,
/// and neither does `ThumbnailRequestBuilder`**, so no code path can put one in a request.
public struct ThumbnailKey: Hashable, Sendable {
    public let fileId: String
    /// Drive's cache-invalidation token. Typed `String` because Drive's reference gives it wire
    /// type `string` with `int64` format.
    public let thumbnailVersion: String

    /// Nil when either component is missing or empty.
    ///
    /// A link with no version is **uncacheable rather than cached under a placeholder**: the
    /// version is the only invalidation signal we have, and an entry stored without one could never
    /// be superseded — it would serve the first preview of that file for the life of the install.
    /// Such a fetch still runs; it just writes nothing.
    public init?(fileId: String, thumbnailVersion: String?) {
        guard
            !fileId.isEmpty,
            let version = thumbnailVersion,
            !version.isEmpty
        else { return nil }
        self.fileId = fileId
        self.thumbnailVersion = version
    }

    /// The on-disk name. Drive ids are base64url-ish and versions are decimal, but neither is
    /// *contractually* filename-safe, so unsafe bytes are replaced and a digest of the raw pair is
    /// appended — replacement alone can collide two distinct keys onto one file, which would serve
    /// one file's preview for another.
    public var filename: String {
        "\(Self.sanitized(fileId))-\(Self.sanitized(thumbnailVersion))-\(digest).img"
    }

    var digest: String {
        Self.fnv1a("\(fileId)\u{0}\(thumbnailVersion)")
    }

    private static let safe: Set<Character> = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
    )

    static func sanitized(_ value: String) -> String {
        let mapped = String(value.map { safe.contains($0) ? $0 : "_" })
        // Long ids are truncated in the readable half only; the digest still separates them.
        return String(mapped.prefix(64))
    }

    /// FNV-1a, 64-bit, hex. Not a security primitive and not used as one — this only has to keep
    /// two distinct keys off one path, and it avoids a CryptoKit dependency for a filename.
    static func fnv1a(_ value: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}

/// The image GET's request line, composed in exactly one place.
///
/// **The signature takes no size.** That is AC3's structural half: a behavioural assertion that two
/// sizes produce one request can be satisfied by a cache that happens to hit; a builder that cannot
/// express a size cannot vary by one on any path, cached or not.
public enum ThumbnailRequestBuilder {
    public static func request(link: URL, accessToken: String) -> ThumbnailRequest {
        // Drive documents `thumbnailLink` as needing a credentialed request for a non-public file
        // (R5). The link itself is short-lived and is never persisted as a cache key (R6).
        ThumbnailRequest(url: link, headers: ["Authorization": "Bearer \(accessToken)"])
    }
}
