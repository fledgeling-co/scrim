import Foundation

/// A cross-process advisory lock over a file in the store directory.
///
/// Exists for one job: serialising migrations across the N + 1 processes that open this store
/// (one host plus one File Provider extension instance per domain — Assumption 3). Without it the
/// migration races, and the race is not theoretical: measured in the three-process spike run, two
/// extension-role processes opening a fresh database alongside the host both died with
/// `SQLite error 1: table "items" already exists`. `DatabaseMigrator` reads which migrations have
/// been applied *before* opening the write transaction that applies them, so two processes can both
/// read "v1 has not run" and both try to create the schema. `BEGIN IMMEDIATE` serialises the
/// transactions but not that decision.
///
/// `flock` is advisory and process-scoped, and it needs write access to the *directory* the lock
/// file lives in — the same sandbox-mediated condition the store itself depends on
/// (`claude-local.md` §1.3). Locks are released on close and by the kernel when the holder dies, so
/// a `SIGKILL`ed migrator does not strand the next process.
final class StoreFileLock {
    private let descriptor: Int32

    enum LockError: Error, CustomStringConvertible {
        case cannotOpen(path: String, errno: Int32)
        case cannotAcquire(path: String, errno: Int32)

        var description: String {
            switch self {
            case let .cannotOpen(path, code):
                return "could not open lock file \(path): \(String(cString: strerror(code)))"
            case let .cannotAcquire(path, code):
                return "could not acquire lock \(path): \(String(cString: strerror(code)))"
            }
        }
    }

    /// Opens `url` and blocks until the exclusive lock is held.
    init(url: URL) throws {
        let descriptor = open(url.path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else {
            throw LockError.cannotOpen(path: url.path, errno: errno)
        }
        // Retry on EINTR: a signal must not be mistaken for a lock that cannot be taken.
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            let code = errno
            close(descriptor)
            throw LockError.cannotAcquire(path: url.path, errno: code)
        }
        self.descriptor = descriptor
    }

    deinit {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    /// Runs `body` while holding an exclusive lock on `url`.
    static func withLock<T>(at url: URL, _ body: () throws -> T) throws -> T {
        let lock = try StoreFileLock(url: url)
        defer { withExtendedLifetime(lock) {} }
        return try body()
    }
}
