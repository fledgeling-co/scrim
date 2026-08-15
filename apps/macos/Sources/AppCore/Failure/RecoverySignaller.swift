import Foundation
import SyncStore

#if canImport(FileProvider)
    import FileProvider
#endif

/// The two calls that restart sync after a cause clears (clause 18).
///
/// **This feature owns them because nobody else did.** `spec-SCR-0002.md` R24 assigned the pair to
/// SCR-0004, which never accepted it; `spec-SCR-0006.md` clause 18 assigned it here. The gap meant
/// a domain stayed `notAuthenticated` after a successful sign-in until something unrelated
/// happened to signal — and `notAuthenticated` stops the system retrying until it is re-triggered,
/// so "unrelated" could be never.
public protocol RecoverySignalling: Sendable {
    /// Cancels the system's throttling of every item held back by this cause.
    func signalErrorResolved(_ cause: Cause, domainID: String) async throws
    /// Re-triggers work. **Working set only** — on a replicated extension the header is explicit
    /// that "other container identifiers are ignored", which is the correction SCR-0005 and
    /// SCR-0009 both took.
    func signalWorkingSet(domainID: String) async throws
}

/// Which causes the framework will actually accept a resolution for.
///
/// `NSFileProviderManager.signalErrorResolved` documents its supported set as
/// `NSFileProviderErrorNotAuthenticated`, `…InsufficientQuota`, `…ServerUnreachable`,
/// `…CannotSynchronize` and `…ExcludedFromSync`. Calling it with anything else is not an error we
/// can usefully report, so the coordinator does not make the call at all rather than issuing one
/// the framework will discard.
extension Cause {
    public var resolvableProviderErrorCode: Int? {
        switch self {
        case .signedOut: return FailureClassifier.notAuthenticatedCode
        case .driveFull: return FailureClassifier.insufficientQuotaCode
        case .offline: return FailureClassifier.serverUnreachableCode
        case .rateLimited, .localDiskPressure, .other: return nil
        }
    }
}

/// Emits the recovery pair on a **transition out of** a cause, exactly once (clause 18).
///
/// Once, and on the transition, because the alternative failure modes are both real: signalling on
/// every refresh wakes the extension on a timer for no reason, and signalling never leaves a
/// repaired account stalled with the repair screen gone.
/// Built by `HostComposition`. The signal is host to system: telling the system a cause has
/// cleared is `NSFileProviderManager`'s job, and the extension is the process that *causes* the
/// clear rather than the one that can announce it. It was constructed nowhere until 2026-08-15, so
/// a resolved condition dropped out of the menu bar without the working set ever being signalled.
///
/// - Composition: host
public actor RecoveryCoordinator {
    private let signaller: RecoverySignalling
    /// The causes each domain was last seen in.
    private var active: [String: Set<Cause>] = [:]

    public init(signaller: RecoverySignalling) {
        self.signaller = signaller
    }

    /// Feeds the coordinator the causes a domain is currently in, and signals for the ones that
    /// have just cleared. Returns the causes it signalled for, so a caller can log or assert them.
    @discardableResult
    public func observe(causes: Set<Cause>, domainID: String) async -> [Cause] {
        let previous = active[domainID] ?? []
        let cleared = previous.subtracting(causes).filter { $0.resolvableProviderErrorCode != nil }
        guard !cleared.isEmpty else {
            active[domainID] = causes
            return []
        }

        // Deterministic order so a test asserting the sequence is not asserting dictionary order.
        let ordered = cleared.sorted { $0.diagnosticsKey < $1.diagnosticsKey }
        do {
            for cause in ordered {
                try await signaller.signalErrorResolved(cause, domainID: domainID)
            }
            // One working-set signal per transition, not one per cause: the working set is the
            // whole of the re-trigger, and issuing it twice would wake the extension twice for one
            // event.
            try await signaller.signalWorkingSet(domainID: domainID)
        } catch {
            // The transition is **not** recorded, so the next pass tries again. Swallowing it here
            // and moving on would lose the re-trigger permanently — and `notAuthenticated` stops
            // the system retrying until it is re-triggered, so "permanently" means until the user
            // removes and re-adds the domain (spec risk R3).
            return []
        }
        active[domainID] = causes
        return ordered
    }

    /// Forgets a domain — after removal, so a re-added domain starts from no known causes rather
    /// than inheriting a stale set that would suppress its first real signal.
    public func forget(domainID: String) {
        active[domainID] = nil
    }
}

#if canImport(FileProvider)
    /// The shipping signaller. Device-verified only (AC9): there is no way to make the real
    /// framework restart a throttled domain under `swift test`.
    public struct FileProviderRecoverySignaller: RecoverySignalling {
        private let manager: FileProviderDomainManager

        public init(manager: FileProviderDomainManager) {
            self.manager = manager
        }

        public func signalErrorResolved(_ cause: Cause, domainID: String) async throws {
            guard let code = cause.resolvableProviderErrorCode else { return }
            let manager = try resolve(domainID)
            try await manager.signalErrorResolved(
                NSError(domain: NSFileProviderErrorDomain, code: code)
            )
        }

        public func signalWorkingSet(domainID: String) async throws {
            try await resolve(domainID).signalEnumerator(for: .workingSet)
        }

        private func resolve(_ domainID: String) throws -> NSFileProviderManager {
            guard let identifier = DomainIdentifier(rawValue: domainID),
                let manager = try manager.manager(for: identifier)
            else {
                throw FileProviderBridgeError.noManagerForDomain(domainID)
            }
            return manager
        }
    }
#endif

/// Records what was signalled, so clause 18's obligation is assertable without a domain.
public final class RecordingRecoverySignaller: RecoverySignalling, @unchecked Sendable {
    public enum Call: Equatable, Sendable {
        case errorResolved(Cause, domainID: String)
        case workingSet(domainID: String)
    }

    public struct Refused: Error {}

    private let lock = NSLock()
    private var storage: [Call] = []
    private var failing = false

    public init() {}

    public var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    /// Makes every subsequent signal throw, so the "a failed signal is retried, not lost" path is
    /// assertable.
    public func setFailing(_ failing: Bool) {
        lock.lock()
        defer { lock.unlock() }
        self.failing = failing
    }

    private func record(_ call: Call) throws {
        lock.lock()
        defer { lock.unlock() }
        if failing { throw Refused() }
        storage.append(call)
    }

    public func signalErrorResolved(_ cause: Cause, domainID: String) async throws {
        try record(.errorResolved(cause, domainID: domainID))
    }

    public func signalWorkingSet(domainID: String) async throws {
        try record(.workingSet(domainID: domainID))
    }
}
