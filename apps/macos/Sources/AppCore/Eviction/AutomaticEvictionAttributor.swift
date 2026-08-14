import Foundation
import SyncStore

/// Clause 14 — attributing a shrink in the materialized set to macOS, **by exclusion**.
///
/// The system evicts "automatically and without involving your file provider extension when there
/// is an urgent need for disk space" (WWDC21 10182), so there is no callback and no signal that
/// says *macOS did this*. What there is: a materialized set that got smaller. Every other reason
/// it could have got smaller passes through us and is on record —
///
/// - this feature's own runs (`eviction_runs` + `eviction_blockers`),
/// - SCR-0005's applied remote deletes and trashes,
/// - SCR-0007's local deletes,
/// - SCR-0019's unpins.
///
/// — so the residual is the system's. **The order matters and the direction of the error matters
/// more:** an attributor built before there were runs to subtract would define "system eviction"
/// as "a shrink I cannot explain", which attributes a remote delete to macOS and tells the user
/// their Mac was low on space when someone else deleted a file in Drive.
///
/// It produces `AutomaticEvictionReport` — SCR-0018's type — and nothing else. **No error record,
/// no cause row, no decoration.** Automatic eviction is `localDiskPressure(.automaticEviction)`,
/// whose `isFault` is false, and `DESIGN.md` is explicit that presenting a system working as
/// designed as an error generates support load. SCR-0018 owns the surface; this owns the
/// detection.
public struct AutomaticEvictionAttributor {
    private let domainId: String
    private let store: StoreReading

    public init(domainId: String, store: StoreReading) {
        self.domainId = domainId
        self.store = store
    }

    /// The ledger of removals this app can account for, across the window between two snapshots.
    ///
    /// Read from the store rather than accumulated in memory, because the extension may have been
    /// torn down between the two snapshots and an in-memory ledger would then be empty — which
    /// would attribute our own eviction run to macOS.
    public func recordedOperations(from: Date, to: Date) throws -> [RecordedLocalOperation] {
        var operations: [RecordedLocalOperation] = []

        for report in try store.evictionRunPage(domainId: domainId, limit: 50) {
            let at = report.run.completedAt ?? report.run.startedAt
            guard at >= from, at <= to else { continue }
            // The run's own targets and everything under them. `itemsEvicted` is a count and
            // cannot name anything, so the scope is what the run acted on.
            let scope = try store.descendantFileIds(
                domainId: domainId,
                roots: report.run.targets,
                limit: 50_000
            )
            for fileId in scope {
                operations.append(RecordedLocalOperation(kind: .evictItem, fileID: fileId, at: at))
            }
            for root in report.run.clearedPinRoots {
                operations.append(RecordedLocalOperation(kind: .unpin, fileID: root, at: at))
            }
        }

        // SCR-0005's applied removals. A remote delete, trash or move-out shrinks the materialized
        // set exactly as an eviction does, and calling it macOS's doing is the defect this whole
        // subtraction exists to prevent.
        //
        // **Read from the recent end of the journal, not from generation zero.** The journal is
        // ordered ascending and a long-lived domain's early generations are years of history the
        // window cannot contain; a page from zero would return a thousand irrelevant entries and
        // miss every delete that mattered — which fails in the one direction that matters, by
        // blaming macOS for a file someone deleted in Drive. The floor is derived from the
        // domain's current anchor generation, and the walk is bounded.
        let currentGeneration = (try store.syncStatus(domainId: domainId))?.anchorGeneration ?? 0
        var generation = max(0, currentGeneration - Self.recentGenerationWindow)
        for _ in 0..<Self.maximumJournalPages {
            let page = try store.changeJournalPage(
                domainId: domainId,
                afterGeneration: generation,
                limit: Self.journalPageSize
            )
            if page.isEmpty { break }
            for entry in page
            where entry.kind == .delete && entry.recordedAt >= from && entry.recordedAt <= to {
                operations.append(
                    RecordedLocalOperation(
                        kind: .remoteRemoval,
                        fileID: entry.fileId,
                        at: entry.recordedAt
                    )
                )
            }
            guard let last = page.last?.generation, page.count == Self.journalPageSize else { break }
            generation = last
        }

        return operations
    }

    /// How far back from the current anchor generation the removal walk starts.
    ///
    /// Generous rather than tight: a generation is a committed delta batch, and the cost of
    /// starting too far back is a few extra rows read where the cost of starting too late is a
    /// remote delete presented to the user as macOS reclaiming space on their Mac.
    static let recentGenerationWindow: Int64 = 5_000
    static let journalPageSize = 1_000
    static let maximumJournalPages = 10

    /// The whole of clause 14 in one call: subtract, then report only what is left.
    ///
    /// Returns nil when there is no residual — no shrink, or a shrink fully accounted for. Silence
    /// is the right output there: publishing a bytes-reclaimed figure the snapshots cannot support
    /// reads as the app having deleted the user's files itself.
    public func attribute(
        before: MaterializedSnapshot,
        after: MaterializedSnapshot,
        additionalOperations: [RecordedLocalOperation] = []
    ) throws -> AutomaticEvictionReport? {
        let recorded =
            try recordedOperations(from: before.takenAt, to: after.takenAt)
            + additionalOperations
        return EvictionReporter.report(
            before: before,
            after: after,
            localOperations: recorded
        )
    }

    /// A shrink that is neither attributable nor presentable — clause 14's last sentence.
    ///
    /// Distinguishing it matters: `attribute` returning nil on an *empty* residual is the normal
    /// case, and returning nil because the reporter refused to explain something is a diagnostics
    /// entry. Both look the same from a `nil`.
    public func unattributableNote(
        before: MaterializedSnapshot,
        after: MaterializedSnapshot,
        report: AutomaticEvictionReport?
    ) -> String? {
        guard report == nil else { return nil }
        let shrank = before.items.count > after.items.count
        guard shrank else { return nil }
        return
            "materialized set shrank by \(before.items.count - after.items.count) items with "
            + "every removal accounted for"
    }
}
