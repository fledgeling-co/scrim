import Foundation

/// The optional nudge that asks `fileproviderd` to wake the extension so a queued command runs now
/// rather than later (clause 11).
///
/// It is a nudge and never the write. `disconnect`/`reconnect` do not come through here — they are
/// host → system and need no running extension — and neither do pin, unpin, cancel or retry, which
/// are durable rows in SCR-0001's `commands` table. A wake that fails changes nothing about whether
/// the intent was recorded.
public protocol ExtensionWaking: Sendable {
    func wake(domainID: String) async throws
}

public enum ExtensionWakeError: Error, Equatable, CustomStringConvertible {
    case timedOut(TimeInterval)

    public var description: String {
        switch self {
        case let .timedOut(interval):
            return "the extension did not answer within \(interval)s"
        }
    }
}

/// The default: do nothing, successfully. The extension is launched on demand by `fileproviderd`
/// and may not be running at all, so "no wake" is a supported state rather than a degraded one.
public struct NoOpExtensionWaker: ExtensionWaking {
    public init() {}
    public func wake(domainID: String) async throws {}
}

/// Bounds any wake by a configured interval (clause 11's "explicit timeout and a not-running path").
///
/// The default is **5 seconds**, decided by the out-of-family review: the first call after
/// `fileproviderd` has to launch the extension is a cold process start — extension init, App Group
/// container, WAL open — and 2s false-positives "not running" after a reboot, which trains the user
/// that the app is broken every morning.
public struct TimeoutBoundedWaker: ExtensionWaking {
    public static let defaultTimeout: TimeInterval = 5

    private let inner: ExtensionWaking
    private let timeout: TimeInterval

    public init(wrapping inner: ExtensionWaking, timeout: TimeInterval = defaultTimeout) {
        self.inner = inner
        self.timeout = timeout
    }

    public func wake(domainID: String) async throws {
        let gate = ResumeGate()
        let inner = self.inner
        let timeout = self.timeout
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            Task {
                do {
                    try await inner.wake(domainID: domainID)
                    await gate.finish(continuation, with: .success(()))
                } catch {
                    await gate.finish(continuation, with: .failure(error))
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                await gate.finish(
                    continuation,
                    with: .failure(ExtensionWakeError.timedOut(timeout))
                )
            }
        }
    }

    /// Whichever of the two tasks arrives first wins; the other is dropped. A continuation resumed
    /// twice is a crash, so the single-resume rule is enforced rather than assumed.
    private actor ResumeGate {
        private var isFinished = false

        func finish(
            _ continuation: CheckedContinuation<Void, Error>,
            with result: Result<Void, Error>
        ) {
            guard !isFinished else { return }
            isFinished = true
            continuation.resume(with: result)
        }
    }
}
