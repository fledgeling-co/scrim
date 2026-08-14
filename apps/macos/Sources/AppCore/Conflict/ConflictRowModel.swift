import Foundation
import SyncStore

/// Clause 16 — one open conflict as a menu-bar row, per `menubar-conflicts.html`.
///
/// Pure. It carries copy **keys** and structured values, never sentences: the words live in
/// `Localizable.xcstrings` so AC12's lint has an artefact to check, per SCR-0008's rule.
public struct ConflictRow: Equatable, Sendable, Identifiable {
    /// How the row is drawn. The closed-by-deletion variant is clause 20a: a record that closed
    /// without the user acting stays visible until it has been rendered once.
    public enum Kind: Equatable, Sendable {
        case open
        case closedByDeletion
    }

    public let id: Int64
    /// The **original** — `remote_display_name`. The column names read backwards; this is the file
    /// the user was already working with, and the one clause 15 badges.
    public let originalName: String
    /// The conflict copy — `local_display_name`, drawn in the mono face.
    public let conflictCopyName: String
    public let kind: Kind
    public let cause: ConflictCause
    /// Clause 20 — either side in the trash. The record stays open and says so.
    public let isEitherSideTrashed: Bool
    public let localModifiedAt: Date?
    public let remoteModifiedAt: Date?

    public init(
        id: Int64,
        originalName: String,
        conflictCopyName: String,
        kind: Kind,
        cause: ConflictCause,
        isEitherSideTrashed: Bool,
        localModifiedAt: Date?,
        remoteModifiedAt: Date?
    ) {
        self.id = id
        self.originalName = originalName
        self.conflictCopyName = conflictCopyName
        self.kind = kind
        self.cause = cause
        self.isEitherSideTrashed = isEitherSideTrashed
        self.localModifiedAt = localModifiedAt
        self.remoteModifiedAt = remoteModifiedAt
    }

    /// The three actions the mock draws, in its order. A closed row offers none: there is nothing
    /// left to resolve, and offering `Keep mine` on a record whose other file is gone would be a
    /// button that cannot do what it says.
    public var actions: [ConflictAction] {
        kind == .open ? ConflictAction.allCases : []
    }
}

/// Clause 17. `Compare` reveals both files in Finder — not a diff viewer (A1, settled: not in this
/// release). `Keep mine` swaps the two Drive names. `Keep theirs` closes the record and changes
/// nothing.
///
/// **None of the three deletes, trashes or overwrites either file** (clause 18). The store cannot
/// express a discarded side, and neither can this enum.
public enum ConflictAction: String, CaseIterable, Sendable {
    case compare
    case keepMine
    case keepTheirs

    /// The two that are commands the extension executes. `HostStoring` vends `enqueue(_:)` and no
    /// sync-state write, and `ExtensionStoring` is the sole writer of conflict rows, so the menu
    /// bar records intent rather than resolving anything itself.
    public var commandName: CommandName? {
        switch self {
        case .compare: return nil
        case .keepMine: return .keepMine
        case .keepTheirs: return .keepTheirs
        }
    }
}

public enum ConflictRowModel {
    /// Open records first, then the clause-20a closures still awaiting their one showing.
    public static func rows(open: [Conflict], closedUnacknowledged: [Conflict]) -> [ConflictRow] {
        open.compactMap { row($0, kind: .open) }
            + closedUnacknowledged.compactMap { row($0, kind: .closedByDeletion) }
    }

    static func row(_ conflict: Conflict, kind: ConflictRow.Kind) -> ConflictRow? {
        guard let id = conflict.id else { return nil }
        return ConflictRow(
            id: id,
            originalName: conflict.remoteDisplayName,
            conflictCopyName: conflict.localDisplayName,
            kind: kind,
            cause: conflict.cause,
            isEitherSideTrashed: conflict.isLocalTrashed || conflict.isRemoteTrashed,
            localModifiedAt: conflict.localModifiedAt,
            remoteModifiedAt: conflict.remoteModifiedAt
        )
    }

    /// The command a row's action enqueues, with the record id as its payload. JSON built by hand
    /// because the payload is two fields and never carries anything from a file (R16).
    public static func command(
        for action: ConflictAction,
        row: ConflictRow,
        domainId: String
    ) -> Command? {
        guard let name = action.commandName else { return nil }
        return Command(
            domainId: domainId,
            name: name,
            payload: "{\"conflictId\":\(row.id)}"
        )
    }

    /// Reads the record id back out of a command payload. Returns nil rather than throwing on
    /// anything unexpected: an unreadable payload is a command the extension declines, not a crash
    /// in the extension's own process.
    public static func conflictId(fromPayload payload: String) -> Int64? {
        guard
            let data = payload.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let value = object["conflictId"] as? NSNumber
        else { return nil }
        return value.int64Value
    }
}
