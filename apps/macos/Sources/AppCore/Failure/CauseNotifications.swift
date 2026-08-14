import Foundation

/// A notification this feature would raise (clauses 22, 23).
public struct CauseNotification: Equatable, Hashable, Sendable {
    public let accountID: String
    public let cause: Cause

    public init(accountID: String, cause: Cause) {
        self.accountID = accountID
        self.cause = cause
    }
}

/// Decides which conditions may interrupt the user, and how often (clauses 22, 23).
///
/// Two causes may notify — `signedOut` and `driveFull` — because they are the only two with a user
/// action. A notification about something the user cannot act on is noise, and a notification that
/// repeats while the cause persists is worse: rate limiting during a large first sync would fire
/// it continuously for a system working correctly.
///
/// The gate is a **transition** detector, not a rate limiter. Re-entering a cause after it cleared
/// notifies again, because that is a new event; remaining in it does not, however many passes the
/// classifier makes.
public final class CauseNotificationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var notified: Set<CauseNotification> = []

    public init() {}

    /// The notifications to raise for this pass. Every condition not in the permitted set is
    /// filtered here rather than at the delivery site, so a new cause cannot start notifying by
    /// default.
    public func notifications(for conditions: [PresentedCondition]) -> [CauseNotification] {
        lock.lock()
        defer { lock.unlock() }

        let present = Set(
            conditions
                .filter { $0.cause.mayRaiseNotification }
                .map { CauseNotification(accountID: $0.accountID, cause: $0.cause) }
        )
        // Anything that cleared may notify again if it comes back.
        notified.formIntersection(present)

        let new = present.subtracting(notified)
        notified.formUnion(new)
        return new.sorted {
            ($0.accountID, $0.cause.diagnosticsKey) < ($1.accountID, $1.cause.diagnosticsKey)
        }
    }
}

/// Delivery, kept behind a protocol so the gate is assertable without asking macOS for
/// notification authorization.
///
/// A5 — `UNUserNotificationCenter` from the host app, with authorization requested at first need
/// rather than at launch. The corpus says nothing about notifications; this is a plain platform
/// default.
public protocol CauseNotifying: Sendable {
    func deliver(_ notification: CauseNotification, title: String, body: String) async
}

/// Records deliveries, for AC11.
public final class RecordingCauseNotifier: CauseNotifying, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [CauseNotification] = []

    public init() {}

    public var delivered: [CauseNotification] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    public func deliver(_ notification: CauseNotification, title: String, body: String) async {
        lock.lock()
        defer { lock.unlock() }
        storage.append(notification)
    }
}
