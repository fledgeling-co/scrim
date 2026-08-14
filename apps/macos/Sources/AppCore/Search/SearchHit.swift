import Foundation
import UniformTypeIdentifiers

/// R9 — one Drive row as `NSFileProviderSearchResult` needs it, with no framework type in sight.
///
/// The protocol's nullability is the contract this type reproduces: `creationDate`,
/// `contentModificationDate`, `lastUsedDate` and `documentSize` are nullable and are **nil when
/// Drive omits them** rather than defaulted to a substituted value — a search result claiming a
/// creation date the file does not have is worse than one claiming none. `itemIdentifier`,
/// `filename` and `contentType` are non-null, which is why an unmappable MIME type falls back to
/// `.data` instead of dropping the row.
public struct SearchHit: Equatable, Sendable {
    /// SCR-0005 clause 3's identifier — `gdrive:<domainUUID>:<driveId-or-myDrive>:<fileId>`. A raw
    /// Drive `id` is not usable: `item(for:)` and `fetchContents` key the store by this form, and
    /// the header requires the identifier be usable on exactly those calls.
    public let identifier: DriveItemIdentifier
    public let filename: String
    public let creationDate: Date?
    public let contentModificationDate: Date?
    public let lastUsedDate: Date?
    public let contentType: UTType
    public let documentSize: Int64?

    public init(
        identifier: DriveItemIdentifier,
        filename: String,
        creationDate: Date?,
        contentModificationDate: Date?,
        lastUsedDate: Date?,
        contentType: UTType,
        documentSize: Int64?
    ) {
        self.identifier = identifier
        self.filename = filename
        self.creationDate = creationDate
        self.contentModificationDate = contentModificationDate
        self.lastUsedDate = lastUsedDate
        self.contentType = contentType
        self.documentSize = documentSize
    }

    /// Nil only when the row cannot produce a valid identifier — a `fileId` or `driveId` carrying
    /// the separator characters clause 3 forbids. Such a row is dropped rather than delivered
    /// under an identifier that would not round-trip.
    public static func make(from file: DriveFile, domainIdentifier: String) -> SearchHit? {
        guard
            let identifier = DriveItemIdentifier(
                domainIdentifier: domainIdentifier,
                driveId: file.driveId,
                fileId: file.id
            )
        else { return nil }
        return SearchHit(
            identifier: identifier,
            filename: file.name,
            creationDate: file.createdTime.flatMap(DriveTimestamp.parse),
            contentModificationDate: file.modifiedTime.flatMap(DriveTimestamp.parse),
            lastUsedDate: file.viewedByMeTime.flatMap(DriveTimestamp.parse),
            contentType: contentType(for: file.mimeType),
            documentSize: file.size
        )
    }

    /// Drive MIME type to `UTType`, with `.data` as the non-null escape.
    ///
    /// **`UTType(mimeType:)` does not return nil for a type the system does not know.** Measured on
    /// SDK 26.5: `application/vnd.google-apps.document` yields
    /// `dyn.ah62d4rv4gq80c6durvy0g2pyrf106p50r3wc635tr7x023mrqf2ha63sqv10g7prqz1hk` — a *dynamic*
    /// type synthesised from the string, which is declared nowhere, has no icon and no
    /// conformances. So a `?? .data` fallback never fires and every Workspace document reaches the
    /// system as an opaque `dyn.` identifier. The dynamic types are filtered explicitly instead.
    ///
    /// The alternative to an escape is a crash or a dropped row, and both are worse than a generic
    /// icon: the protocol declares `contentType` non-null.
    public static func contentType(for mimeType: String) -> UTType {
        if mimeType == DriveMimeType.folder { return .folder }
        guard let type = UTType(mimeType: mimeType), !type.isDynamic else { return .data }
        return type
    }
}
