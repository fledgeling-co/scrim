import Foundation

/// The one checksum-consuming helper in this module (R6, AC12).
///
/// A null checksum means "this file has no checksum to compare" — Workspace-native documents
/// carry no `md5Checksum`, no `sha256Checksum` and no `headRevisionId` (Drive v3 `files`
/// reference via `claude-local.md` §2.4). It is never a corruption signal, and this type exposes
/// no result that says "mismatch" for a null input.
///
/// The transfer and conflict engines consume checksums and are out of scope here; R6's
/// obligation that they not read null as corruption is carried forward to SCR-0005 and the
/// conflict feature and cannot be discharged in this module.
public enum ContentComparison {
    public enum Result: Equatable, Sendable {
        /// Both sides carry a checksum and they agree.
        case checksumsMatch
        /// Both sides carry a checksum and they differ.
        case checksumsDiffer
        /// At least one side has no checksum, so the content-version token decided it. Normal
        /// for a Workspace-native document.
        case comparedByContentVersion(matches: Bool)
    }

    /// Compares two revisions of the same item.
    ///
    /// When either checksum is absent the comparison falls back to the content-version token.
    /// There is deliberately no `.corrupt` or `.mismatch` case reachable from a null input.
    public static func compare(
        localChecksum: String?,
        remoteChecksum: String?,
        localContentVersion: String,
        remoteContentVersion: String
    ) -> Result {
        guard let localChecksum, let remoteChecksum else {
            return .comparedByContentVersion(
                matches: localContentVersion == remoteContentVersion
            )
        }
        return localChecksum == remoteChecksum ? .checksumsMatch : .checksumsDiffer
    }

    /// Convenience over an `Item` and the remote metadata it is being compared against.
    public static func compare(
        item: Item,
        remoteMd5Checksum: String?,
        remoteContentVersion: String
    ) -> Result {
        compare(
            localChecksum: item.md5Checksum,
            remoteChecksum: remoteMd5Checksum,
            localContentVersion: item.contentVersion,
            remoteContentVersion: remoteContentVersion
        )
    }
}
