import Foundation
import OSLog

/// R3/R4 — where a bundle's log entries come from.
///
/// A seam rather than a direct `OSLogStore` call, because R4's interesting case is the *failure*:
/// `OSLogStore.local()` "requires permission from the system. The caller must be run by an admin
/// account" (`Store.h:71`), which on a managed or standard-user Mac is most of the time. A test
/// has to be able to produce that failure on demand, and there is no way to make the real store
/// throw it to order.
public protocol DiagnosticsLogSourcing: Sendable {
    /// Entries since `since`, across the subsystems named. Throws only for the whole-store
    /// failure; a subsystem with nothing in it is an empty result, not an error.
    func entries(since: Date, subsystems: [String]) throws -> [DiagnosticsInput.LogEntryInput]
}

/// The result of trying both scopes, so the caller can say what it got rather than just how much.
public struct DiagnosticsLogCollection: Sendable {
    public var entries: [DiagnosticsInput.LogEntryInput]
    /// R4 — `nil` when the system scope was readable. Otherwise the text that goes into
    /// `system-logs-unavailable.txt`.
    public var systemLogsUnavailable: String?

    public init(entries: [DiagnosticsInput.LogEntryInput], systemLogsUnavailable: String? = nil) {
        self.entries = entries
        self.systemLogsUnavailable = systemLogsUnavailable
    }
}

public enum DiagnosticsLogSubsystems {
    /// The two subsystems Scrim writes under: the host app and the File Provider extension.
    public static let scrim = ["scrim.fledgeling.app", "scrim.fledgeling.app.fileprovider"]
    /// What R4 is really after when it asks for system File Provider entries.
    public static let system = ["com.apple.FileProvider", "com.apple.fileprovider"]
}

/// R3/R4 — the collection policy, kept apart from the store so it can be tested against a stub.
///
/// **Two scopes, and the fallback is not a silent one.** The `.system` scope is the only one that
/// can see `fileproviderd` *and* Scrim's extension process; `.currentProcessIdentifier` sees only
/// the calling process, so on a non-admin Mac the bundle carries the host app's own entries and
/// says, in a file of its own, exactly what is missing and how the user can produce it. Missing
/// system logs are never a collection failure (R4).
public struct DiagnosticsLogCollector: Sendable {
    private let systemScope: DiagnosticsLogSourcing
    private let processScope: DiagnosticsLogSourcing

    public init(systemScope: DiagnosticsLogSourcing, processScope: DiagnosticsLogSourcing) {
        self.systemScope = systemScope
        self.processScope = processScope
    }

    public func collect(since: Date) -> DiagnosticsLogCollection {
        let wanted = DiagnosticsLogSubsystems.scrim + DiagnosticsLogSubsystems.system
        do {
            return DiagnosticsLogCollection(
                entries: try systemScope.entries(since: since, subsystems: wanted)
            )
        } catch {
            let entries =
                (try? processScope.entries(since: since, subsystems: DiagnosticsLogSubsystems.scrim))
                ?? []
            return DiagnosticsLogCollection(
                entries: entries,
                systemLogsUnavailable: Self.unavailableText(reason: error)
            )
        }
    }

    /// R4 — the reason, and the command the user can run themselves.
    ///
    /// The command is here rather than a link to Apple's File Provider logging profile because
    /// the profile is out of scope for this feature and the bundle "may reference it in text
    /// only" — a `log show` invocation needs nothing installed and works today.
    static func unavailableText(reason: Error) -> String {
        """
        System log entries are not in this bundle.

        Reading the whole system's unified log needs an administrator account — Apple's own \
        documentation for OSLogStore says so: "Gaining access to the local unified logging system \
        requires permission from the system. The caller must be run by an admin account." This \
        Mac's account could not, so this bundle carries Scrim's own entries and not macOS's side \
        of the conversation.

        This is not a collection failure and nothing else in the bundle is affected.

        To add macOS's side by hand, run this in Terminal on an administrator account and attach \
        what it prints:

            log show --last 24h --info --debug \\
                --predicate 'subsystem BEGINSWITH "com.apple.FileProvider"'

        The underlying reason the read failed: \(String(describing: reason))
        """
    }
}

/// The real `OSLogStore` implementation.
///
/// Nothing branches here for the same reason `FileProviderDomainManager` does not branch: none of
/// it can be covered by `swift test`, so the less that lives here the better.
public struct OSLogStoreSource: DiagnosticsLogSourcing {
    public enum Scope: Sendable {
        /// "the entire system; i.e., all logs" — the only scope that can see `fileproviderd` and
        /// the extension process. Admin only.
        case system
        /// Only the calling process. Never enough on its own, and always available.
        case currentProcess
    }

    private let scope: Scope
    private let limit: Int

    public init(scope: Scope, limit: Int = 20_000) {
        self.scope = scope
        self.limit = limit
    }

    public func entries(since: Date, subsystems: [String]) throws -> [DiagnosticsInput.LogEntryInput] {
        let store: OSLogStore
        switch scope {
        case .system:
            store = try OSLogStore(scope: .system)
        case .currentProcess:
            store = try OSLogStore(scope: .currentProcessIdentifier)
        }

        let position = store.position(date: since)
        var collected: [DiagnosticsInput.LogEntryInput] = []
        for case let entry as OSLogEntryLog in try store.getEntries(at: position) {
            guard subsystems.contains(where: { entry.subsystem.hasPrefix($0) }) else { continue }
            collected.append(
                DiagnosticsInput.LogEntryInput(
                    timestamp: entry.date,
                    subsystem: entry.subsystem,
                    category: entry.category,
                    level: Self.name(of: entry.level),
                    message: entry.composedMessage
                )
            )
            if collected.count >= limit { break }
        }
        return collected
    }

    static func name(of level: OSLogEntryLog.Level) -> String {
        switch level {
        case .undefined: return "undefined"
        case .debug: return "debug"
        case .info: return "info"
        case .notice: return "notice"
        case .error: return "error"
        case .fault: return "fault"
        @unknown default: return "unknown"
        }
    }
}
