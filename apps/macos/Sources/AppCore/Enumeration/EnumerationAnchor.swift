import Foundation

/// The four container kinds this feature enumerates (clause 1).
///
/// Kept independent of `NSFileProviderItemIdentifier` so the whole pure layer — change
/// application, paging, the signalling decision — is testable without the framework. The one
/// adapter that crosses over is `EnumerationContainer+FileProvider.swift`.
public enum EnumerationContainer: Hashable, Sendable {
    case root
    case folder(String)
    case workingSet
    case trash

    /// The `parent_id` a root child carries in the store. Root children are real rows — My Drive
    /// and one per shared drive — rather than a list assembled in memory, so a shared drive
    /// appearing or disappearing travels through the change journal like any other change.
    public static let rootSentinel = "__scrim_root__"
    /// The `parent_id` a trashed item carries. Trashing is a re-parent (`NSFileProviderItem.h`),
    /// so the trash container is a parent value rather than a flag the enumerator branches on.
    public static let trashSentinel = "__scrim_trash__"
    /// Drive's own alias for the root folder of My Drive; also the `fileId` of the My Drive row.
    public static let myDriveFileId = "root"

    /// The `parent_id` an `itemPage` read filters on for this container, or nil where the
    /// container is not a parent at all (the working set is a membership set, not a folder).
    public var storeParentId: String? {
        switch self {
        case .root: return Self.rootSentinel
        case let .folder(id): return id
        case .trash: return Self.trashSentinel
        case .workingSet: return nil
        }
    }
}

/// Clause 12 and 18 — the sync anchor, which is a **generation key and not the tokens**.
///
/// An account with ten shared drives has eleven change-log tokens (clause 14). Serialising them
/// into the anchor would exceed the 500-byte cap, and `NSFileProviderEnumerating.h` says setting a
/// larger anchor "has the same effect as calling finishEnumeratingWithError with an expired sync
/// anchor error" — silently, with no error reported anywhere. The result would be a domain that
/// re-enumerates itself forever and never says why.
///
/// So the anchor is a fixed 12 bytes: a 4-byte magic and a big-endian generation. The tokens live
/// in `sync_anchors`, one row per log, and the generation resolves to that row set.
public struct EnumerationAnchor: Hashable, Sendable {
    /// Magic, so a stale anchor from a different encoding is rejected rather than read as a
    /// nonsense generation.
    static let magic: [UInt8] = Array("SCR1".utf8)
    public static let encodedByteCount = 12
    /// The framework's cap, quoted here because two separate assertions depend on it.
    public static let syncAnchorByteLimit = 500

    public let generation: Int64

    public init(generation: Int64) {
        self.generation = generation
    }

    public var data: Data {
        var bytes = Data(Self.magic)
        var big = UInt64(bitPattern: generation).bigEndian
        withUnsafeBytes(of: &big) { bytes.append(contentsOf: $0) }
        return bytes
    }

    public init?(data: Data) {
        guard data.count == Self.encodedByteCount else { return nil }
        let bytes = [UInt8](data)
        guard Array(bytes.prefix(4)) == Self.magic else { return nil }
        var value: UInt64 = 0
        for byte in bytes.suffix(8) { value = (value << 8) | UInt64(byte) }
        self.init(generation: Int64(bitPattern: value))
    }
}

/// Clause 8 — an enumeration page, capped at 500 bytes.
///
/// A page over the cap does not error: "Setting a larger `nextPage` interrupts the enumeration"
/// (`NSFileProviderEnumerating.h`). Drive's `nextPageToken` is normally short, but Google
/// documents no upper bound on it, so the encoding has two forms and picks between them by
/// measuring rather than by hoping:
///
/// - **inline** — tag `0x01`, then the Drive token's UTF-8. Used whenever it fits.
/// - **spilled** — tag `0x02`, then a UUID string. The Drive token is written to `page_cursors`
///   and the page carries only the fixed-width key.
///
/// A page also carries the store cursor (`after`, the last `file_id` emitted) for containers that
/// page out of the store rather than out of Drive.
public enum PageCursor {
    public static let pageByteLimit = 500
    static let inlineTag: UInt8 = 0x01
    static let spilledTag: UInt8 = 0x02
    /// A UUID string is 36 bytes; with the tag that is 37, which is fixed width by construction.
    static let spilledByteCount = 37

    public enum Decoded: Equatable, Sendable {
        case inline(String)
        case spilled(key: String)
    }

    /// Encodes a Drive token, spilling when it will not fit. Returns the encoded page and, when it
    /// spilled, the key the caller must persist alongside the token.
    public static func encode(driveToken: String) -> (page: Data, spillKey: String?) {
        var inline = Data([inlineTag])
        inline.append(contentsOf: Array(driveToken.utf8))
        if inline.count <= pageByteLimit { return (inline, nil) }

        let key = UUID().uuidString
        var spilled = Data([spilledTag])
        spilled.append(contentsOf: Array(key.utf8))
        return (spilled, key)
    }

    public static func decode(_ page: Data) -> Decoded? {
        guard let tag = page.first else { return nil }
        let payload = String(decoding: page.dropFirst(), as: UTF8.self)
        switch tag {
        case inlineTag: return .inline(payload)
        case spilledTag: return .spilled(key: payload)
        default: return nil
        }
    }

    /// The system's own initial pages carry sort constants rather than our encoding; anything that
    /// is not one of our tags is a start-from-the-beginning request.
    public static func isInitialPage(_ page: Data) -> Bool {
        guard let tag = page.first else { return true }
        return tag != inlineTag && tag != spilledTag
    }
}
