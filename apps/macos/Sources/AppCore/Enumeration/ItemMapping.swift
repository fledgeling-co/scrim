import CryptoKit
import Foundation
import SyncStore

/// Clause 5 — Drive's fields to the two version components, and to the stored row.
///
/// **`contentVersion` never carries Drive's `version`.** Drive documents `version` as capturing
/// *every* server-side change, renames and moves included. Putting it in `contentVersion` — as
/// `openai-gpt56.md` §1.5 proposes — makes every rename look like a content change to the system,
/// which "assumes that the contents have changed and will trigger a redownload if necessary"
/// (`NSFileProviderItem.h`) and invalidates the thumbnail cache with it. `claude-local.md` §5.4's
/// mapping is taken instead: `md5Checksum` where Drive supplies one, else `headRevisionId`.
///
/// **Both components are digests, and fixed width is a hard requirement.**
/// `NSFileProviderItemVersion` states that "components are limited to 128 bytes in size", and the
/// header documents no recovery behaviour for an oversized one — so nothing here is ever the raw
/// field. A SHA-256 is 32 bytes whatever it is taken over.
public enum ItemMapping {
    public struct Versions: Sendable, Equatable {
        public let contentVersion: Data
        public let metadataVersion: Data
    }

    // MARK: - Versions

    public static func versions(for file: DriveFile) -> Versions {
        Versions(
            contentVersion: contentVersion(for: file),
            metadataVersion: metadataVersion(for: file)
        )
    }

    static func contentVersion(for file: DriveFile) -> Data {
        if file.isWorkspaceNative {
            // SCR-0011 clause 10 owns this, and the derivation lives in `WorkspaceItemVersion`
            // rather than here: it is taken over the **exact stub bytes** clause 3 writes, plus
            // `thumbnailVersion`, and a second copy of that recipe in this file would drift from
            // the one the stub provider stages.
            //
            // `modifiedTime` and Drive `version` stay out — they move on every server-side change
            // and would invalidate every local stub. `thumbnailVersion` is in, because the
            // system's thumbnail cache invalidates on `contentVersion` alone, so without it macOS
            // would hold the first preview of a Doc forever.
            return WorkspaceItemVersion.contentVersion(
                fileId: file.id,
                webViewLink: file.webViewLink,
                thumbnailVersion: file.thumbnailVersion
            )
        }
        if let md5 = file.md5Checksum, !md5.isEmpty {
            return digest(["md5", md5])
        }
        if let revision = file.headRevisionId, !revision.isEmpty {
            return digest(["rev", revision])
        }
        // A folder or a shortcut has no content to version, and neither does a binary file Drive
        // has not finished processing. A constant derived from the identity is stable across
        // renames and moves, which is the property that matters: it must not move for a reason
        // that is not a content change.
        return digest(["none", file.id])
    }

    static func metadataVersion(for file: DriveFile) -> Data {
        // `version + name + parents + trashed` plus the capability subset (clause 5). Parents are
        // sorted so the digest does not move when Drive returns them in a different order.
        digest(
            [
                "meta",
                file.version.map(String.init) ?? "",
                file.name,
                ByteWiseOrder.sorted(file.parents).joined(separator: ","),
                file.trashed ? "1" : "0",
                (file.capabilities ?? DriveCapabilities()).versionToken,
            ]
        )
    }

    /// A length-prefixed join, so no combination of field values can produce the digest of a
    /// different combination — `["a", "bc"]` and `["ab", "c"]` must not collide.
    static func digest(_ components: [String]) -> Data {
        var input = Data()
        for component in components {
            let bytes = Data(component.utf8)
            var length = UInt32(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { input.append(contentsOf: $0) }
            input.append(bytes)
        }
        return Data(SHA256.hash(data: input))
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Rows

    /// One Drive file as a store row.
    ///
    /// `name` is passed in rather than taken from the file, because the emitted filename is the
    /// disambiguator's (clause 6) and depends on the file's siblings — a mapping that read
    /// `file.name` here would put the colliding name in the row and the disambiguated one on the
    /// wire, and the two would drift.
    public static func item(
        from file: DriveFile,
        domainId: String,
        emittedName: String,
        driveId: String?
    ) -> Item {
        let versions = versions(for: file)
        return Item(
            fileId: file.id,
            domainId: domainId,
            driveId: driveId ?? file.driveId,
            // Trashing is a re-parent, not a delete (`NSFileProviderItem.h`), so a trashed item's
            // stored parent is the trash sentinel and it leaves its old folder's listing that way.
            parentId: file.trashed
                ? EnumerationContainer.trashSentinel
                : CanonicalParent.choose(from: file.parents),
            // SCR-0011 clause 4 — a Workspace-native item carries the stub extension on its name,
            // and clause 7 hides it in Finder. It is applied *after* SCR-0005's disambiguation
            // rather than before, because the disambiguator resolves collisions among Drive names
            // and two documents called "Plan" collide as "Plan", not as "Plan.gdoc".
            name: workspaceName(for: file, emittedName: emittedName),
            mimeType: file.mimeType,
            remoteModifiedAt: file.modifiedTime.flatMap(DriveTimestamp.parse),
            remoteSize: file.size,
            driveVersion: file.version,
            contentVersion: hex(versions.contentVersion),
            metadataVersion: hex(versions.metadataVersion),
            isTrashed: file.trashed,
            isShortcut: file.isShortcut,
            shortcutTargetId: file.shortcutDetails?.targetId,
            isWorkspaceDoc: file.isWorkspaceNative,
            resourceKey: file.resourceKey,
            webViewLink: file.webViewLink,
            thumbnailLink: file.thumbnailLink,
            thumbnailVersion: file.thumbnailVersion,
            hasThumbnail: file.hasThumbnail,
            isShared: file.shared,
            isOwnedByMe: file.ownedByMe,
            md5Checksum: file.md5Checksum,
            sha256Checksum: file.sha256Checksum
        )
    }

    /// SCR-0011 clause 4's extension, applied only to a Workspace-native file.
    static func workspaceName(for file: DriveFile, emittedName: String) -> String {
        guard let kind = WorkspaceKind.kind(forMimeType: file.mimeType) else { return emittedName }
        return kind.filename(forDriveName: emittedName)
    }
}

/// Drive returns RFC 3339 with fractional seconds; `ISO8601DateFormatter`'s default options
/// reject those, so both spellings are tried rather than dropping a timestamp on the floor.
public enum DriveTimestamp {
    private static let withFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public static func parse(_ value: String) -> Date? {
        withFraction.date(from: value) ?? plain.date(from: value)
    }
}
