import CryptoKit
import Foundation

/// A held refresh lock. Releasing is idempotent so a `defer` and an explicit release cannot
/// double-close the descriptor.
public protocol RefreshLockHandle: AnyObject, Sendable {
    func release()
}

/// Spec R18 — refresh is serialised **across processes**, not just within one.
///
/// The host app and the File Provider extension both hold live credentials, and Google
/// applies per-client/per-user refresh-token issuance limits: two processes refreshing at
/// once burns them and presents later as random sign-outs. A process that cannot take the
/// lock waits for the holder and re-reads the store rather than issuing its own request.
public protocol RefreshLocking: Sendable {
    func acquire(account: String) async throws -> RefreshLockHandle
}

/// `flock()` on a file in the App Group container — the one lock primitive both processes
/// can see. A fresh descriptor is opened per acquisition, because `flock` is held per open
/// file description: reusing one descriptor would make two callers *in the same process*
/// pass straight through, which is exactly the in-process-only serialisation A11b exists to
/// catch.
public struct FileRefreshLock: RefreshLocking {
    private let containerURL: URL
    private let queue: DispatchQueue

    public init(containerURL: URL) {
        self.containerURL = containerURL
        // A dedicated queue: `flock` blocks a real thread, and blocking one of Swift
        // concurrency's cooperative threads can deadlock the pool.
        self.queue = DispatchQueue(label: "scrim.fledgeling.app.refresh-lock", attributes: .concurrent)
    }

    /// The App Group container both processes share. Returns `nil` when the app is unsigned
    /// or the entitlement is missing, which is every `swift test` run.
    public static func appGroupContainerURL(
        groupIdentifier: String = SharedIdentifiers.appGroup,
        fileManager: FileManager = .default
    ) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier)
    }

    public func lockFileURL(account: String) -> URL {
        // The account identifier is a Google `sub`, but hashing it keeps an identifier out of
        // a filename on disk and guarantees a path-safe name whatever it contains.
        let digest = SHA256.hash(data: Data(account.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return containerURL.appendingPathComponent("refresh-\(name).lock")
    }

    public func acquire(account: String) async throws -> RefreshLockHandle {
        let url = lockFileURL(account: account)
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        let path = url.path
        let workQueue = queue
        return try await withCheckedThrowingContinuation { continuation in
            workQueue.async {
                let descriptor = open(path, O_CREAT | O_RDWR, 0o600)
                guard descriptor >= 0 else {
                    continuation.resume(throwing: AuthError.refreshLockUnavailable(String(cString: strerror(errno))))
                    return
                }
                while flock(descriptor, LOCK_EX) != 0 {
                    if errno == EINTR { continue }
                    let reason = String(cString: strerror(errno))
                    close(descriptor)
                    continuation.resume(throwing: AuthError.refreshLockUnavailable(reason))
                    return
                }
                continuation.resume(returning: FileRefreshLockHandle(descriptor: descriptor))
            }
        }
    }
}

final class FileRefreshLockHandle: RefreshLockHandle, @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32?

    init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    func release() {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor else { return }
        self.descriptor = nil
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    deinit {
        release()
    }
}
