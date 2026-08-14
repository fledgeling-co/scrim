import CoreFoundation
import Foundation

/// Cancels an observation registered with `SyncStore.observeChanges`.
public final class StoreChangeObservation {
    private let onCancel: () -> Void
    private var cancelled = false

    init(onCancel: @escaping () -> Void) { self.onCancel = onCancel }

    deinit { cancel() }

    public func cancel() {
        guard !cancelled else { return }
        cancelled = true
        onCancel()
    }
}

/// Coalesced cross-process change notification (R18).
///
/// A Darwin notification carries no payload and is **lossy by design**: the kernel coalesces
/// repeats and a process that is not running when one is posted never sees it. That is why this
/// is documented as a hint. GRDB's `ValueObservation` does not see writes from another process
/// at all, so notification-plus-polling is the mechanism rather than a nicety, and no consumer
/// may make a correctness decision on a notification alone.
final class StoreChangeNotifier: @unchecked Sendable {
    private let name: String
    private let coalescingInterval: TimeInterval
    private let queue = DispatchQueue(label: "app.scrim.syncstore.notify")
    private let lock = NSLock()
    private var pendingPost: DispatchWorkItem?
    private var lastPostedAt: Date?
    private var cancelled = false
    private var observers: [ObjectIdentifier: () -> Void] = [:]
    private var darwinObserverToken: UnsafeRawPointer?

    init(name: String, coalescingInterval: TimeInterval) {
        self.name = name
        self.coalescingInterval = coalescingInterval
    }

    deinit { cancel() }

    /// Posts at most one notification per coalescing interval. A burst of writes produces one
    /// wake for the consumer rather than one per row.
    func postCoalesced() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        let now = Date()
        if let last = lastPostedAt, now.timeIntervalSince(last) < coalescingInterval {
            if pendingPost == nil {
                let delay = coalescingInterval - now.timeIntervalSince(last)
                let item = DispatchWorkItem { [weak self] in self?.postNow() }
                pendingPost = item
                lock.unlock()
                queue.asyncAfter(deadline: .now() + delay, execute: item)
                return
            }
            lock.unlock()
            return
        }
        lock.unlock()
        postNow()
    }

    private func postNow() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        lastPostedAt = Date()
        pendingPost = nil
        lock.unlock()
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }

    func observe(_ handler: @escaping @Sendable () -> Void) -> StoreChangeObservation {
        let box = HandlerBox(handler)
        let key = ObjectIdentifier(box)
        lock.lock()
        let isFirst = observers.isEmpty
        observers[key] = { box.handler() }
        lock.unlock()
        if isFirst { addDarwinObserver() }
        return StoreChangeObservation { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.observers[key] = nil
            let isEmpty = self.observers.isEmpty
            self.lock.unlock()
            withExtendedLifetime(box) {}
            if isEmpty { self.removeDarwinObserver() }
        }
    }

    private final class HandlerBox {
        let handler: () -> Void
        init(_ handler: @escaping () -> Void) { self.handler = handler }
    }

    private func addDarwinObserver() {
        let token = Unmanaged.passRetained(self).toOpaque()
        lock.lock()
        darwinObserverToken = UnsafeRawPointer(token)
        lock.unlock()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            token,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let notifier = Unmanaged<StoreChangeNotifier>
                    .fromOpaque(observer)
                    .takeUnretainedValue()
                notifier.fireObservers()
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func removeDarwinObserver() {
        lock.lock()
        let token = darwinObserverToken
        darwinObserverToken = nil
        lock.unlock()
        guard let token else { return }
        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            token
        )
        Unmanaged<StoreChangeNotifier>.fromOpaque(token).release()
    }

    private func fireObservers() {
        lock.lock()
        let handlers = Array(observers.values)
        lock.unlock()
        for handler in handlers { handler() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        pendingPost?.cancel()
        pendingPost = nil
        let hadObservers = !observers.isEmpty
        observers.removeAll()
        lock.unlock()
        if hadObservers { removeDarwinObserver() }
    }
}
