import Foundation
import SyncStore

/// Why a reread happened. Carried so a log or a test can tell the correctness path from a hint.
public enum RefreshTrigger: String, Sendable, Equatable {
    /// The unconditional poll. This is the correctness path (clause 12).
    case poll
    /// The store's change notification — a hint to reread early, never a correctness signal.
    case storeChange
    /// Popover presentation: a forced reread.
    case presentation
}

/// A repeating timer, behind a protocol so tests drive a fake clock rather than sleeping.
public protocol Ticking: AnyObject, Sendable {
    func schedule(every interval: TimeInterval, _ body: @escaping @Sendable () -> Void)
    func cancel()
}

/// The store's change observation, behind a protocol for the same reason.
public protocol StoreObserving: AnyObject, Sendable {
    func observe(_ handler: @escaping @Sendable () -> Void)
    func cancel()
}

/// Clause 12 / A6 — the refresh cadence, with the poll armed **unconditionally**.
///
/// The poll is not a fallback for an unavailable observer. `SyncStore.observeChanges` calls
/// `notifier.observe`, which is
/// `CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), …)` — the observer
/// **is** the Darwin channel, so "observer plus Darwin hint" is one lossy mechanism counted twice.
/// The store's own comment adds that delivery is on the main runloop and a blocked main thread
/// misses wakes entirely (measured: 200 writes, zero wakes). SCR-0001 R18 states that a missed
/// notification is expected and that no correctness decision may be made on a notification alone.
///
/// So: the ~30s status-derivation poll is the correctness path, every notification is a hint to
/// reread early, and popover presentation forces a reread. Throughput is **not** here — it stays
/// KVO on the retained progress and is never polled.
public final class RefreshCoordinator: @unchecked Sendable {
    public static let defaultPollInterval: TimeInterval = 30

    private let ticker: Ticking
    private let observer: StoreObserving?
    private let interval: TimeInterval
    private let onRefresh: @Sendable (RefreshTrigger) -> Void
    private let lock = NSLock()
    private var isRunning = false

    public init(
        ticker: Ticking,
        observer: StoreObserving?,
        interval: TimeInterval = defaultPollInterval,
        onRefresh: @escaping @Sendable (RefreshTrigger) -> Void
    ) {
        self.ticker = ticker
        self.observer = observer
        self.interval = interval
        self.onRefresh = onRefresh
    }

    deinit { stop() }

    public func start() {
        lock.lock()
        let alreadyRunning = isRunning
        isRunning = true
        lock.unlock()
        guard !alreadyRunning else { return }

        // Armed whether or not an observer exists — the only observer available is the lossy one
        // R18 warns about.
        ticker.schedule(every: interval) { [weak self] in
            self?.onRefresh(.poll)
        }
        observer?.observe { [weak self] in
            self?.onRefresh(.storeChange)
        }
    }

    /// Popover presentation (clause 12).
    public func refreshNow() {
        onRefresh(.presentation)
    }

    public func stop() {
        lock.lock()
        let wasRunning = isRunning
        isRunning = false
        lock.unlock()
        guard wasRunning else { return }
        ticker.cancel()
        observer?.cancel()
    }
}

/// The shipping ticker.
public final class DispatchTicker: Ticking, @unchecked Sendable {
    private let queue: DispatchQueue
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()

    public init(queue: DispatchQueue = DispatchQueue(label: "scrim.fledgeling.app.refresh")) {
        self.queue = queue
    }

    deinit { cancel() }

    public func schedule(every interval: TimeInterval, _ body: @escaping @Sendable () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler(handler: body)
        lock.lock()
        self.timer?.cancel()
        self.timer = timer
        lock.unlock()
        timer.resume()
    }

    public func cancel() {
        lock.lock()
        let timer = self.timer
        self.timer = nil
        lock.unlock()
        timer?.cancel()
    }
}

/// The shipping observer: the store's own change channel, which is the Darwin notify centre.
public final class SyncStoreObserver: StoreObserving, @unchecked Sendable {
    private let store: SyncStore
    private var observation: StoreChangeObservation?
    private let lock = NSLock()

    public init(store: SyncStore) {
        self.store = store
    }

    deinit { cancel() }

    public func observe(_ handler: @escaping @Sendable () -> Void) {
        let observation = store.observeChanges(handler)
        lock.lock()
        self.observation?.cancel()
        self.observation = observation
        lock.unlock()
    }

    public func cancel() {
        lock.lock()
        let observation = self.observation
        self.observation = nil
        lock.unlock()
        observation?.cancel()
    }
}
