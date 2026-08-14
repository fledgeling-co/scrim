import Foundation

/// The Drive quota cache, written by the **extension** and read here (clause 19).
///
/// `about.get` costs 5 quota units and is charged once per domain, so it is cached with a stamp and
/// the panel renders the cached value with a visible staleness fallback rather than blocking
/// presentation on a network call. The host makes no Drive API call and holds no OAuth token.
///
/// `storageQuota` carries exactly four fields — `limit`, `usage`, `usageInDrive`, `usageInDriveTrash`,
/// all int64 bytes — with **no per-service breakdown**
/// ([Drive API v3 About](https://developers.google.com/workspace/drive/api/reference/rest/v3/about)).
public struct DriveQuotaSnapshot: Equatable, Sendable {
    /// `nil` for an unlimited pooled quota, which Drive reports by omitting `limit`.
    public let limitBytes: Int64?
    public let usageBytes: Int64
    public let usageInDriveBytes: Int64
    public let fetchedAt: Date

    public init(
        limitBytes: Int64?,
        usageBytes: Int64,
        usageInDriveBytes: Int64,
        fetchedAt: Date
    ) {
        self.limitBytes = limitBytes
        self.usageBytes = usageBytes
        self.usageInDriveBytes = usageInDriveBytes
        self.fetchedAt = fetchedAt
    }
}

public protocol DriveQuotaProviding: Sendable {
    /// `nil` means the cache is empty — first launch as much as a cold cache. Usage is then
    /// **omitted**, never zeroed.
    func quota(domainID: String) throws -> DriveQuotaSnapshot?
}

/// Local materialized bytes, split the way clause 18 requires: kept offline cannot be evicted,
/// cached may be reclaimed by macOS at any moment.
public struct LocalMaterializedBytes: Equatable, Sendable {
    public let keptOfflineBytes: Int64
    public let cachedBytes: Int64

    public init(keptOfflineBytes: Int64, cachedBytes: Int64) {
        self.keptOfflineBytes = keptOfflineBytes
        self.cachedBytes = cachedBytes
    }

    public var totalBytes: Int64 { keptOfflineBytes + cachedBytes }
}

/// Produced in the extension — `enumeratorForMaterializedItems()` is not the host's call to make,
/// because the host may be quit (clause 2) and SCR-0001 R4 forbids it writing sync state — and read
/// here from the shared store.
public protocol LocalMaterializedBytesProviding: Sendable {
    func materializedBytes(domainID: String) throws -> LocalMaterializedBytes
}

/// The Drive breakdown, and the only two entries it may ever have (clause 18, AC9, decision B1).
///
/// `menubar-storage.html` draws `Drive · Gmail · Photos`. `about.get` cannot supply that split, so
/// the Gmail/Photos row is **deleted, not implemented**: an invented per-service figure is a false
/// public claim of the kind `docs/MARKETING-FEATURES.md` is graded on. `usageInDriveTrash` stays
/// inside whichever side Drive assigned it to; there is no third "Trash" line.
public enum StorageBreakdownKind: String, CaseIterable, Sendable, Equatable {
    case drive
    case otherGoogleServices
}

public struct StorageBreakdownEntry: Equatable, Sendable, Identifiable {
    public let kind: StorageBreakdownKind
    public let bytes: Int64

    public var id: String { kind.rawValue }

    public init(kind: StorageBreakdownKind, bytes: Int64) {
        self.kind = kind
        self.bytes = bytes
    }
}

/// The storage panel's numbers (clause 18).
///
/// Drive quota and local disk are unrelated and users conflate them, so they are two typed fields
/// fed by **two separate providers** and are never combined into one bar. A quota provider that
/// throws costs the Drive figure and nothing else.
public struct StorageViewModel: Equatable, Sendable {
    public let driveUsedBytes: Int64?
    public let driveLimitBytes: Int64?
    public let driveBreakdown: [StorageBreakdownEntry]
    public let quotaFetchedAt: Date?
    public let isQuotaStale: Bool

    public let keptOfflineBytes: Int64
    public let cachedBytes: Int64
    public let localMaterializedBytes: Int64

    /// This panel carries no controls. `Free up space…` on the mock is SCR-0016's, and a Keep
    /// Offline control must never sit beside it: eviction is instant and recursive, filling is a
    /// tracked commitment, and presenting them as two buttons of equal weight is wrong about the
    /// product (`DESIGN.md`, clause 25).
    public static let controlTitles: [String] = []

    public static let defaultStaleAfter: TimeInterval = 24 * 60 * 60

    public init(
        driveUsedBytes: Int64?,
        driveLimitBytes: Int64?,
        driveBreakdown: [StorageBreakdownEntry],
        quotaFetchedAt: Date?,
        isQuotaStale: Bool,
        keptOfflineBytes: Int64,
        cachedBytes: Int64
    ) {
        self.driveUsedBytes = driveUsedBytes
        self.driveLimitBytes = driveLimitBytes
        self.driveBreakdown = driveBreakdown
        self.quotaFetchedAt = quotaFetchedAt
        self.isQuotaStale = isQuotaStale
        self.keptOfflineBytes = keptOfflineBytes
        self.cachedBytes = cachedBytes
        self.localMaterializedBytes = keptOfflineBytes + cachedBytes
    }

    public var driveFraction: Double? {
        guard let driveUsedBytes, let driveLimitBytes, driveLimitBytes > 0 else { return nil }
        return min(1, Double(driveUsedBytes) / Double(driveLimitBytes))
    }

    public static func make(
        domainID: String,
        quota: DriveQuotaProviding,
        local: LocalMaterializedBytesProviding,
        now: Date,
        staleAfter: TimeInterval = defaultStaleAfter
    ) -> StorageViewModel {
        let snapshot = try? quota.quota(domainID: domainID)
        let bytes = (try? local.materializedBytes(domainID: domainID))
            ?? LocalMaterializedBytes(keptOfflineBytes: 0, cachedBytes: 0)

        var breakdown: [StorageBreakdownEntry] = []
        if let snapshot {
            breakdown = [
                StorageBreakdownEntry(kind: .drive, bytes: snapshot.usageInDriveBytes),
                StorageBreakdownEntry(
                    kind: .otherGoogleServices,
                    bytes: max(0, snapshot.usageBytes - snapshot.usageInDriveBytes)
                ),
            ]
        }

        return StorageViewModel(
            driveUsedBytes: snapshot?.usageBytes,
            driveLimitBytes: snapshot?.limitBytes,
            driveBreakdown: breakdown,
            quotaFetchedAt: snapshot?.fetchedAt,
            isQuotaStale: snapshot.map { now.timeIntervalSince($0.fetchedAt) > staleAfter } ?? false,
            keptOfflineBytes: bytes.keptOfflineBytes,
            cachedBytes: bytes.cachedBytes
        )
    }
}
