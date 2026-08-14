import Foundation

/// Proof that the user's local bytes are durable in Drive — and the only thing that can be
/// exchanged for "return the server item".
///
/// **Why this is a type rather than a rule.** `NSFileProviderReplicatedExtension.h` on `modifyItem`:
/// the file at `url` "is owned by the system and is unlinked after the completion handler is
/// called", and returning the server's `contentVersion` is what makes the system "subsequently call
/// fetchContents to retrieve the new contents and replace them on disk". So *returning the server
/// item is the act that discards the user's bytes*. Clause 8's ordering — copy committed first — is
/// the whole feature, and R2 records inverting it as the data-loss bug.
///
/// A code-review rule would be enforced by whoever reads the diff. This is enforced by the
/// compiler: `ConflictOutcome.conflictResolved` carries a receipt, the only mint is
/// `confirmed(driveFile:parentFileId:)`, and that mint refuses anything that is not a decoded Drive
/// response naming a real file. There is no spelling of "return the server item" that does not
/// first have one of these in hand. Same move `DomainRemovalMode` made in SCR-0004.
public struct ConflictCopyReceipt: Sendable, Equatable {
    /// The conflict copy's own Drive `fileId` — issued by Drive, not by us.
    public let fileId: String
    /// The name Drive committed, which may differ from the name we asked for.
    public let committedName: String
    /// The parent Drive folder the copy landed in.
    public let parentFileId: String
    /// What Drive acknowledged. Nil where Drive omitted `size` (it does for some responses); the
    /// receipt is still valid, because the receipt attests to *existence*, not to a byte count.
    public let acknowledgedBytes: Int64?

    /// Private, and the only initialiser. Widening it to `internal` would put the guarantee back
    /// in the hands of code review.
    private init(
        fileId: String,
        committedName: String,
        parentFileId: String,
        acknowledgedBytes: Int64?
    ) {
        self.fileId = fileId
        self.committedName = committedName
        self.parentFileId = parentFileId
        self.acknowledgedBytes = acknowledgedBytes
    }

    /// The one mint: a `DriveFile` decoded from a `files.create` response body.
    ///
    /// `DriveFile` is `Decodable` and this repo constructs one in exactly two situations — from a
    /// Drive response, or in a test fixture. That is deliberate: a fixture *should* be able to mint
    /// a receipt, because the ordering test needs to drive both arms. What it cannot do is mint one
    /// from nothing: an empty id or an empty name returns nil, so a stubbed upload that "succeeded"
    /// without producing a file cannot buy the success arm.
    public static func confirmed(
        driveFile: DriveFile,
        parentFileId: String
    ) -> ConflictCopyReceipt? {
        guard !driveFile.id.isEmpty, !driveFile.name.isEmpty, !parentFileId.isEmpty else {
            return nil
        }
        return ConflictCopyReceipt(
            fileId: driveFile.id,
            committedName: driveFile.name,
            parentFileId: parentFileId,
            acknowledgedBytes: driveFile.size
        )
    }
}
