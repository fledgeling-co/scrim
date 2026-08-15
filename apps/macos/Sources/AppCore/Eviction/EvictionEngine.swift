import Foundation
import SyncStore

/// Clauses 1–11 — the run engine, and the single owner of eviction for a domain.
///
/// **The run reports on work it cannot watch happen, and its two reported quantities come from
/// different places in different currencies.** That is the whole shape:
///
/// - the *reasons* come from the error the call throws, which names its offenders by URL and caps
///   the list at an implementation-defined number;
/// - the *counts* come from `enumeratorForMaterializedItems`, because `isDownloaded` and
///   `isDownloading` are ignored on a replicated extension (`NSFileProviderItem.h`) and the
///   eviction call itself reports nothing about what it removed.
///
/// So this is a **pass structure, not a call-and-check loop**: enumerate the materialized set,
/// issue eviction, re-enumerate, diff. `bytesFreed` is a diff of two enumerations (clause 8),
/// never a return value and never a free-disk delta. Building it the obvious way — one
/// `evictItem`, read its error, believe it — produces a plausible run record that is wrong in
/// three directions at once.
///
/// An actor because clause 2 requires at most one run per domain in flight and clause 10 puts two
/// entry points on it — the Finder action and the storage panel's command row. Overlapping
/// requests coalesce onto the in-flight run's handle rather than starting a second traversal.
/// - Composition: none - built by `ExtensionAssembly` and by `FileProviderExtension` for the
///   action that invokes it. Eviction runs when a person asks for it, so there is no loop for a
///   root to own.
public actor EvictionEngine {
    private let domainId: String
    private let domainIdentifier: String
    private let store: ExtensionStoring
    private let evictor: ItemEvicting
    private let observer: MaterializedSetObserving
    private let resolver: UserVisibleFileResolving
    /// Clause 11. Optional because a domain with no pin support still evicts; a target that *is*
    /// pinned with no clearer available would otherwise be a run whose every descendant is a
    /// `keptOffline` blocker, which the report states honestly rather than hiding.
    private let pins: PinClearing?
    private let bounds: EvictionBounds
    private let clock: StoreClock

    private var inFlight: (runId: String, scope: Set<String>, task: Task<EvictionRunReport, Error>)?

    public init(
        domainId: String,
        domainIdentifier: String,
        store: ExtensionStoring,
        evictor: ItemEvicting,
        observer: MaterializedSetObserving,
        resolver: UserVisibleFileResolving = UnresolvedUserVisibleFiles(),
        pins: PinClearing? = nil,
        bounds: EvictionBounds = .default,
        clock: StoreClock = EvictionWallClock()
    ) {
        self.domainId = domainId
        self.domainIdentifier = domainIdentifier
        self.store = store
        self.evictor = evictor
        self.observer = observer
        self.resolver = resolver
        self.pins = pins
        self.bounds = bounds
        self.clock = clock
    }

    /// The one caller-facing entry point (clause 10 — "no second implementation of eviction may
    /// exist in the host"), and it yields an `EvictionRunReport`. There is no `Bool` return and no
    /// `Result<Void, Error>` completion anywhere on this type: a run that freed 890 MB of 1.1 GB
    /// and named two blockers is neither a success nor a failure, and every shape that could
    /// express it as one has been kept off the surface (clause 3, AC5).
    @discardableResult
    public func freeUpSpace(
        targets: [String],
        trigger: EvictionTrigger
    ) async throws -> EvictionRunReport {
        // Resolved before the single-flight check and without suspending, so two callers cannot
        // interleave between deciding to coalesce and recording the run they coalesced onto.
        let resolved = try resolveScope(targets: targets)
        let scope = resolved.scope

        if let inFlight, !inFlight.scope.isDisjoint(with: scope) {
            // AC6 — the second request is handed the **same run**, not dropped and not restarted.
            return try await inFlight.task.value
        }
        if let inFlight {
            // Clause 2's other half: at most one run per domain, so a disjoint request waits
            // rather than running a second traversal beside the first. Its own failure is not
            // this caller's, so the wait is not allowed to throw here.
            _ = try? await inFlight.task.value
            self.inFlight = nil
        }

        let runId = UUID().uuidString
        let task = Task { [weak self] () -> EvictionRunReport in
            guard let self else { throw CancellationError() }
            return try await self.performRun(
                runId: runId,
                targets: targets,
                scope: scope,
                scopeTruncated: resolved.truncated,
                trigger: trigger
            )
        }
        inFlight = (runId, scope, task)
        defer {
            // Guarded on identity: a disjoint waiter may have resumed and claimed the slot before
            // this frame unwinds, and clearing it unconditionally would leave that run untracked
            // and a third request free to start a second traversal beside it.
            if inFlight?.runId == runId { inFlight = nil }
        }
        return try await task.value
    }

    /// The run identifier a caller can quote before the run finishes. Nil when nothing is running.
    public var inFlightRunId: String? { inFlight?.runId }

    // MARK: - The pass structure

    private func performRun(
        runId: String,
        targets: [String],
        scope: Set<String>,
        scopeTruncated: Bool,
        trigger: EvictionTrigger
    ) async throws -> EvictionRunReport {
        let startedAt = clock.now()

        // Clause 11, **first and to completion**. SCR-0019's `clearPin(root:)` is the ordered
        // clear → signal → `waitForStabilization`; issuing eviction alongside it instead would
        // race the system's own catch-up and make every descendant a `keptOffline` blocker.
        //
        // Unpinning ends a commitment and frees nothing. The eviction below is what frees disk.
        let clearedRoots = try await clearPins(among: targets)

        let tree = try treeIndex(scope: scope)
        var materialized = try await observer.observeMaterializedSet(scope: scope).fileIds
        let initial = materialized
        let bytesConsidered = try store.recordedLocalBytes(
            domainId: domainId,
            fileIds: Array(initial)
        )

        var excluded: Set<String> = []
        var blockers: [String: EvictionBlocker] = [:]
        var passCount = 0
        var itemsExamined = 0
        // Clause 7 — a scope the item cap cut short is a capped run before a single pass has run.
        // The passes below may still free everything they can see; what they cannot do is call
        // that completion.
        var termination = scopeTruncated
            ? EvictionTerminationReason.capped : EvictionTerminationReason.completed

        while true {
            if Task.isCancelled {
                termination = .cancelled
                break
            }
            if passCount >= bounds.maximumPasses {
                // Clause 7 — the bound was reached, so the run says so rather than reporting
                // completion over work it never got to.
                termination = .capped
                break
            }

            let candidates = candidateRoots(
                materialized: materialized,
                excluded: excluded,
                tree: tree
            )
            if candidates.isEmpty { break }
            if itemsExamined + candidates.count > bounds.maximumItemsExamined {
                // Same rule, reached from the other direction: passes that together would look at
                // more items than the bound allows.
                termination = .capped
                break
            }
            passCount += 1
            itemsExamined += candidates.count

            for fileId in candidates {
                do {
                    try await evictor.evictItem(itemIdentifier: try identifier(for: fileId))
                } catch {
                    let produced = try await mapBlockers(error, target: fileId, tree: tree)
                    for blocker in produced {
                        blockers[blocker.itemIdentifier] = blocker
                        // The offender **and its subtree** leave the next pass. Excluding only
                        // the offender would re-issue against its parent, which fails on the same
                        // child every pass until the cap.
                        excluded.formUnion(tree.subtree(of: blocker.itemIdentifier))
                    }
                }
            }

            let after = try await observer.observeMaterializedSet(scope: scope).fileIds
            let freedThisPass = materialized.subtracting(after)
            materialized = after
            // Clause 7 — a pass that evicts nothing further is the end of the run, whether or not
            // anything is left. Without this an engine blocked on its first child spins to the cap
            // and reports `.capped` over a tree it had already finished with.
            if freedThisPass.isEmpty { break }
        }

        let evicted = initial.subtracting(materialized)
        // Clause 8 — a diff of two enumerations, priced from our own recorded sizes. Never a free
        // disk delta, which moves for reasons that have nothing to do with this run.
        let bytesFreed = try store.recordedLocalBytes(domainId: domainId, fileIds: Array(evicted))

        let run = EvictionRun(
            runId: runId,
            domainId: domainId,
            targets: targets,
            trigger: trigger,
            bytesConsidered: bytesConsidered,
            bytesFreed: bytesFreed,
            itemsEvicted: evicted.count,
            itemsExamined: itemsExamined,
            passCount: passCount,
            terminationReason: termination,
            clearedPinRoots: clearedRoots,
            startedAt: startedAt,
            completedAt: clock.now()
        )
        let ordered = blockers.values.sorted {
            ($0.displayName, $0.itemIdentifier) < ($1.displayName, $1.itemIdentifier)
        }
        // Clause 3 and clause 20 in one write: the run record and the diagnostics record are the
        // same row, so a diagnostics log cannot disagree with the surface the user saw.
        try store.recordEvictionRun(run, blockers: ordered)
        // The store's own materialization cache is a cache of state macOS owns (SCR-0001 R5), and
        // this run has just moved it. Reconciling here keeps the storage panel's byte figures and
        // the next run's `bytesConsidered` from being computed off rows this run invalidated.
        for fileId in evicted {
            try? store.setLocalState(
                domainId: domainId,
                fileId: fileId,
                isMaterialized: false,
                localBytes: 0
            )
        }
        return EvictionRunReport(run: run, blockers: ordered)
    }

    // MARK: - Pieces

    /// Clause 11 — the pin roots among the targets, cleared before anything is evicted.
    private func clearPins(among targets: [String]) async throws -> [String] {
        guard let pins else { return [] }
        let roots = try store.pinRoots(domainId: domainId, fileIds: targets).sorted()
        for root in roots {
            try await pins.clearPin(root: root)
        }
        return roots
    }

    /// The targets plus every descendant our catalogue knows of, and whether clause 7's item cap
    /// cut the walk short.
    ///
    /// The truncation flag is not bookkeeping: a scope the cap trimmed means the run never saw
    /// part of the tree, and a run that reported `.completed` over a tree it did not finish
    /// enumerating would be stating a `bytesConsidered` it cannot support. One row over the cap is
    /// requested precisely so "exactly at the cap" and "larger than the cap" are distinguishable.
    private func resolveScope(targets: [String]) throws -> (scope: Set<String>, truncated: Bool) {
        let deduplicated = Array(Set(targets))
        guard !deduplicated.isEmpty else { return ([], false) }
        let walked = try store.descendantFileIds(
            domainId: domainId,
            roots: deduplicated,
            limit: bounds.maximumItemsExamined + 1
        )
        let truncated = walked.count > bounds.maximumItemsExamined
        let scope = Set(walked.prefix(bounds.maximumItemsExamined)).union(deduplicated)
        return (scope, truncated)
    }

    private func treeIndex(scope: Set<String>) throws -> TreeIndex {
        TreeIndex(
            parents: try store.parentIds(domainId: domainId, fileIds: Array(scope)),
            scope: scope
        )
    }

    /// The items to issue eviction against on this pass.
    ///
    /// **Not simply "everything materialized".** `evictItem` recurses, so issuing against a
    /// descendant of another candidate would ask the system twice for the same bytes. And an
    /// ancestor of an excluded offender is itself unusable: it would fail on that same child every
    /// pass. So a candidate is a materialized item, not excluded, whose subtree contains no
    /// excluded item, and which has no ancestor that is also a candidate.
    private func candidateRoots(
        materialized: Set<String>,
        excluded: Set<String>,
        tree: TreeIndex
    ) -> [String] {
        // "X's subtree holds an excluded item" is the same statement as "X is an excluded item or
        // an ancestor of one", and the second form costs one ancestor walk per offender rather
        // than one subtree walk per materialized item — which on a 50,000-item scope is the
        // difference between a pass and a stall.
        var blocked = excluded
        for offender in excluded {
            blocked.formUnion(tree.ancestors(of: offender))
        }
        let usable = materialized.subtracting(blocked)
        return usable
            .filter { !tree.ancestors(of: $0).contains(where: usable.contains) }
            .sorted()
    }

    private func identifier(for fileId: String) throws -> String {
        let driveId = try store.item(domainId: domainId, fileId: fileId)?.driveId
        guard
            let identifier = DriveItemIdentifier(
                domainIdentifier: domainIdentifier,
                driveId: driveId,
                fileId: fileId
            )
        else { throw EvictionEngineError.unrepresentableIdentifier(fileId) }
        return identifier.rawValue
    }

    private func mapBlockers(
        _ error: Error,
        target: String,
        tree: TreeIndex
    ) async throws -> [EvictionBlocker] {
        let targetName = try store.item(domainId: domainId, fileId: target)?.name ?? target
        // The URL → identifier translations are made here, ahead of the pure mapper, because the
        // resolver is async and the mapper is a total function over values. Doing it the other way
        // would put an `await` inside the one place the taxonomy is decided.
        var resolved: [URL: String] = [:]
        for child in EvictionErrorMapper.underlyingErrors(of: error as NSError) {
            guard let url = child.userInfo[NSURLErrorKey] as? URL else { continue }
            if let fileId = await resolver.fileId(forUserVisibleFileAt: url) {
                resolved[url] = fileId
            }
        }
        let names = try store.displayNames(
            domainId: domainId,
            fileIds: Array(Set(resolved.values))
        )
        return EvictionErrorMapper.blockers(
            from: error,
            target: target,
            targetDisplayName: targetName,
            naming: EvictionErrorMapper.Naming(
                fileId: { resolved[$0] },
                displayName: { names[$0] }
            )
        )
    }
}

public enum EvictionEngineError: Error, Equatable {
    /// A `fileId` that cannot be spelled as a File Provider identifier. Recorded rather than
    /// silently skipped: an item the engine cannot address is an item it cannot free.
    case unrepresentableIdentifier(String)
}

/// The parent/child shape of the scope, read once per run.
///
/// Held as a value rather than queried per pass because the tree does not move while a run is in
/// flight, and a per-pass ancestor walk against SQLite would put a query per item inside a loop
/// that already re-enumerates the materialized set.
struct TreeIndex {
    private let parents: [String: String]
    private let children: [String: [String]]
    private let scope: Set<String>

    init(parents: [String: String], scope: Set<String>) {
        self.parents = parents
        self.scope = scope
        var children: [String: [String]] = [:]
        for (child, parent) in parents where scope.contains(parent) {
            children[parent, default: []].append(child)
        }
        self.children = children
    }

    /// The item and everything beneath it, within the run's scope.
    func subtree(of fileId: String) -> Set<String> {
        var result: Set<String> = [fileId]
        var queue = [fileId]
        while let next = queue.popLast() {
            for child in children[next] ?? [] where result.insert(child).inserted {
                queue.append(child)
            }
        }
        return result
    }

    /// Bounded by the scope size, so a cyclic `parent_id` — which the store does not forbid —
    /// cannot spin here.
    func ancestors(of fileId: String) -> [String] {
        var result: [String] = []
        var seen: Set<String> = [fileId]
        var current = fileId
        while let parent = parents[current], seen.insert(parent).inserted {
            result.append(parent)
            current = parent
        }
        return result
    }
}
