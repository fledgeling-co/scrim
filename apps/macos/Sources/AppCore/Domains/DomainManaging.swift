import Foundation

/// R13/R14 — the removal modes this product may use.
///
/// **`.removeAll` is deliberately absent**, and its absence is the enforcement rather than a
/// convention. `NSFileProviderDomainRemovalMode` has three cases; this type has two, so no
/// product call site can pass `.removeAll` even by mistake, and AC11's "no call site passes
/// `.removeAll`" becomes a property of the type system rather than a property of a grep.
///
/// The reason it is banned: its header comment is "Don't keep any files that are current in the
/// domain", which is the opposite of the dirty-data guarantee. `.preserveDirtyUserData` exists
/// *because* `.removeAll` does not promise dirty data, and using it in the hope that the
/// framework secretly preserves user edits bets those edits against a comment that says the
/// opposite. The bet is asymmetric (spec A4): if `.removeAll` did preserve them we leave a small
/// folder we can still clean up; if the header is right and we switched, we destroy work.
public enum DomainRemovalMode: String, Sendable, Equatable {
    /// "Keep downloaded files on this Mac" (R13).
    case preserveDownloadedUserData
    /// "Remove downloaded files too" (R14). Keeps dirty content; this is why the option's copy
    /// cannot claim the full space back.
    case preserveDirtyUserData
}

/// The one seam over `NSFileProviderManager` (R6, R7, R22).
///
/// Every `addDomain` / `removeDomain` / `getDomains` / `disconnect` / `reconnect` in the product
/// goes through this. It is a spec obligation rather than a preference: AC4b requires injecting
/// `NSFileWriteFileExistsError` at the registration boundary, and there is no way to make the
/// real framework produce it on demand.
///
/// A3 — the host app is the only process that registers or removes domains. The framework permits
/// both processes to use the manager, so that is our constraint and not the framework's.
public protocol DomainManaging: Sendable {
    /// R7 — the launch read. Also the call that makes `NSFileProviderDomainDidChange` start being
    /// posted at all (R11).
    func getDomains() async throws -> [DomainSnapshot]
    /// R6 — registers, or updates an existing registration with the same identifier.
    func add(identifier: DomainIdentifier, displayName: String) async throws
    /// R13/R14 — returns the `preservedLocation` from the completion. `nil` is a normal outcome,
    /// not an error: the parameter is `_Nullable_result` in the header (R17).
    func removeDomain(_ identifier: DomainIdentifier, mode: DomainRemovalMode) async throws -> URL?
    /// R22 — non-temporary, "used in preparation of a log-out".
    func disconnect(_ identifier: DomainIdentifier, reason: String) async throws
    func reconnect(_ identifier: DomainIdentifier) async throws
}

/// One ordered log of everything that reached the framework seam, shared between the recording
/// manager and the recording notification centre so AC16 can assert their *relative* order.
public final class DomainCallLog: @unchecked Sendable {
    public enum Call: Sendable, Equatable {
        case getDomains
        case add(DomainIdentifier, displayName: String)
        case removeDomain(DomainIdentifier, mode: DomainRemovalMode)
        case disconnect(DomainIdentifier)
        case reconnect(DomainIdentifier)
        case registerDomainChangeObserver
    }

    private let lock = NSLock()
    private var storage: [Call] = []

    public init() {}

    public func record(_ call: Call) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(call)
    }

    public var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        // `storage = []` rather than `storage.removeAll()`, so the AC11 scan reads no `.removeAll`
        // token at all in this file — the banned removal mode is spelled the same way.
        storage = []
    }

    /// Every call naming this identifier. AC9's isolation half is "no call carried B's identifier",
    /// which is this, empty.
    public func calls(for identifier: DomainIdentifier) -> [Call] {
        calls.filter { call in
            switch call {
            case .getDomains, .registerDomainChangeObserver: return false
            case let .add(id, _), let .removeDomain(id, _), let .disconnect(id),
                let .reconnect(id):
                return id == identifier
            }
        }
    }
}

/// The double every SPM test drives. Records calls in order, and fails whichever one it is told
/// to — which is the only way AC4b's `NSFileWriteFileExistsError` can be produced.
public final class RecordingDomainManager: DomainManaging, @unchecked Sendable {
    public let log: DomainCallLog

    private let lock = NSLock()
    private var domains: [DomainIdentifier: DomainSnapshot]
    private var failures: [FailurePoint: Error] = [:]
    private var preservedLocations: [DomainIdentifier: URL] = [:]

    public enum FailurePoint: Hashable, Sendable {
        case getDomains
        case add(DomainIdentifier)
        case removeDomain(DomainIdentifier)
        case disconnect(DomainIdentifier)
        case reconnect(DomainIdentifier)
    }

    public init(domains: [DomainSnapshot] = [], log: DomainCallLog = DomainCallLog()) {
        self.log = log
        self.domains = Dictionary(uniqueKeysWithValues: domains.map { ($0.identifier, $0) })
    }

    public func fail(_ point: FailurePoint, with error: Error) {
        lock.lock()
        defer { lock.unlock() }
        failures[point] = error
    }

    public func clearFailure(_ point: FailurePoint) {
        lock.lock()
        defer { lock.unlock() }
        failures[point] = nil
    }

    public func setPreservedLocation(_ url: URL?, for identifier: DomainIdentifier) {
        lock.lock()
        defer { lock.unlock() }
        preservedLocations[identifier] = url
    }

    /// Injects a domain the product never registered — a fixture for orphan and
    /// `userEnabled == false` cases.
    public func seed(_ domain: DomainSnapshot) {
        lock.lock()
        defer { lock.unlock() }
        domains[domain.identifier] = domain
    }

    private func failureIfSet(_ point: FailurePoint) -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return failures[point]
    }

    // MARK: - DomainManaging

    public func getDomains() async throws -> [DomainSnapshot] {
        log.record(.getDomains)
        if let error = failureIfSet(.getDomains) { throw error }
        lock.lock()
        defer { lock.unlock() }
        return domains.values.sorted { $0.identifier < $1.identifier }
    }

    public func add(identifier: DomainIdentifier, displayName: String) async throws {
        log.record(.add(identifier, displayName: displayName))
        if let error = failureIfSet(.add(identifier)) { throw error }
        lock.lock()
        defer { lock.unlock() }
        // Mirrors the documented update semantics: a second `add` with the same identifier
        // updates the display name in place rather than producing a second domain.
        domains[identifier] = DomainSnapshot(
            identifier: identifier,
            displayName: displayName,
            isDisconnected: false,
            userEnabled: domains[identifier]?.userEnabled ?? true
        )
    }

    public func removeDomain(
        _ identifier: DomainIdentifier,
        mode: DomainRemovalMode
    ) async throws -> URL? {
        log.record(.removeDomain(identifier, mode: mode))
        if let error = failureIfSet(.removeDomain(identifier)) { throw error }
        lock.lock()
        defer { lock.unlock() }
        domains[identifier] = nil
        return preservedLocations[identifier] ?? nil
    }

    public func disconnect(_ identifier: DomainIdentifier, reason: String) async throws {
        log.record(.disconnect(identifier))
        if let error = failureIfSet(.disconnect(identifier)) { throw error }
        lock.lock()
        defer { lock.unlock() }
        guard let existing = domains[identifier] else { return }
        domains[identifier] = DomainSnapshot(
            identifier: existing.identifier,
            displayName: existing.displayName,
            isDisconnected: true,
            userEnabled: existing.userEnabled
        )
    }

    public func reconnect(_ identifier: DomainIdentifier) async throws {
        log.record(.reconnect(identifier))
        if let error = failureIfSet(.reconnect(identifier)) { throw error }
        lock.lock()
        defer { lock.unlock() }
        guard let existing = domains[identifier] else { return }
        domains[identifier] = DomainSnapshot(
            identifier: existing.identifier,
            displayName: existing.displayName,
            isDisconnected: false,
            userEnabled: existing.userEnabled
        )
    }
}
