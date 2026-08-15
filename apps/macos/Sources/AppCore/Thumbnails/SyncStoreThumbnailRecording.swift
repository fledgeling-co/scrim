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

/// SCR-0002 R22 — `ExtensionStore` already declares `latchAccountNeedsReauthorization`; this states
/// that it is the extension's permitted latch. Declared here for the same reason the thumbnail
/// conformance above is: a retroactive conformance has to live somewhere `AppCore` compiles, and
/// putting it beside the other one keeps the list of things the extension may do to the store in a
/// single file rather than scattered.
extension ExtensionStore: AccountReauthorizationLatching {}
