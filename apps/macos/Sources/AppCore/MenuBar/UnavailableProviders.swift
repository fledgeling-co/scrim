import Foundation

/// Placeholders for the three store reads SCR-0001 has not shipped yet (A3).
///
/// Each returns "nothing known" rather than a zero, so the UI omits the figure instead of asserting
/// one. Usage is **omitted, never zeroed** — a fabricated zero is a claim about the user's Drive
/// that we did not read.
///
/// | Waiting on | Clause |
/// |---|---|
/// | `drive_quota` cache (`limit`, `usage`, `usageInDrive`, `usageInDriveTrash`, `fetchedAt`) | 18, 19, 20 |
/// | pending-set summary (`pendingCount`, `pendingTruncated`, `pendingObservedAt`) | 8 |
/// | aggregate materialized bytes, split pinned vs cached | 18 |
///
/// Summing `pinOccupancy` does **not** substitute for the last one: `pin_membership` is keyed
/// `(pin_root_id, file_id)`, so an item under two pin roots would be counted twice.
public struct UnavailableDriveQuota: DriveQuotaProviding {
    public init() {}
    public func quota(domainID: String) throws -> DriveQuotaSnapshot? { nil }
}

public struct UnavailableLocalMaterializedBytes: LocalMaterializedBytesProviding {
    public init() {}
    public func materializedBytes(domainID: String) throws -> LocalMaterializedBytes {
        LocalMaterializedBytes(keptOfflineBytes: 0, cachedBytes: 0)
    }
}

public struct UnavailablePendingSummary: PendingSummaryReading {
    public init() {}
    public func pendingSummary(domainID: String) throws -> PendingSummary? { nil }
}
