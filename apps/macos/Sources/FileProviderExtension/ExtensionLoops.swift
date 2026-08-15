import AppCore
import Foundation

/// SCR-0020 R4 — the two loops the extension owns, because they must keep running with the host
/// app quit.
///
/// `App.swift` has carried the rule since SCR-0008 — *"Quitting does not stop sync. The extension
/// is the engine"* — and until now nothing in either process ran either loop. `DeltaLoop` was
/// constructed at zero sites and the command queue was drained by nobody.
///
/// The two are separate tasks rather than one interleaved tick: `DeltaLoop.run()` owns its own
/// cadence, read from `sync_settings` on every pass so a changed poll interval applies without
/// restarting the extension (SCR-0005 clause 22), and a drain pass that waited on a delta tick
/// would make "how soon does Free Up Space start" depend on how long a Drive page took.
final class ExtensionLoops: @unchecked Sendable {
    /// How often the command queue is swept. Commands are records of intent, not RPC — the host
    /// may have enqueued one while this process was not running — so the floor is set by how long
    /// a user should wait for a menu-bar action, not by how fresh the queue needs to be.
    static let drainInterval: Duration = .seconds(5)

    /// How long to wait before asking Drive for the export matrix again. Minutes rather than
    /// seconds: the matrix changes on Google's release cadence, and the only reason to retry at
    /// all is a first attempt that met a transient failure.
    static let exportRetryInterval: Duration = .seconds(60)

    private let deltaLoop: DeltaLoop
    private let commandDrain: CommandDrain
    private let exportFormats: ExportFormatRefresh
    private let lock = NSLock()
    private var tasks: [Task<Void, Never>] = []

    init(
        deltaLoop: DeltaLoop,
        commandDrain: CommandDrain,
        exportFormats: ExportFormatRefresh
    ) {
        self.deltaLoop = deltaLoop
        self.commandDrain = commandDrain
        self.exportFormats = exportFormats
    }

    /// Called last in `init(domain:)`, and only there. Starting a task does not block the
    /// initialiser the system is waiting on.
    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard tasks.isEmpty else { return }
        tasks = [
            Task { [deltaLoop] in await deltaLoop.run() },
            // SCR-0011 clause 16 — one `about.get` per account per session, retried until it
            // lands. `refreshIfNeeded` is a no-op once it has succeeded, so this loop costs one
            // call in the ordinary case; it retries because the method deliberately does not latch
            // a failure, and an account whose first attempt met a rate limit would otherwise show
            // no Export Copy for the rest of the session.
            //
            // Until this ran, the catalogue was always empty, every Workspace item enumerated as
            // unexportable, and the action could not appear at all.
            Task { [exportFormats] in
                while !Task.isCancelled {
                    do {
                        try await exportFormats.refreshIfNeeded()
                        return
                    } catch {
                        try? await Task.sleep(for: Self.exportRetryInterval)
                    }
                }
            },
            Task { [commandDrain] in
                while !Task.isCancelled {
                    await commandDrain.drainOnce()
                    // Cancellation during the sleep is the ordinary way this loop ends, so it is
                    // not an error to report.
                    try? await Task.sleep(for: Self.drainInterval)
                }
            },
        ]
    }

    /// `invalidate()` is called "just before terminating your extension process", which is the
    /// only notice these loops get. Cancelling is not about tidiness: a drain pass that ran while
    /// the process was being torn down would be a write racing the host's own purge.
    func cancel() {
        lock.lock()
        let running = tasks
        tasks = []
        lock.unlock()
        for task in running { task.cancel() }
    }
}
