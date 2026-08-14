import Foundation
import SyncStore

@testable import AppCore

// Test doubles for SCR-0008's `[unit]` lane. Every framework type this feature touches is behind a
// protocol (clause 26), so nothing here needs an extension, a domain or a signature.

/// A thread-safe append-only log, so a `@Sendable` callback can record without a captured `var`.
final class Recorder<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []

    var values: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ value: Value) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }
}

/// Records every call in order, so "zero calls" is asserted positively off a log rather than being
/// the accidental pass of a broken fake (AC5).
final class RecordingDomainManager: DomainManaging, @unchecked Sendable {
    enum Call: Equatable {
        case domains
        case disconnect(domainID: String, reason: String)
        case reconnect(domainID: String)
    }

    struct InjectedFailure: Error, Equatable {
        let domainID: String
    }

    private let lock = NSLock()
    private var snapshots: [DomainSnapshot]
    private var failingDomains: Set<String>
    private var domainsThrows: Bool
    private(set) var calls: [Call] = []

    init(
        domains: [DomainSnapshot],
        failingDomains: Set<String> = [],
        domainsThrows: Bool = false
    ) {
        self.snapshots = domains
        self.failingDomains = failingDomains
        self.domainsThrows = domainsThrows
    }

    func domains() async throws -> [DomainSnapshot] {
        record(.domains)
        if domainsThrows { throw InjectedFailure(domainID: "") }
        return snapshots
    }

    func disconnect(domainID: String, reason: String) async throws {
        record(.disconnect(domainID: domainID, reason: reason))
        if failingDomains.contains(domainID) { throw InjectedFailure(domainID: domainID) }
    }

    func reconnect(domainID: String) async throws {
        record(.reconnect(domainID: domainID))
        if failingDomains.contains(domainID) { throw InjectedFailure(domainID: domainID) }
    }

    var disconnectCalls: [Call] {
        calls.filter { if case .disconnect = $0 { return true } else { return false } }
    }

    var reconnectCalls: [Call] {
        calls.filter { if case .reconnect = $0 { return true } else { return false } }
    }

    private func record(_ call: Call) {
        lock.lock()
        calls.append(call)
        lock.unlock()
    }
}

/// Hands out `Progress` objects the test can keep a *weak* eye on, which is how AC3 proves the
/// observer owns their lifetime.
final class FakeProgressSource: GlobalProgressProviding {
    private var progresses: [String: Progress]

    init(progresses: [String: Progress]) {
        self.progresses = progresses
    }

    func globalProgress(for kind: GlobalProgressKind, domainID: String) throws -> Progress {
        guard let progress = progresses["\(domainID)#\(kind.rawValue)"] else {
            throw NSError(domain: "FakeProgressSource", code: 1)
        }
        return progress
    }

    /// Drops this source's own strong references, leaving only whatever the observer retained.
    func dropReferences() {
        progresses = [:]
    }
}

/// A ticker a test fires by hand — no sleeping, no wall clock.
final class ManualTicker: Ticking, @unchecked Sendable {
    private let lock = NSLock()
    private var body: (@Sendable () -> Void)?
    private(set) var scheduledInterval: TimeInterval?
    private(set) var isCancelled = false

    func schedule(every interval: TimeInterval, _ body: @escaping @Sendable () -> Void) {
        lock.lock()
        scheduledInterval = interval
        self.body = body
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        body = nil
        lock.unlock()
    }

    /// Advance past the poll interval.
    func fire() {
        lock.lock()
        let body = self.body
        lock.unlock()
        body?()
    }
}

/// An observer that never delivers — the state the store's own comment measured (200 writes, zero
/// wakes across a blocked main thread).
final class SilentStoreObserver: StoreObserving, @unchecked Sendable {
    private(set) var isObserving = false
    private var handler: (@Sendable () -> Void)?

    func observe(_ handler: @escaping @Sendable () -> Void) {
        isObserving = true
        self.handler = handler
    }

    func cancel() {
        isObserving = false
        handler = nil
    }

    /// For the hint path: deliver one wake.
    func deliver() { handler?() }
}

struct FixedDriveQuota: DriveQuotaProviding {
    let snapshot: DriveQuotaSnapshot?
    func quota(domainID: String) throws -> DriveQuotaSnapshot? { snapshot }
}

struct ThrowingDriveQuota: DriveQuotaProviding {
    struct Failure: Error {}
    func quota(domainID: String) throws -> DriveQuotaSnapshot? { throw Failure() }
}

struct FixedLocalMaterializedBytes: LocalMaterializedBytesProviding {
    let bytes: LocalMaterializedBytes
    func materializedBytes(domainID: String) throws -> LocalMaterializedBytes { bytes }
}

struct FixedPendingSummary: PendingSummaryReading {
    let summary: PendingSummary?
    func pendingSummary(domainID: String) throws -> PendingSummary? { summary }
}

/// A waker that never answers, for the timeout criterion. It suspends without burning CPU and is
/// never resumed — which is exactly the not-running extension the timeout exists for.
struct NeverReplyingWaker: ExtensionWaking {
    func wake(domainID: String) async throws {
        await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
    }
}

struct FailingWaker: ExtensionWaking {
    struct Failure: Error {}
    func wake(domainID: String) async throws { throw Failure() }
}

enum MenuBarFixtures {
    static func domain(
        _ identifier: String,
        displayName: String? = nil,
        isDisconnected: Bool = false,
        userEnabled: Bool = true
    ) -> DomainSnapshot {
        DomainSnapshot(
            identifier: identifier,
            displayName: displayName ?? identifier,
            isDisconnected: isDisconnected,
            userEnabled: userEnabled
        )
    }

    static func account(
        _ identifier: String,
        state: AccountConnectionState = .connected
    ) -> AccountRecord {
        AccountRecord(
            accountID: identifier,
            email: "\(identifier)@example.com",
            connectionState: state
        )
    }

    static func readout(
        id: String = "d#downloading",
        domainID: String = "d",
        kind: GlobalProgressKind = .downloading,
        isFinished: Bool,
        total: Int64,
        completed: Int64,
        fileTotal: Int64 = 0,
        fileCompleted: Int64 = 0,
        at date: Date
    ) -> ProgressReadout {
        ProgressReadout(
            id: id,
            domainID: domainID,
            kind: kind,
            isFinished: isFinished,
            totalUnitCount: total,
            completedUnitCount: completed,
            fileTotalCount: fileTotal,
            fileCompletedCount: fileCompleted,
            sampledAt: date
        )
    }

    /// A fresh temp-directory store in the host role. `swift test` needs no signing for this; what
    /// it cannot prove is the sandbox-mediated WAL question, which is SCR-0001's entitled lane.
    static func makeHostStore() throws -> (store: HostStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MenuBarTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try HostStore.open(
            locator: DirectoryAppGroupLocator(directory: directory),
            notificationName: "app.scrim.menubar.test.\(UUID().uuidString)"
        )
        return (store, directory)
    }
}
