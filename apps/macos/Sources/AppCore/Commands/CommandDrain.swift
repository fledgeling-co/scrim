import Foundation
import SyncStore

/// SCR-0020 R7 — the loop that finally drains SCR-0001's `commands` table.
///
/// - Composition: extension
///
/// **Every executable command was already built and none was ever scheduled.** SCR-0017's
/// `ConflictCommandExecutor` says so in its own header ("Scheduling — when the extension drains
/// the queue — is not built here"), SCR-0019's `PinEngine.drainCommands` and SCR-0016's
/// `EvictionEntryPoints.drainCommands` are each a drain nothing calls. This is the caller.
///
/// **It runs in the extension, which is a deliberate divergence from spec R4's sentence placing
/// the drain in the host.** Four pieces of already-merged code make the host reading impossible
/// rather than merely awkward: `acknowledgeCommand` is an `ExtensionStoring` member and
/// `HostStoring` deliberately does not vend it (SCR-0001 R4/AC9), `ConflictCommandExecutor` takes
/// an `ExtensionStoring`, SCR-0001 R13 defines the table as the host writing intent that "is
/// executed when the extension next runs", and `CommandName.freeUpSpace` records that this row
/// exists precisely because the host has no other channel *into* the extension. A host-side drain
/// could execute a command and then be unable to acknowledge it, which is the one outcome the
/// queue must never produce — an unacknowledged row is retried forever.
///
/// Three properties are load-bearing.
///
/// - **An unrecognised name is left alone, never consumed.** Both processes share this table, so
///   an older build can meet a row a newer one wrote. Marking it acknowledged would destroy the
///   user's intent silently; marking it failed would report a failure that never happened. It
///   stays `pending` and is counted, so the next build that understands it executes it.
/// - **A recognised name with no executor is left alone too.** `retryTransfer` and
///   `cancelTransfer` belong to SCR-0007's queue rather than to any executor here. Consuming them
///   because the name happens to be spellable would be the same destruction with a nicer spelling.
///   (`pauseDomain` and `resumeDomain` used to be the other two examples; they were removed from
///   `CommandName` outright once SCR-0008's review moved pause and resume onto
///   `disconnect`/`reconnect`, which are host to system and need no running extension. Removing a
///   case from a persisted vocabulary is normally unsafe — a row carrying it would throw on decode
///   for a whole page — and it was safe here only because nothing has ever enqueued one and the
///   product has no installed base.)
/// - **Each feature acknowledges its own rows.** The drain dispatches and counts; it never writes
///   an acknowledgement itself, because a second place deciding what "done" means for a pin is a
///   second thing to keep in step with `PinEngine`.
public actor CommandDrain {
    /// One feature's half of the queue: the names it owns, and the call that drains them.
    ///
    /// A closure rather than a protocol because the three executors have nothing else in common —
    /// one takes a row, one takes a limit, one takes a limit and returns reports — and inventing a
    /// shared shape for them would be an abstraction over a coincidence.
    public struct Handler: Sendable {
        public let names: Set<CommandName>
        public let drain: @Sendable () async throws -> Void

        public init(names: Set<CommandName>, drain: @escaping @Sendable () async throws -> Void) {
            self.names = names
            self.drain = drain
        }
    }

    /// What one pass did. Enough to tell "nothing was pending" from "something was pending and
    /// this build cannot execute it", which are very different states to be in for a week.
    public struct Outcome: Sendable, Equatable {
        public var rowsSeen = 0
        /// Rows dispatched to a handler. Whether each *succeeded* is the feature's own record.
        public var rowsDispatched = 0
        /// Names no `CommandName` case spells — a newer build's rows. Left pending.
        public var unknownNames: Set<String> = []
        /// Names this build spells but has no executor for. Left pending.
        public var unhandledNames: Set<CommandName> = []
        /// Handlers whose drain threw. The rows stay as that feature left them.
        public var failedHandlers: [String] = []
    }

    private let domainId: String
    private let store: StoreReading
    private let handlers: [Handler]
    private let pageLimit: Int

    public init(
        domainId: String,
        store: StoreReading,
        handlers: [Handler],
        pageLimit: Int = 200
    ) {
        self.domainId = domainId
        self.store = store
        self.handlers = handlers
        self.pageLimit = pageLimit
    }

    /// One pass over the pending rows for this domain.
    ///
    /// The read is `commandRowPage`, whose names arrive as text: a typed read cannot show the
    /// drain a row it does not recognise, and being shown one is the whole point.
    @discardableResult
    public func drainOnce() async -> Outcome {
        var outcome = Outcome()
        let rows: [RawCommand]
        do {
            rows = try store.commandRowPage(
                domainId: domainId,
                states: [.pending],
                after: nil,
                limit: pageLimit
            )
        } catch {
            outcome.failedHandlers.append("read: \(error)")
            return outcome
        }

        outcome.rowsSeen = rows.count
        var due: Set<CommandName> = []
        for row in rows {
            guard let name = CommandName(rawValue: row.name) else {
                outcome.unknownNames.insert(row.name)
                continue
            }
            guard handlers.contains(where: { $0.names.contains(name) }) else {
                outcome.unhandledNames.insert(name)
                continue
            }
            due.insert(name)
            outcome.rowsDispatched += 1
        }

        for handler in handlers where !handler.names.isDisjoint(with: due) {
            do {
                try await handler.drain()
            } catch {
                // One feature's failure never stops another's, for the reason SCR-0004's launch
                // reconciliation isolates per account: the alternative couples two features that
                // share nothing but a table.
                outcome.failedHandlers.append(String(describing: error))
            }
        }
        return outcome
    }
}
