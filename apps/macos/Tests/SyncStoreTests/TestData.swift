import Foundation

@testable import SyncStore

/// Row builders shared across the suite. Values are deliberately boring except where a criterion
/// depends on them.
enum TestData {
    static let domain = "domain-a"
    static let otherDomain = "domain-b"
    static let account = "account-a"

    static func item(
        fileId: String,
        domainId: String = domain,
        parentId: String? = "root",
        name: String? = nil,
        mimeType: String = "application/octet-stream",
        isWorkspaceDoc: Bool = false,
        md5Checksum: String? = "d41d8cd98f00b204e9800998ecf8427e",
        sha256Checksum: String? = nil,
        isMaterialized: Bool = false,
        localBytes: Int64 = 0,
        contentVersion: String = "cv-1"
    ) -> Item {
        Item(
            fileId: fileId,
            domainId: domainId,
            parentId: parentId,
            name: name ?? "\(fileId).bin",
            mimeType: mimeType,
            remoteModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            remoteSize: 1_024,
            driveVersion: 7,
            contentVersion: contentVersion,
            isWorkspaceDoc: isWorkspaceDoc,
            md5Checksum: md5Checksum,
            sha256Checksum: sha256Checksum,
            isMaterialized: isMaterialized,
            localBytes: localBytes
        )
    }

    /// A Workspace-native document: no `md5Checksum`, no `sha256Checksum`, no `headRevisionId`
    /// (Drive v3 `files` reference via `claude-local.md` §2.4). R6, AC12.
    static func workspaceDoc(fileId: String, domainId: String = domain) -> Item {
        item(
            fileId: fileId,
            domainId: domainId,
            name: "\(fileId)",
            mimeType: "application/vnd.google-apps.document",
            isWorkspaceDoc: true,
            md5Checksum: nil,
            sha256Checksum: nil
        )
    }

    static func transfer(
        fileId: String,
        domainId: String = domain,
        direction: TransferDirection = .download,
        requestedVersion: String = "cv-1",
        state: TransferState = .pending
    ) -> Transfer {
        Transfer(
            domainId: domainId,
            fileId: fileId,
            direction: direction,
            requestedVersion: requestedVersion,
            totalBytes: 1_048_576,
            state: state
        )
    }
}
