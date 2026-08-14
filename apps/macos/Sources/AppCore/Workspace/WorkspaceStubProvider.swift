#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// Clause 9 — **the `WorkspaceContentProviding` implementation SCR-0006 clause 15 reserves.**
    /// That seam was named there and never claimed, so its AC12 had no implementer until this file.
    ///
    /// It is satisfied entirely from stored metadata: it holds no transport, no token provider and
    /// no Drive client, so "issues no network request" is a property of the type rather than a
    /// promise about a code path.
    ///
    /// **Two things suppress Finder's download pie, and neither is a nil `Progress`.** The
    /// signature is `- (NSProgress *)fetchContentsForItemWithIdentifier:…` with no `_Nullable`, so
    /// the Swift return type is non-optional and returning nothing is not expressible. What
    /// actually suppresses the pie is the completion handler having already been called before the
    /// method returns, together with a progress that is already finished — the pie is a side
    /// effect of an *open* fetch, not of the object's existence.
    ///
    /// **The finished progress is 1/1, not 0/0.** Measured on this machine, Swift 6.3.x,
    /// 2026-08-15: `Progress(totalUnitCount: 0)` reports `isFinished == false` and
    /// `fractionCompleted == 0.0`. A 0/0 progress therefore satisfies clause 9's stated equality
    /// while being an *unfinished, 0%* progress — the exact object a progress-reading UI would
    /// draw a pie from.
    public struct WorkspaceStubProvider: WorkspaceContentProviding {
        /// Clause 16's stored answer, published onto the item the completion handler carries so
        /// the menu predicate sees the same value the enumeration wrote. Injected rather than read
        /// here: this type reaches nothing.
        public typealias ExportabilityLookup = @Sendable (_ mimeType: String) -> Bool

        private let canExport: ExportabilityLookup

        public init(canExport: @escaping ExportabilityLookup = { _ in false }) {
            self.canExport = canExport
        }

        public func fetchWorkspaceContents(
            _ request: WorkspaceContentRequest,
            completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
        ) -> Progress {
            let progress = Progress(parent: nil, userInfo: nil)
            progress.totalUnitCount = 1
            progress.completedUnitCount = 1

            let row = request.row
            guard
                let stub = WorkspaceStub.bytes(
                    forFileId: row.fileId,
                    webViewLink: row.webViewLink
                )
            else {
                // Clause 3 makes `url` required, so there is no honest stub without a
                // `webViewLink`. `NSFileReadNoPermissionError` is one of the four outcomes the
                // system presents and stops on — the transient class would put this item into a
                // silent retry loop that no further enumeration can end — and the message names
                // the actual state rather than telling the user to open a link we do not have.
                completionHandler(nil, nil, Self.noLink(name: row.name))
                return progress
            }

            let staged: StagedFile
            do {
                staged = try StagingLocation.create(
                    in: request.stagingDirectory,
                    fileId: row.fileId
                )
            } catch {
                completionHandler(nil, nil, error)
                return progress
            }

            do {
                try write(stub, to: staged.url)
            } catch {
                staged.discard()
                completionHandler(nil, nil, error)
                return progress
            }

            let item = EnumeratedItem(
                row: row,
                domainIdentifier: request.domainIdentifier,
                documentSizeOverride: Int64(stub.count),
                canExport: canExport(row.mimeType)
            )
            // Before the method returns — that, and the finished progress above, is the whole of
            // what keeps Finder from drawing a download.
            completionHandler(staged.url, item, nil)
            // SCR-0006 clause 12 — held until the completion handler returns, and not longer. The
            // file itself is left alone; the system clones and unlinks it.
            staged.releaseLock()
            return progress
        }

        /// Written through a file handle rather than `Data.write(to:)` so the inode
        /// `StagingLocation` locked is the one that ends up holding the bytes.
        private func write(_ bytes: Data, to url: URL) throws {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: bytes)
        }

        static func noLink(name: String) -> NSError {
            NSError(
                domain: NSCocoaErrorDomain,
                code: NSFileReadNoPermissionError,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Drive did not give Scrim a link for \(name), so there is nothing here to "
                        + "open. The document is still in your Drive."
                ]
            )
        }
    }
#endif
