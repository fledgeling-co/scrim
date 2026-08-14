import Foundation
import SyncStore

/// Clauses 1, 2, 3 and 13 as **one table**, with no network, no framework type and no file access.
///
/// Every input is a value the caller already has, so the verdict is a pure function and every row
/// is a unit test. The two ways to be wrong here are opposite and both expensive: a missed conflict
/// overwrites bytes that may exist nowhere else (R2), and a false one turns every atomic save from
/// TextEdit or Office into a duplicate of the user's file (R3). They are wrong *rows*, not wrong
/// call sites, which is why this is a table.
public enum ConflictDecision {
    /// What the caller does next.
    public enum Verdict: Equatable, Sendable {
        /// Clause 1's match. The normal SCR-0007 upload proceeds, untouched.
        case proceedNormally
        /// Clause 2 — the remote identity moved but the bytes did not. Nothing is uploaded and no
        /// record is opened; the operation completes as a metadata-only reconciliation.
        case metadataOnlyReconciliation
        /// Clause 3 — preserve the local bytes as a new Drive file, return the server's item.
        case conflict(ConflictCause)
        /// Clause 13 — a Workspace-native item never enters content-conflict detection at all.
        /// Reached **before** any checksum is read, which is what AC8 asserts.
        case workspaceNativeExcluded
    }

    /// Everything the verdict depends on. All of it hex or plain text, so a test row is legible.
    public struct Inputs: Equatable, Sendable {
        /// The content component of the `baseVersion` the system supplied, hex-encoded. Nil when
        /// the system supplied none at all — treated exactly like `beforeFirstSyncComponent`.
        public let baseContentComponentHex: String?
        /// The item's current Drive content identity, hex-encoded, from **SCR-0005's** canonical
        /// derivation (`ItemMapping.contentVersion`). Never re-derived here: B1's whole point is
        /// that two orders emit different bytes for the same file, so a base minted by the
        /// enumerator and a version computed by a second formula stop being comparable.
        public let remoteContentVersionHex: String
        /// The clone's MD5, streamed (`LocalChecksum`). Nil where it could not be computed.
        public let localChecksum: String?
        /// Drive's `md5Checksum` for the current remote file. Nil where Drive supplies none.
        public let remoteChecksum: String?
        public let mimeType: String
        /// Clause 4 — a remote change observed while our own upload is still in flight. Only
        /// changes which cause is recorded; it never turns a non-conflict into one.
        public let hasUploadInFlight: Bool

        public init(
            baseContentComponentHex: String?,
            remoteContentVersionHex: String,
            localChecksum: String? = nil,
            remoteChecksum: String? = nil,
            mimeType: String = DriveMimeType.binary,
            hasUploadInFlight: Bool = false
        ) {
            self.baseContentComponentHex = baseContentComponentHex
            self.remoteContentVersionHex = remoteContentVersionHex
            self.localChecksum = localChecksum
            self.remoteChecksum = remoteChecksum
            self.mimeType = mimeType
            self.hasUploadInFlight = hasUploadInFlight
        }
    }

    /// The system's "no version the extension ever assigned" marker, hex-encoded once.
    ///
    /// `NSFileProviderItemVersion.beforeFirstSyncComponent` (macOS 12+, so available at this
    /// package's 14.0 target without a guard). The header: it represents "that specific version
    /// that was communicated by the system to the extension but does not have a corresponding
    /// version assigned by the extension" — it arrives after a `createItemBasedOnTemplate` whose
    /// returned item did not match the template. **Byte-compared against a computed
    /// `contentVersion` it always mismatches**, so a clause 1 that only compared bytes would
    /// declare a conflict on a file that never diverged. It is a row, not a branch at a call site.
    public static let beforeFirstSyncHex: String = {
        #if canImport(FileProvider)
            return ItemMapping.hex(NSFileProviderItemVersionBridge.beforeFirstSyncComponent)
        #else
            return ""
        #endif
    }()

    /// Whether the clone has to be hashed at all.
    ///
    /// Clause 2a's reason for existing: clause 2 sits on the hot path of every save of an item
    /// whose remote identity moved, and an unconditional full read of a multi-gigabyte clone is a
    /// foreseeable stall. A Workspace-native item and a clean version match both answer "no", and
    /// those are the common cases.
    public static func needsChecksumComparison(_ inputs: Inputs) -> Bool {
        if isWorkspaceNative(inputs.mimeType) { return false }
        return !versionsMatch(inputs)
    }

    public static func decide(_ inputs: Inputs) -> Verdict {
        // Clause 13 first, and unconditionally. Their local representation is SCR-0011's
        // web-shortcut stub; they carry no `md5Checksum`, no `headRevisionId` and no content to
        // diverge, so there is nothing for this table to read and nothing to preserve.
        if isWorkspaceNative(inputs.mimeType) { return .workspaceNativeExcluded }

        // Clause 1 — the version the system handed us still matches Drive. This is the only arm
        // that reaches the normal upload path.
        if versionsMatch(inputs) { return .proceedNormally }

        // The remote identity moved — or was never comparable. Clause 2 decides which.
        if checksumsAgree(local: inputs.localChecksum, remote: inputs.remoteChecksum) {
            return .metadataOnlyReconciliation
        }
        return .conflict(inputs.hasUploadInFlight ? .uploadRace : .contentDivergence)
    }

    public static func isWorkspaceNative(_ mimeType: String) -> Bool {
        mimeType.hasPrefix(DriveMimeType.workspacePrefix)
            && mimeType != DriveMimeType.folder
            && mimeType != DriveMimeType.shortcut
    }

    /// A base carrying the before-first-sync marker — or no base at all — never "matches": there is
    /// no version to match against, and claiming one would be the missed-conflict arm.
    static func versionsMatch(_ inputs: Inputs) -> Bool {
        guard let base = inputs.baseContentComponentHex, !base.isEmpty else { return false }
        if !beforeFirstSyncHex.isEmpty, base == beforeFirstSyncHex { return false }
        return base == inputs.remoteContentVersionHex
    }

    /// **Two absent checksums do not agree.**
    ///
    /// This is the single line that decides whether R3's guard is a guard. Optional equality would
    /// make `nil == nil` true, every row of a fixture that supplies no checksums would report
    /// "identical", and clause 2 would suppress every conflict it was meant to detect — silently,
    /// and only for the class of files Drive omits a checksum for. Absence is "cannot decide", and
    /// cannot-decide takes the conservative arm: one extra file, rather than an overwrite.
    static func checksumsAgree(local: String?, remote: String?) -> Bool {
        guard let local, let remote, !local.isEmpty, !remote.isEmpty else { return false }
        return local.caseInsensitiveCompare(remote) == .orderedSame
    }
}

#if canImport(FileProvider)
    import FileProvider

    /// The one place the framework's marker is read, so `ConflictDecision` itself stays free of
    /// FileProvider and every other file in this folder can be too.
    enum NSFileProviderItemVersionBridge {
        static var beforeFirstSyncComponent: Data { NSFileProviderItemVersion.beforeFirstSyncComponent }
    }
#endif
