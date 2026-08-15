import FileProvider
import Foundation

/// The `NSFileProviderDomainDidChange` half of R11, behind a seam so its **ordering** can be
/// asserted without a registered domain.
public protocol DomainChangeObserving: Sendable {
    /// Starts delivering domain-change notifications to `handler`. Returns a token whose
    /// deallocation stops delivery.
    func observeDomainChanges(_ handler: @escaping @Sendable () -> Void) -> DomainChangeToken
}

public final class DomainChangeToken: @unchecked Sendable {
    private let cancel: () -> Void
    private var cancelled = false
    private let lock = NSLock()

    public init(cancel: @escaping () -> Void) {
        self.cancel = cancel
    }

    public func invalidate() {
        lock.lock()
        let alreadyCancelled = cancelled
        cancelled = true
        lock.unlock()
        guard !alreadyCancelled else { return }
        cancel()
    }

    deinit { invalidate() }
}

/// R11 — re-reads domains on change, and **registers only after the first `getDomains`**.
///
/// The ordering is not a style preference. `NSFileProviderDomain.h` states the precondition
/// plainly: "this notification starts to be posted only after
/// `+[NSFileProviderManager getDomainsWithCompletionHandler:]` is called". An observer registered
/// first receives nothing, forever, with no error and no log line — which is why AC16 asserts the
/// order rather than trusting the code to read correctly.
///
/// It also never caches: neither process's in-memory domain list is authoritative, so a change
/// means "re-read", not "apply a delta".
/// Built and started by `HostComposition`. Host role because `getDomains()` is a host call and the
/// account records it reconciles against are host-owned. Nothing constructed it until 2026-08-15,
/// so a domain removed in Finder went unnoticed until the next launch.
///
/// - Composition: host
public actor DomainObserver {
    private let manager: DomainManaging
    private let notifications: DomainChangeObserving
    private let onChange: @Sendable ([DomainSnapshot]) async -> Void
    private let log: AuthLog

    private var token: DomainChangeToken?
    private(set) public var hasCompletedFirstFetch = false

    public init(
        manager: DomainManaging,
        notifications: DomainChangeObserving,
        log: AuthLog = AuthLog(sink: OSLogSink()),
        onChange: @escaping @Sendable ([DomainSnapshot]) async -> Void
    ) {
        self.manager = manager
        self.notifications = notifications
        self.log = log
        self.onChange = onChange
    }

    /// Performs the first `getDomains`, hands it to `onChange`, and only then registers.
    @discardableResult
    public func start() async throws -> [DomainSnapshot] {
        let domains = try await manager.getDomains()
        hasCompletedFirstFetch = true
        await onChange(domains)

        let refresh = refreshHandler()
        token = notifications.observeDomainChanges { Task { await refresh() } }
        return domains
    }

    public func stop() {
        token?.invalidate()
        token = nil
    }

    private func refreshHandler() -> @Sendable () async -> Void {
        let manager = self.manager
        let onChange = self.onChange
        let log = self.log
        return {
            do {
                await onChange(try await manager.getDomains())
            } catch {
                // A failed re-read is recoverable — the next notification, or the next launch
                // reconciliation, reads again. It is logged rather than swallowed because a
                // notification-driven path that goes quiet is otherwise indistinguishable from
                // one where nothing changed.
                log.error("re-reading domains after a change notification failed", error: error)
            }
        }
    }
}

/// The real notification centre, over the framework's own `NSFileProviderDomainDidChange`
/// constant rather than a re-spelled string.
public struct FileProviderDomainChangeCentre: DomainChangeObserving {
    private let center: NotificationCenter
    private let name: Notification.Name

    public init(
        center: NotificationCenter = .default,
        name: Notification.Name = .fileProviderDomainDidChange
    ) {
        self.center = center
        self.name = name
    }

    public func observeDomainChanges(
        _ handler: @escaping @Sendable () -> Void
    ) -> DomainChangeToken {
        let observer = center.addObserver(forName: name, object: nil, queue: nil) { _ in
            handler()
        }
        return DomainChangeToken { center.removeObserver(observer) }
    }
}

/// The double: registers into the shared call log so AC16 can assert that registration happened
/// *after* the first `getDomains` and not merely that both happened.
public final class RecordingDomainChangeCentre: DomainChangeObserving, @unchecked Sendable {
    private let log: DomainCallLog
    private let lock = NSLock()
    private var handlers: [@Sendable () -> Void] = []

    public init(log: DomainCallLog) {
        self.log = log
    }

    public func observeDomainChanges(
        _ handler: @escaping @Sendable () -> Void
    ) -> DomainChangeToken {
        log.record(.registerDomainChangeObserver)
        lock.lock()
        handlers.append(handler)
        lock.unlock()
        return DomainChangeToken {}
    }

    /// Fires every registered handler, as the system would on a domain change.
    public func emit() {
        lock.lock()
        let current = handlers
        lock.unlock()
        for handler in current { handler() }
    }
}
