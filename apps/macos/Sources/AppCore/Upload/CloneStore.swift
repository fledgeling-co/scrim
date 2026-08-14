import Foundation

/// Our own copy of the bytes the system handed us.
///
/// The header is explicit that the file at the `contents` URL "is owned by the system and is
/// unlinked after the completion handler is called". A transfer that outlives its callback —
/// which is every resumable upload, and the whole reason clause 9 can resume after a kill — must
/// therefore have copied it into our own container first. Without this there is nothing on disk to
/// resume from and the clone path column has nothing to hold.
public protocol CloneStoring: Sendable {
    /// Copies `url` into our container and returns where it landed.
    func clone(_ url: URL, itemIdentifier: String) throws -> URL
    /// Removes a clone once its transfer reached a terminal state.
    func discard(atPath path: String)
}

public struct DirectoryCloneStore: CloneStoring {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The clone lives beside the store, in the App Group container the extension and the app
    /// share, so a relaunched extension finds it exactly where the row says it is.
    public init(container: URL, subdirectory: String = "upload-clones") {
        self.directory = container.appendingPathComponent(subdirectory, isDirectory: true)
    }

    public func clone(_ url: URL, itemIdentifier: String) throws -> URL {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        // The identifier is not a filename — it carries `:` separators — so the clone is named by
        // a digest of it plus a nonce. The nonce matters: two attempts for one item must not race
        // over one path while the first is still being read.
        let destination = directory.appendingPathComponent(
            "\(CloneNaming.token(for: itemIdentifier))-\(UUID().uuidString).clone"
        )
        // A file-to-file copy. Nothing here reads the bytes into this process (R14).
        try FileManager.default.copyItem(at: url, to: destination)
        return destination
    }

    public func discard(atPath path: String) {
        try? FileManager.default.removeItem(atPath: path)
    }
}

public enum CloneNaming {
    /// A filesystem-safe token for an item identifier. Not reversible and not meant to be — the
    /// row carries the identifier, and this only has to avoid collisions.
    public static func token(for itemIdentifier: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in itemIdentifier.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 36)
    }
}
