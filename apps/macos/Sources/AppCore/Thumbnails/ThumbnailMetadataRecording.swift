import Foundation
import SyncStore

/// R3 — the three thumbnail columns, written back after a validated image.
///
/// Declared here rather than imported for the reason `DomainPurging` is: this feature depends on
/// the *capability*, and the concrete store is SCR-0001's.
public protocol ThumbnailMetadataRecording: Sendable {
    func recordThumbnailMetadata(
        domainId: String,
        fileId: String,
        thumbnailLink: String?,
        thumbnailVersion: String?,
        hasThumbnail: Bool
    ) throws
}

/// SCR-0002's auth collaborator, as this path needs it: a token, and a way to force a refresh for
/// R6's 401 row.
public protocol ThumbnailTokenProviding: Sendable {
    func accessToken(forcingRefresh: Bool) async throws -> String
}

/// A recorder that writes nothing. The honest default before a store is wired: a thumbnail still
/// renders, it is just not remembered across a relaunch.
public struct DiscardingThumbnailMetadataRecorder: ThumbnailMetadataRecording {
    public init() {}
    public func recordThumbnailMetadata(
        domainId: String,
        fileId: String,
        thumbnailLink: String?,
        thumbnailVersion: String?,
        hasThumbnail: Bool
    ) throws {}
}
