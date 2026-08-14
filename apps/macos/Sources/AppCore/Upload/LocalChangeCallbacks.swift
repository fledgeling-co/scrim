#if canImport(FileProvider)
    import FileProvider
    import Foundation
    import SyncStore

    /// The completion handler, fired **exactly once**.
    ///
    /// R22 is emphatic about why this is not bookkeeping: the header states that a missing
    /// completion — "including crashes of the extension process" — is treated as transient and
    /// causes the system to **retry the creation or modification**. So a cancellation that only
    /// cancelled the task and marked the row would produce a second upload of the same file, and
    /// a double call is the same hazard from the other side.
    final class OnceCompletion<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: ((Value) -> Void)?
        /// Readable by a test: "was it called at all", and "was it called twice".
        private(set) var callCount = 0

        init(_ handler: @escaping (Value) -> Void) {
            self.handler = handler
        }

        @discardableResult
        func fire(_ value: Value) -> Bool {
            lock.lock()
            guard let handler else {
                lock.unlock()
                return false
            }
            self.handler = nil
            callCount += 1
            lock.unlock()
            handler(value)
            return true
        }
    }

    extension LocalChangeCoordinator {
        // MARK: - The framework-shaped entry points

        public func createItem(
            basedOn template: NSFileProviderItem,
            fields: NSFileProviderItemFields,
            contents: URL?,
            options: NSFileProviderCreateItemOptions,
            completionHandler: @escaping (
                NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?
            ) -> Void
        ) -> Progress {
            drive(
                itemIdentifier: template.itemIdentifier.rawValue,
                completionHandler: completionHandler
            ) {
                await self.performCreate(
                    template: template,
                    fields: fields,
                    contents: contents,
                    options: options
                )
            }
        }

        public func modifyItem(
            _ item: NSFileProviderItem,
            baseVersion: NSFileProviderItemVersion,
            changedFields: NSFileProviderItemFields,
            contents: URL?,
            options: NSFileProviderModifyItemOptions,
            completionHandler: @escaping (
                NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?
            ) -> Void
        ) -> Progress {
            drive(
                itemIdentifier: item.itemIdentifier.rawValue,
                completionHandler: completionHandler
            ) {
                await self.performModify(
                    item: item,
                    baseVersion: baseVersion,
                    changedFields: changedFields,
                    contents: contents,
                    options: options
                )
            }
        }

        /// `deleteItem` completes with an error or `nil` **and no item** — its signature carries
        /// none. Any requirement written over "every completion handler" has to exclude it from
        /// the item-returning clause, which is why it does not share the wrapper above.
        public func deleteItem(
            identifier: NSFileProviderItemIdentifier,
            baseVersion: NSFileProviderItemVersion,
            options: NSFileProviderDeleteItemOptions,
            completionHandler: @escaping (Error?) -> Void
        ) -> Progress {
            let progress = Progress(totalUnitCount: 1)
            let once = OnceCompletion<Error?>(completionHandler)
            let task = Task { [weak self] in
                guard let self else { return }
                let error = await self.performDelete(
                    identifier: identifier,
                    baseVersion: baseVersion,
                    options: options
                )
                progress.completedUnitCount = 1
                once.fire(error)
            }
            progress.cancellationHandler = { [weak self] in
                // Record the cancellation *before* cancelling the task. `markCancelled` reads a
                // non-terminal row, and cancelling first lets the task's own completion terminalise
                // that row first, at which point the read finds nothing and the cancel is dropped
                // with no error. Ordering alone only narrows that window; what closes it is the
                // absorbing `cancelled` state in `finishTransfer`, since `work()` writes the row
                // too and would otherwise clobber this a moment later.
                self?.markCancelled(itemIdentifier: identifier.rawValue)
                task.cancel()
                once.fire(WriteErrorMapper.cancelled())
            }
            return progress
        }

        private func drive(
            itemIdentifier: String,
            completionHandler: @escaping (
                NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?
            ) -> Void,
            work: @escaping @Sendable () async -> WriteOutcome
        ) -> Progress {
            let progress = Progress(totalUnitCount: 1)
            let once = OnceCompletion<WriteOutcome>({ outcome in
                completionHandler(
                    outcome.item,
                    outcome.stillPendingFields,
                    outcome.shouldFetchContent,
                    outcome.error
                )
            })
            // SCR-0017 clause 4 — registered before the work starts, so a conflict detected by a
            // *different* callback for the same item can reach this one's `Progress` and cancel it.
            progressRegistry.register(progress, for: itemIdentifier)
            let task = Task { [weak self] in
                let outcome = await work()
                progress.completedUnitCount = 1
                self?.progressRegistry.deregister(itemIdentifier)
                once.fire(outcome)
            }
            progress.cancellationHandler = { [weak self] in
                // R22 — the row goes `cancelled`, and the handler is called once with the
                // header's cancellation tuple: `(nil, [], NO, NSUserCancelledError)`.
                //
                // The row is marked before the task is cancelled, and the order is load-bearing:
                // `markCancelled` reads a non-terminal row, so cancelling first lets the task's own
                // completion terminalise that row and the cancel is then dropped silently. Order
                // alone is not sufficient either — `work()` writes the row too, and would clobber
                // `cancelled` a moment later — which is why `finishTransfer` treats `cancelled` as
                // absorbing. The two together are the fix; each on its own only narrows the race.
                //
                // A create that has already returned a Drive `fileId` is **left as that file**. A
                // successful create is not undone with `files.delete` because the user cancelled
                // the progress after Drive committed; a resumable session with no `fileId` is
                // abandoned and expires on its own.
                self?.progressRegistry.deregister(itemIdentifier)
                self?.markCancelled(itemIdentifier: itemIdentifier)
                task.cancel()
                once.fire(WriteOutcome(error: WriteErrorMapper.cancelled()))
            }
            return progress
        }

        /// Marks the live row for this item `cancelled`, if there is one, and drops its clone.
        /// Never issues a Drive request of any kind.
        ///
        /// The clone goes because a cancelled row is terminal — nothing will resume from it. A
        /// `failed` row keeps its clone, because that one is waiting for the user to retry it.
        func markCancelled(itemIdentifier: String) {
            guard
                let row = try? transferJournal.nonTerminalRow(itemIdentifier: itemIdentifier)
            else { return }
            try? transferJournal.cancel(row: row)
            discardClone(atPath: row.clonePath)
        }
    }
#endif
