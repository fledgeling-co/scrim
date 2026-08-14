import Foundation

/// A4, A5 and A6 in one place, as **run parameters rather than product promises**.
///
/// SCR-0015's measurement is what turns them into evidenced numbers; that spike named no arm and
/// produced no run, so these are starting points and say so. Nothing in the product's copy names
/// any of them, which is what makes them changeable without a spec edit.
public enum PinFillBounds {
    /// A4 — folder discoveries in flight per domain. SCR-0015 A4's stated starting point.
    ///
    /// Deliberately small: each one causes the system to enumerate a directory, and an enumeration
    /// is a `files.list` against a per-user quota shared with the delta loop and with search.
    public static let concurrentFolderDiscoveries = 2

    /// A4 — outstanding non-terminal download requests per domain. Ours.
    ///
    /// This sits **above** the system's own `NSExtensionFileProviderDownloadPipelineDepth`
    /// (SCR-0006 clause 13), which is left untouched. It exists to keep our store and the system's
    /// queue bounded at a 100,000-item pin root, not to tune throughput.
    public static let outstandingRequests = 64

    /// A5 — the reserve floor, **reusing SCR-0010 A3's block threshold**.
    ///
    /// One constant rather than two so a pre-flight that said a folder would fit and a run that
    /// stopped for space cannot disagree about the same number.
    public static var reserveFreeBytes: Int64 { PinPreflight.minimumFreeBytesAfterDownload }

    /// A6 — the pre-flight listing bound. Whichever comes first.
    ///
    /// 25 pages is roughly 2,500 quota units against a 325,000/min per-user ceiling, so the bound
    /// is about the user waiting in front of a modal rather than about quota.
    public static let preflightWallClockSeconds: TimeInterval = 5
    public static let preflightPageLimit = 25

    /// How many membership rows one fill pass reads. Bounded like every other store read
    /// (SCR-0001 R19); the pass refills from the next page as rows reach a terminal state.
    public static let membershipPageSize = 500
}
