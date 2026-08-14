import AppCore
import Foundation
import SyncStore

/// A stand-in for SCR-0018's classification copy (clause 22).
///
/// It groups by cause, which is this feature's job, and takes the body from the store's own error
/// message. The titles are deliberately neutral and split only on `isFault`, because three of the
/// four failure classes are normal operation and must not be dressed as errors. **SCR-0018 replaces
/// this** with the four failure classes' real titles and actions; this exists so the section renders
/// something honest until then, and offers no action, because an action without the classification
/// behind it would be a guess.
public struct StoreMessageAttentionCopy: AttentionCopySupplying {
    public init() {}

    public func copy(for errorClass: ErrorClass, records: [ErrorRecord]) -> AttentionCopy {
        AttentionCopy(
            title: StringCatalog.string(
                errorClass.isFault ? "attention.group.fault" : "attention.group.normal"
            ),
            body: records.first?.message ?? "",
            actionTitle: nil
        )
    }
}
