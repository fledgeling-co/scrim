import Foundation

/// Spec R22, R24 — the cross-process notification.
///
/// A Darwin notification carries no payload, so the signal is the *name* and the detail is
/// read from the account record. That split is deliberate: the record is the durable fact and
/// the notification is only the nudge to re-read it.
public enum AuthStateSignal: String, Sendable, Equatable, CaseIterable {
    case needsReauthorization = "scrim.fledgeling.app.auth.needs-reauthorization"
    case repaired = "scrim.fledgeling.app.auth.repaired"
    case signedOut = "scrim.fledgeling.app.auth.signed-out"
}

public protocol AuthStateBroadcasting: Sendable {
    func post(_ signal: AuthStateSignal)
}

public final class DarwinAuthStateBroadcast: AuthStateBroadcasting, @unchecked Sendable {
    public init() {}

    public func post(_ signal: AuthStateSignal) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(signal.rawValue as CFString),
            nil,
            nil,
            true
        )
    }

    /// Observation is per-signal because the Darwin centre dispatches by name. The handler is
    /// C-level, so it cannot capture context — it posts through a `DistributedObservers`
    /// registry keyed by the same name instead.
    public func observe(_ signal: AuthStateSignal, handler: @escaping @Sendable () -> Void) {
        DarwinObserverRegistry.shared.add(signal: signal, handler: handler)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(DarwinObserverRegistry.shared).toOpaque(),
            { _, _, name, _, _ in
                guard let raw = name?.rawValue as String?,
                    let signal = AuthStateSignal(rawValue: raw)
                else { return }
                DarwinObserverRegistry.shared.fire(signal)
            },
            signal.rawValue as CFString,
            nil,
            .deliverImmediately
        )
    }
}

final class DarwinObserverRegistry: @unchecked Sendable {
    static let shared = DarwinObserverRegistry()

    private let lock = NSLock()
    private var handlers: [AuthStateSignal: [@Sendable () -> Void]] = [:]

    func add(signal: AuthStateSignal, handler: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        handlers[signal, default: []].append(handler)
    }

    func fire(_ signal: AuthStateSignal) {
        lock.lock()
        let snapshot = handlers[signal] ?? []
        lock.unlock()
        for handler in snapshot { handler() }
    }
}

/// Records what was posted, for tests and for the no-op case where no other process exists.
public final class RecordingAuthStateBroadcast: AuthStateBroadcasting, @unchecked Sendable {
    private let lock = NSLock()
    private var posted: [AuthStateSignal] = []

    public init() {}

    public func post(_ signal: AuthStateSignal) {
        lock.lock()
        defer { lock.unlock() }
        posted.append(signal)
    }

    public var signals: [AuthStateSignal] {
        lock.lock()
        defer { lock.unlock() }
        return posted
    }
}
