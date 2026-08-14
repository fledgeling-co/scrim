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

    // MARK: - SCR-0014's additions
    //
    // Rebuild (SCR-0014 R16) needs four calls this feature never made. They are added to this
    // protocol rather than to a second seam because there is one framework object behind them
    // and two seams over one object is how the "which one registers domains" rule gets broken.

    /// SCR-0014 — the **documented, non-destructive** repair for an extension that "has lost
    /// track of its synchronisation state" (`NSFileProviderManager.h:441`, macOS 11+). It
    /// relocates nothing.
    ///
    /// Always called below the root container, which is also the call the header warns about:
    /// a reimport on the root item "will cause the system to rebuild its backing store for the
    /// domain" and may stop the extension process without calling the completion handler. That
    /// warning is the cost of the non-destructive path, and it is a far smaller cost than
    /// relocating a user's downloaded files.
    func reimportItemsBelowRoot(_ identifier: DomainIdentifier) async throws

    /// SCR-0014 R16(d) — `waitForStabilization` (`:532`). Between a repair and reading whether it
    /// worked, and between a disconnection and a removal.
    func waitForStabilization(_ identifier: DomainIdentifier) async throws

    /// SCR-0014 R16(c) — `DisconnectionOptionsTemporary`, documented for "during e.g. an update".
    ///
    /// A separate member rather than a parameter on `disconnect`, so the log-out path cannot
    /// become temporary by someone passing the wrong option: the two disconnections mean
    /// different things to the system and are reached from different features.
    func disconnectTemporarily(_ identifier: DomainIdentifier, reason: String) async throws

    /// SCR-0014 R16(h) — `importDomain(_:fromDirectoryAtURL:)` (`:373-402`).
    ///
    /// Its documented use is migration of data "previously managed without a file provider", not
    /// re-adoption of a directory a domain just released. SCR-0014's spec says so plainly and
    /// this comment repeats it, because the difference is the whole reason `reimportItemsBelowRoot`
    /// is tried first.
    func importDomain(
        identifier: DomainIdentifier,
        displayName: String,
        fromDirectoryAt url: URL
    ) async throws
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
        // SCR-0014.
        case reimportItemsBelowRoot(DomainIdentifier)
        case waitForStabilization(DomainIdentifier)
        case disconnectTemporarily(DomainIdentifier)
        case importDomain(DomainIdentifier, fromDirectoryAt: URL)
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
                let .reconnect(id), let .reimportItemsBelowRoot(id),
                let .waitForStabilization(id), let .disconnectTemporarily(id),
                let .importDomain(id, _):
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
        // SCR-0014.
        case reimportItemsBelowRoot(DomainIdentifier)
        case waitForStabilization(DomainIdentifier)
        case disconnectTemporarily(DomainIdentifier)
        case importDomain(DomainIdentifier)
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

    // MARK: - SCR-0014

    public func reimportItemsBelowRoot(_ identifier: DomainIdentifier) async throws {
        log.record(.reimportItemsBelowRoot(identifier))
        if let error = failureIfSet(.reimportItemsBelowRoot(identifier)) { throw error }
    }

    public func waitForStabilization(_ identifier: DomainIdentifier) async throws {
        log.record(.waitForStabilization(identifier))
        if let error = failureIfSet(.waitForStabilization(identifier)) { throw error }
    }

    public func disconnectTemporarily(_ identifier: DomainIdentifier, reason: String) async throws {
        log.record(.disconnectTemporarily(identifier))
        if let error = failureIfSet(.disconnectTemporarily(identifier)) { throw error }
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

    /// Models the documented outcome: a successful import leaves a registered domain behind, so a
    /// test can assert that Finder has its location back rather than only that the call was made.
    public func importDomain(
        identifier: DomainIdentifier,
        displayName: String,
        fromDirectoryAt url: URL
    ) async throws {
        log.record(.importDomain(identifier, fromDirectoryAt: url))
        if let error = failureIfSet(.importDomain(identifier)) { throw error }
        lock.lock()
        defer { lock.unlock() }
        domains[identifier] = DomainSnapshot(
            identifier: identifier,
            displayName: displayName,
            isDisconnected: false,
            userEnabled: true
        )
    }
}
