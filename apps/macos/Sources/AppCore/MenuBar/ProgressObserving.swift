import Foundation

/// Where the retained `globalProgress` objects come from (clause 5).
///
/// `globalProgress(for:)` accepts only `.uploading` and `.downloading`, updates on the main queue,
/// and — verbatim — *"is to be retained by the caller and to be observed through KVO"*
/// (`NSFileProviderManager.h` 282–287). Failing to retain it is the documented cause of a menu bar
/// readout that never moves, which looks exactly like a sync failure.
public protocol GlobalProgressProviding: AnyObject {
    /// One progress object per (domain, kind). The provider is called once per handle at
    /// construction; the observer owns every object it is given from then on.
    func globalProgress(for kind: GlobalProgressKind, domainID: String) throws -> Progress
}

/// Retains one `Progress` per (domain, kind) for the process lifetime and observes each via KVO on
/// the main queue.
///
/// The handles are **stored, non-optional-after-init properties**, which is the assertable half of
/// clause 5: AC3 drops every external reference to the injected objects, forces a collection point,
/// and proves this type is what keeps them alive. Framework KVO delivery itself is out of a unit
/// test's reach and is AC14's device check.
public final class GlobalProgressObserver: @unchecked Sendable {
    /// One retained handle. `progress` is a `let` — the object is owned here, for good.
    private final class Handle {
        let id: String
        let domainID: String
        let kind: GlobalProgressKind
        let progress: Progress
        var observations: [NSKeyValueObservation] = []

        init(domainID: String, kind: GlobalProgressKind, progress: Progress) {
            self.id = "\(domainID)#\(kind.rawValue)"
            self.domainID = domainID
            self.kind = kind
            self.progress = progress
        }
    }

    private let handles: [Handle]
    private let lock = NSLock()
    private var changeHandler: (@Sendable () -> Void)?

    /// Builds one handle per domain per kind. A provider that throws for one (domain, kind) leaves
    /// that handle out rather than failing construction: a single unavailable domain must not cost
    /// the whole readout.
    public init(domainIDs: [String], provider: GlobalProgressProviding) {
        var built: [Handle] = []
        for domainID in domainIDs {
            for kind in GlobalProgressKind.allCases {
                guard let progress = try? provider.globalProgress(for: kind, domainID: domainID)
                else { continue }
                built.append(Handle(domainID: domainID, kind: kind, progress: progress))
            }
        }
        self.handles = built
        for handle in built { observe(handle) }
    }

    deinit {
        for handle in handles { handle.observations.forEach { $0.invalidate() } }
    }

    /// Called whenever any retained progress reports a change. Throughput is KVO-driven and is
    /// never polled (clause 12, A6).
    public func onChange(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        changeHandler = handler
        lock.unlock()
    }

    /// The current sample across every retained handle.
    public func readouts(at now: Date) -> [ProgressReadout] {
        handles.map { handle in
            let progress = handle.progress
            return ProgressReadout(
                id: handle.id,
                domainID: handle.domainID,
                kind: handle.kind,
                isFinished: progress.isFinished,
                totalUnitCount: progress.totalUnitCount,
                completedUnitCount: progress.completedUnitCount,
                fileTotalCount: Int64(progress.fileTotalCount ?? 0),
                fileCompletedCount: Int64(progress.fileCompletedCount ?? 0),
                sampledAt: now
            )
        }
    }

    /// The readouts belonging to one domain, for clause 4's per-domain derivation.
    public func readouts(forDomain domainID: String, at now: Date) -> [ProgressReadout] {
        readouts(at: now).filter { $0.domainID == domainID }
    }

    private func observe(_ handle: Handle) {
        let notify: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let handler = self.changeHandler
            self.lock.unlock()
            handler?()
        }
        // Only the key paths `NSProgress` actually exposes to KVO by name. `fileCompletedCount` and
        // `fileTotalCount` are `Optional<Int>` bridges with no ObjC name Swift can resolve, and
        // observing them traps at runtime with "Could not extract a String from KeyPath" — measured,
        // not theoretical. The item counts are read on each sample instead, which the byte-count
        // wakes already schedule.
        handle.observations = [
            handle.progress.observe(\.completedUnitCount, options: [.new]) { _, _ in notify() },
            handle.progress.observe(\.totalUnitCount, options: [.new]) { _, _ in notify() },
            handle.progress.observe(\.fractionCompleted, options: [.new]) { _, _ in notify() },
        ]
    }
}
