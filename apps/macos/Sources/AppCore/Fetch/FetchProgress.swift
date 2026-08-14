#if canImport(FileProvider)
    import Foundation

    /// Clause 5 — the `Progress` Finder's pie reads.
    ///
    /// The pie is drawn because `fetchContents` has not called its completion handler, not
    /// because of anything set here; what *this* decides is whether the pie fills or spins.
    /// `isDownloaded` / `isDownloading` are ignored on a replicated extension
    /// (`NSFileProviderItem.h`) and are deliberately not set anywhere on this path.
    ///
    /// The progress is created with an explicit `nil` parent. `Progress()` adopts whatever is
    /// current on the calling thread, and a fetch quietly parented to an unrelated operation
    /// reports its bytes into someone else's total.
    final class FetchProgressController: @unchecked Sendable {
        let progress: Progress
        private let lock = NSLock()
        private var hasKnownTotal: Bool

        /// `total` is the record's Drive `size` where it is known, and `nil` where it is not —
        /// which is the `-1` window clause 5 names, before the response head lands.
        init(total: Int64?) {
            progress = Progress(parent: nil, userInfo: nil)
            progress.kind = .file
            progress.fileOperationKind = .downloading
            progress.completedUnitCount = 0
            progress.totalUnitCount = total ?? -1
            hasKnownTotal = total != nil
        }

        /// The response head's `countOfBytesExpectedToReceive`. Only adopted where the record had
        /// no size: the record is the value clause 5 prefers, and a `Content-Length` that
        /// disagrees with it must not silently redefine the total the user is watching.
        func adoptExpectedLength(_ length: Int64) {
            guard length > 0 else { return }
            lock.lock()
            defer { lock.unlock() }
            guard !hasKnownTotal else { return }
            progress.totalUnitCount = length
            hasKnownTotal = true
        }

        /// `completedUnitCount` tracks bytes written.
        func advance(toBytesWritten written: Int64) {
            progress.completedUnitCount = written
        }
    }
#endif
