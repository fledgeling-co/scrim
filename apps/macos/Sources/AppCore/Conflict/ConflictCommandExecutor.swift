import Foundation
import SyncStore

/// Clause 17's extension half — the two commands the menu bar can only record.
///
/// **Nothing here deletes, trashes or overwrites either file** (clause 18). `Keep theirs` closes the
/// record and changes no names; `Keep mine` runs the three-rename plan and closes the record only if
/// all three land. Closing a record removes the record and the needs-attention state, and that is
/// all it removes.
///
/// It executes a command it is handed. **Scheduling — when the extension drains the queue — is not
/// built here**, because nothing in this repo drains it yet; SCR-0015 and SCR-0016 own that loop.
/// This is the unit that loop will call, and it is fully testable without one.
public struct ConflictCommandExecutor: Sendable {
    public enum Result: Equatable, Sendable {
        case resolved
        /// The payload named no record, or the record is already closed. Acknowledged rather than
        /// retried: a command for a conflict that no longer exists will never succeed.
        case noSuchConflict
        case failed(String)
    }

    private let domainId: String
    private let store: ExtensionStoring
    private let records: ConflictRecordWriting
    private let drive: DriveWriting
    private let clock: DateProviding

    public init(
        domainId: String,
        store: ExtensionStoring,
        records: ConflictRecordWriting,
        drive: DriveWriting,
        clock: DateProviding = SystemClock()
    ) {
        self.domainId = domainId
        self.store = store
        self.records = records
        self.drive = drive
        self.clock = clock
    }

    /// Whether this executor handles a command at all. A drainer asks before claiming.
    public static func handles(_ name: CommandName) -> Bool {
        name == .keepMine || name == .keepTheirs
    }

    public func execute(_ command: Command) async -> Result {
        guard Self.handles(command.name) else { return .failed("not a conflict command") }
        guard
            let conflictId = ConflictRowModel.conflictId(fromPayload: command.payload),
            let record = try? openRecord(id: conflictId)
        else { return .noSuchConflict }

        switch command.name {
        case .keepTheirs:
            // The record closes and **nothing else happens**. Both files keep their names and both
            // still exist; the user deletes one if they want to (DESIGN.md).
            do {
                try records.close(id: conflictId, resolution: .userResolved, at: clock.now())
                return .resolved
            } catch {
                return .failed(String(describing: error))
            }
        case .keepMine:
            let plan = KeepMineSwap.plan(
                conflictCopyFileId: record.localFileId,
                conflictName: record.localDisplayName,
                originalFileId: record.remoteFileId,
                originalName: record.remoteDisplayName,
                temporaryName: KeepMineSwap.temporaryName(
                    for: record.remoteDisplayName,
                    token: UUID().uuidString
                )
            )
            let executor = KeepMineSwapExecutor(drive: drive, records: records)
            switch await executor.run(plan: plan, conflictId: conflictId, now: clock.now()) {
            case .swapped:
                return .resolved
            case let .failed(atStep, reached):
                // R5 — the record is **reopened**, not closed, and the journal names the step it
                // reached, so a partially-applied swap is describable rather than merely broken.
                return .failed("the rename sequence stopped at step \(atStep) (\(reached?.rawValue ?? "none"))")
            }
        default:
            return .failed("not a conflict command")
        }
    }

    /// Acknowledges the command row, whatever the outcome. A command that can never succeed is not
    /// left pending forever; the failure travels on the acknowledgement text.
    public func acknowledge(_ command: Command, result: Result) {
        guard let id = command.id else { return }
        switch result {
        case .resolved:
            try? store.acknowledgeCommand(id: id, state: .acknowledged, acknowledgement: nil)
        case .noSuchConflict:
            try? store.acknowledgeCommand(
                id: id,
                state: .acknowledged,
                acknowledgement: "the conflict record no longer exists"
            )
        case let .failed(reason):
            try? store.acknowledgeCommand(id: id, state: .failed, acknowledgement: reason)
        }
    }

    private func openRecord(id: Int64) throws -> Conflict? {
        try store.openConflictPage(domainId: domainId, after: nil, limit: 200)
            .first { $0.id == id }
    }
}
