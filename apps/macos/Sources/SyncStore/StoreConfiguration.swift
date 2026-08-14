import Foundation
import GRDB

/// Every SQLite tuning knob the store uses, in one place (spec R3 — "constants in one place,
/// not scattered at call sites").
///
/// Values are the ones the R1 spike measured on the reference machine; see
/// `docs/spikes/SCR-0001-wal-spike.md`. They are product-set, not platform guarantees —
/// `openai-gpt56.md` §1.13 returns INSUFFICIENT_EVIDENCE for any published File Provider limit.
public enum StoreTuning {
    /// `PRAGMA busy_timeout`. Non-zero so an overlapping writer waits rather than failing.
    public static let busyTimeoutSeconds: TimeInterval = 5.0

    /// `PRAGMA wal_autocheckpoint`, in pages. At the 4 KiB default page size this caps routine
    /// WAL growth near 4 MiB, well under the AC5 ceiling of 16 MiB.
    public static let walAutocheckpointPages: Int = 1_000

    /// No write committed through the store for this long fires a TRUNCATE checkpoint (R15).
    /// "Quiescence" is this interval, and nothing else.
    public static let quiescenceInterval: TimeInterval = 0.5

    /// A claimed transfer whose heartbeat is older than this returns to `pending` (R9).
    public static let leaseTimeout: TimeInterval = 60.0

    /// Retry budget for a caller-visible `SQLITE_BUSY`. Past this the error surfaces (AC4).
    public static let busyRetryLimit: Int = 3
    public static let busyRetryBaseDelay: TimeInterval = 0.05

    /// Default page size for every enumeration-facing read (R19). No API returns an unbounded set.
    public static let defaultPageSize: Int = 1_000
    /// Hard ceiling on any caller-supplied page size.
    public static let maximumPageSize: Int = 5_000

    /// Coalescing window for the cross-process change notification (R18).
    public static let notificationCoalescingInterval: TimeInterval = 0.25

    /// Darwin notification name. Darwin names are a global namespace, so this is bundle-prefixed.
    public static let changeNotificationName = "app.scrim.syncstore.changed"
}

public enum StoreConfiguration {
    /// The one place a connection is configured. `journal_mode=WAL`, `synchronous=NORMAL`,
    /// `foreign_keys=ON`, a non-zero `busy_timeout` and an explicit `wal_autocheckpoint` (R3).
    ///
    /// `BEGIN IMMEDIATE` for every write comes from GRDB 7, which performs all writes with
    /// immediate transactions by default (GRDB CHANGELOG, v7.0.0 breaking change). `Migrations`
    /// asserts this at open time rather than trusting the dependency's default to stay put.
    ///
    /// `synchronous=NORMAL` is a deliberate durability trade (R3): in WAL mode it survives process
    /// termination, which is what AC3 asserts, but a kernel panic or power loss may lose the most
    /// recent commits. Drive is the recovering authority for anything lost that way (SCR-0014).
    public static func makeConfiguration(label: String) -> Configuration {
        var config = Configuration()
        config.label = label
        config.journalMode = .wal
        config.busyMode = .timeout(StoreTuning.busyTimeoutSeconds)
        config.maximumReaderCount = 4
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "PRAGMA wal_autocheckpoint = \(StoreTuning.walAutocheckpointPages)")
        }
        return config
    }
}
