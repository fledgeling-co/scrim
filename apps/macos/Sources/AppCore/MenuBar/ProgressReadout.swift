import Foundation

/// One sample of one retained `globalProgress` object (spec clauses 5, 6).
///
/// The host never renders a `Progress` directly. It snapshots the six fields the readout needs and
/// hands a value type onward, so every derivation and every test runs with no framework object at
/// all (clause 26). `GlobalProgressObserver` is the only type in this feature that touches
/// `Progress`.
///
/// **Idle is `isFinished`, never a zero total.** Verbatim from `NSFileProviderManager.h` (shipping
/// SDK, read 2026-08-15): *"`totalUnitCount` will only be reset when there are no operations
/// left."* and *"By default, when no matching kind operations are active, the progress has its
/// values set to **1** and its state set to **finished**."* A test of `totalUnitCount == 0`
/// therefore never fires on a real manager, and treating any non-zero total as in-flight renders
/// "1 B" and "0 B/s" forever — the readout clause 6 exists to forbid.
public struct ProgressReadout: Equatable, Sendable, Identifiable {
    /// Stable across samples: one per (domain, kind). The sampler pairs samples by it, so a
    /// progress that finishes between two samples is dropped from the rate rather than reported as
    /// a negative delta.
    public let id: String
    public let domainID: String
    public let kind: GlobalProgressKind
    /// The framework's own idle signal.
    public let isFinished: Bool
    public let totalUnitCount: Int64
    public let completedUnitCount: Int64
    /// The item axis. `completedUnitCount` is the *byte* axis on a file-operation `Progress`; items
    /// remaining come from these two and never from the byte pair (`NSFileProviderManager.h`
    /// 271–273).
    public let fileTotalCount: Int64
    public let fileCompletedCount: Int64
    public let sampledAt: Date

    public init(
        id: String,
        domainID: String,
        kind: GlobalProgressKind,
        isFinished: Bool,
        totalUnitCount: Int64,
        completedUnitCount: Int64,
        fileTotalCount: Int64,
        fileCompletedCount: Int64,
        sampledAt: Date
    ) {
        self.id = id
        self.domainID = domainID
        self.kind = kind
        self.isFinished = isFinished
        self.totalUnitCount = totalUnitCount
        self.completedUnitCount = completedUnitCount
        self.fileTotalCount = fileTotalCount
        self.fileCompletedCount = fileCompletedCount
        self.sampledAt = sampledAt
    }

    /// Clause 6. A readout knows nothing about zero totals.
    public var isIdle: Bool { isFinished }

    public var bytesRemaining: Int64 { max(0, totalUnitCount - completedUnitCount) }
    public var itemsRemaining: Int64 { max(0, fileTotalCount - fileCompletedCount) }
}

/// The only two kinds `globalProgress(for:)` accepts (`NSFileProviderManager.h` 282–287).
///
/// Named `GlobalProgressKind` rather than `ProgressKind` because Foundation already exports the
/// latter (`Progress.kind`), and the collision is invisible inside this module but ambiguous in any
/// test target that imports both.
public enum GlobalProgressKind: String, CaseIterable, Sendable, Equatable {
    case uploading
    case downloading
}
