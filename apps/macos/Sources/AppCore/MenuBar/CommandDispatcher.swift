import Foundation
import SyncStore

/// What the host may ask the extension to do (clause 11).
///
/// Pause and resume are **not** here: they are `disconnect`/`reconnect` on the domain's manager and
/// need no running extension. Everything in this enum is durable intent, written to SCR-0001's
/// `commands` table — the only write the host role can perform at all (SCR-0001 R4 enforces it at
/// compile time) — and executed when the extension next runs (R13).
public enum HostIntent: Equatable, Sendable {
    case pinRoot(fileID: String)
    case unpinRoot(fileID: String)
    case cancelTransfer(transferID: Int64)
    case retryTransfer(transferID: Int64)
    /// SCR-0017 clause 17 — swap the two Drive names and close the record.
    ///
    /// A command, not a host-side write, and not for convenience: `HostStoring` vends `enqueue(_:)`
    /// and no sync-state write at all, and `ExtensionStoring` is the sole writer of conflict rows.
    /// The menu bar records the intent; the extension performs the renames.
    case keepMine(conflictID: Int64)
    /// Clause 17 — close the record, change no names.
    case keepTheirs(conflictID: Int64)

    public var commandName: CommandName {
        switch self {
        case .pinRoot: return .pinRoot
        case .unpinRoot: return .unpinRoot
        case .cancelTransfer: return .cancelTransfer
        case .retryTransfer: return .retryTransfer
        case .keepMine: return .keepMine
        case .keepTheirs: return .keepTheirs
        }
    }

    /// JSON, and never credential material (SCR-0001 R16).
    public var payload: String {
        switch self {
        case let .pinRoot(fileID), let .unpinRoot(fileID):
            return "{\"fileId\":\(Self.quote(fileID))}"
        case let .cancelTransfer(id), let .retryTransfer(id):
            return "{\"transferId\":\(id)}"
        case let .keepMine(id), let .keepTheirs(id):
            return "{\"conflictId\":\(id)}"
        }
    }

    private static func quote(_ value: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [value], options: [])
        guard let data, let text = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(text.dropFirst().dropLast())
    }
}

/// How the wake attempt went. It never changes whether the intent was accepted.
public enum ExtensionWakeState: Equatable, Sendable {
    case notAttempted
    case woken
    /// The extension is not running or did not answer inside the configured timeout. Clause 11:
    /// the row is queued and the UI shows accepted intent, never "timed out, please retry" —
    /// which would silently drop the intent and take SCR-0016's Free Up Space down with it.
    case unreachable(String)
}

/// The row was written. That is the whole promise, and it is a promise the host can keep with the
/// extension not running.
public struct CommandAcceptance: Equatable, Sendable {
    public let commandID: Int64?
    public let name: CommandName
    public let domainID: String
    public let wake: ExtensionWakeState

    public init(
        commandID: Int64?,
        name: CommandName,
        domainID: String,
        wake: ExtensionWakeState = .notAttempted
    ) {
        self.commandID = commandID
        self.name = name
        self.domainID = domainID
        self.wake = wake
    }

    /// There is no failure branch here on purpose. A written row *is* the accepted intent.
    public var isAccepted: Bool { commandID != nil }
}

/// Clause 11's host-legal half: pin, unpin, cancel, retry.
///
/// Exactly one row per intent, and no `getService` anywhere in this feature — a source scan asserts
/// that rather than trusting it.
public struct CommandDispatcher {
    private let store: HostStoring
    private let waker: ExtensionWaking

    public init(store: HostStoring, waker: ExtensionWaking = NoOpExtensionWaker()) {
        self.store = store
        self.waker = waker
    }

    /// Writes the durable row. This is the load-bearing call; everything else is optional.
    @discardableResult
    public func dispatch(_ intent: HostIntent, domainID: String) throws -> CommandAcceptance {
        let command = try store.enqueue(
            Command(domainId: domainID, name: intent.commandName, payload: intent.payload)
        )
        return CommandAcceptance(
            commandID: command.id,
            name: intent.commandName,
            domainID: domainID
        )
    }

    /// Writes the row, then nudges the extension. A wake that times out or fails is recorded on the
    /// acceptance and changes nothing about it.
    public func dispatchAndWake(
        _ intent: HostIntent,
        domainID: String
    ) async throws -> CommandAcceptance {
        let acceptance = try dispatch(intent, domainID: domainID)
        do {
            try await waker.wake(domainID: domainID)
            return CommandAcceptance(
                commandID: acceptance.commandID,
                name: acceptance.name,
                domainID: domainID,
                wake: .woken
            )
        } catch {
            return CommandAcceptance(
                commandID: acceptance.commandID,
                name: acceptance.name,
                domainID: domainID,
                wake: .unreachable(String(describing: error))
            )
        }
    }
}
