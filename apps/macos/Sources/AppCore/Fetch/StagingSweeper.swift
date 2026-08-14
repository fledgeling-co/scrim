import Foundation

/// Clause 12 — the orphan sweep, run from `init(domain:)`.
///
/// A crash between the completion handler and the system's clone-and-unlink strands the staging
/// file, and "the extension is then responsible for deleting that file"
/// (`NSFileProviderReplicatedExtension.h` L351–353).
///
/// **The predicate is the lock, not the age.** A ≥5 GB fetch stays in flight far longer than any
/// mtime threshold could safely allow, and a `URLSessionDownloadTask` writes to its own private
/// location — so the staging path's mtime does not move while the transfer runs and says nothing
/// about whether it is live. An exclusive `flock` says exactly that, and a file that cannot be
/// locked is left alone.
public enum StagingSweeper {
    public struct Outcome: Sendable, Equatable {
        /// Files removed because nothing held their lock.
        public var removed: [URL] = []
        /// Staging files left in place because a live fetch holds the lock.
        public var locked: [URL] = []
        /// Everything else in the directory, untouched — SCR-0007's upload staging among it.
        public var ignored: [URL] = []
    }

    @discardableResult
    public static func sweep(directory: URL, fileManager: FileManager = .default) -> Outcome {
        var outcome = Outcome()
        let contents =
            (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants]
            )) ?? []

        for url in contents.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard StagingLocation.isStagingFilename(url.lastPathComponent) else {
                outcome.ignored.append(url)
                continue
            }
            let fd = open(url.path, O_RDONLY)
            guard fd >= 0 else {
                // Gone, or unreadable. Either way not ours to delete blind.
                outcome.ignored.append(url)
                continue
            }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                unlink(url.path)
                flock(fd, LOCK_UN)
                outcome.removed.append(url)
            } else {
                outcome.locked.append(url)
            }
            close(fd)
        }
        return outcome
    }
}
