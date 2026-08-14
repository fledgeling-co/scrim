import Foundation

/// The host-legal purge of every row belonging to a torn-down domain (SCR-0001 R4a).
///
/// Declared here rather than imported, for the same reason `AccountRecordStore` is: this feature
/// depends on the *capability*, and the concrete store is SCR-0001's. `HostStore` conforms in
/// `SyncStoreDomainPurge.swift`.
public protocol DomainPurging: Sendable {
    func purgeDomain(_ domainId: String) throws
}

/// A purge that records what it was asked to remove, and can be told to fail from a given call
/// onward.
///
/// The call index matters because `purgeDomain` is invoked **twice** in one removal — the
/// tombstone at the start and the deletes at the end — and AC8 has to be able to fail each of
/// those separately.
public final class RecordingDomainPurge: DomainPurging, @unchecked Sendable {
    private let lock = NSLock()
    private var purged: [String] = []
    private var callCount = 0
    private var failure: Error?
    private var failFromCall = 0

    public init(failure: Error? = nil) {
        self.failure = failure
    }

    /// `fromCall` is zero-based over calls to `purgeDomain` on this instance.
    public func setFailure(_ error: Error?, fromCall: Int = 0) {
        lock.lock()
        defer { lock.unlock() }
        failure = error
        failFromCall = fromCall
    }

    public var purgedDomains: [String] {
        lock.lock()
        defer { lock.unlock() }
        return purged
    }

    public func purgeDomain(_ domainId: String) throws {
        lock.lock()
        let index = callCount
        callCount += 1
        let error = index >= failFromCall ? failure : nil
        if error == nil { purged.append(domainId) }
        lock.unlock()
        if let error { throw error }
    }
}
