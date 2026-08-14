import Foundation
import GRDB

/// Keeps the `-wal` file bounded (R15, AC5).
///
/// Two mechanisms, both required: `wal_autocheckpoint` caps routine growth, and a TRUNCATE
/// checkpoint on quiescence returns the file to near zero once writing stops. "Quiescence" is a
/// named, testable trigger — no write committed through the access layer for
/// `quiescenceInterval` — and nothing else.
///
/// The reported failure mode (`gemini.md` §1: a `-wal` reaching 7 GB) involves sustained load
/// over long periods, which a bounded test may not reproduce; `peakWALSize` is exposed so it can
/// become a telemetry field rather than only a test assertion.
final class WALMaintainer: @unchecked Sendable {
    private let pool: DatabasePool
    private let walURL: URL
    private let quiescenceInterval: TimeInterval
    private let queue = DispatchQueue(label: "app.scrim.syncstore.wal")
    private let lock = NSLock()
    private var pendingWorkItem: DispatchWorkItem?
    private var observedPeak: Int64 = 0
    private var cancelled = false

    init(pool: DatabasePool, walURL: URL, quiescenceInterval: TimeInterval) {
        self.pool = pool
        self.walURL = walURL
        self.quiescenceInterval = quiescenceInterval
    }

    var peakWALSize: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return observedPeak
    }

    func currentWALSize() -> Int64 {
        let size = (try? FileManager.default.attributesOfItem(atPath: walURL.path)[.size] as? Int64)
            .flatMap { $0 } ?? 0
        lock.lock()
        if size > observedPeak { observedPeak = size }
        lock.unlock()
        return size
    }

    /// Called after every committed write. Resets the quiescence timer, so the checkpoint fires
    /// only once writing has actually stopped.
    func didCommitWrite() {
        _ = currentWALSize()
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        pendingWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // A checkpoint can legitimately fail while another connection holds a read mark.
            // The next quiescence fires again, and wal_autocheckpoint remains the routine bound,
            // so a failure here is not an error the caller can act on.
            try? self.checkpoint(.truncate)
        }
        pendingWorkItem = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + quiescenceInterval, execute: item)
    }

    func checkpoint(_ mode: Database.CheckpointMode) throws {
        try pool.writeWithoutTransaction { db in
            _ = try db.checkpoint(mode)
        }
        _ = currentWALSize()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        lock.unlock()
    }
}
