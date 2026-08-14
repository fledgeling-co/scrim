import Foundation
import SyncStore

/// SCR-0012 R3's write-back, and SCR-0004 clause 16's purge, as adapters over the concrete stores.
///
/// Both live in `AppCore` for the reason `SyncStoreDomainPurge` does: wiring them in `AppMain`
/// would put them outside `swift build`, and nothing in this app is allowed to live only where
/// Xcode compiles it.
extension ExtensionStore: ThumbnailMetadataRecording {
    public func recordThumbnailMetadata(
        domainId: String,
        fileId: String,
        thumbnailLink: String?,
        thumbnailVersion: String?,
        hasThumbnail: Bool
    ) throws {
        try setThumbnailMetadata(
            domainId: domainId,
            fileId: fileId,
            thumbnailLink: thumbnailLink,
            thumbnailVersion: thumbnailVersion,
            hasThumbnail: hasThumbnail
        )
    }
}
