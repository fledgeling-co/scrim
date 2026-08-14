import Foundation
import SyncStore

/// The per-row state vocabulary (clauses 7, 14, 15).
///
/// There is deliberately **no `paused` case**. Pause is `disconnect(reason:)` and there is no local
/// paused flag gating transfers (clause 9), so a system pause leaves queue rows where they are with
/// their confirmed offset — which is what `menubar-popover-paused.html` draws as
/// `Waiting · 22% done`, and the answer to SCR-0007 OQ3.
public enum TransferRowState: Equatable, Sendable {
    /// Queued and not started. `percentComplete` is non-nil only for a row that already moved
    /// bytes; a queued row with nothing transferred renders the bare mono state.
    case waiting(percentComplete: Int?)
    case active(percentComplete: Int?)
    case complete
    case failed
    case cancelled
}

/// One transfer as the popover and the transfers window render it.
///
/// Rows come from **the shared store's transfer queue**, never from the pending set: an item joins
/// the pending set only once the change is over a second old and still unsynced, and a newly created
/// local file is excluded outright, so a queue built on it renders empty mid-upload.
public struct TransferRow: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let domainID: String
    public let fileID: String
    public let name: String
    public let direction: TransferDirection
    public let state: TransferRowState
    public let bytesTransferred: Int64
    public let totalBytes: Int64?

    public init(
        id: Int64,
        domainID: String,
        fileID: String,
        name: String,
        direction: TransferDirection,
        state: TransferRowState,
        bytesTransferred: Int64,
        totalBytes: Int64?
    ) {
        self.id = id
        self.domainID = domainID
        self.fileID = fileID
        self.name = name
        self.direction = direction
        self.state = state
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
    }

    public var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(bytesTransferred) / Double(totalBytes)))
    }

    public var percentComplete: Int? {
        switch state {
        case let .waiting(percent), let .active(percent): return percent
        case .complete: return 100
        case .failed, .cancelled: return nil
        }
    }
}

/// A failed row, with its reason made structurally non-optional (clause 16, AC15).
///
/// A failed row that reads only "Failed" sends the user to a support forum, so the type refuses to
/// be constructed without the text. SCR-0018 owns what that text says; this feature owns that there
/// is always some.
public struct FailedTransferRow: Equatable, Sendable, Identifiable {
    public let row: TransferRow
    public let reason: String

    public var id: Int64 { row.id }

    public init(row: TransferRow, reason: String) {
        self.row = row
        self.reason = reason
    }
}

/// Where a failed row's reason comes from. Non-optional by design: an empty reason is
/// unrepresentable at the row, so the decision about a missing one is made here, at a named seam,
/// rather than by a view rendering the empty string.
public protocol TransferFailureReasoning: Sendable {
    func reason(for transfer: Transfer) -> String
}

/// The shipping resolver: `Transfer` carries no reason column, so the text is the store's own error
/// message joined on `(domain_id, file_id)`. Settle the join with SCR-0018 before this ships to a
/// user — until then the fallback is what a row without a matching error row says.
public struct StoreMessageFailureReasoning: TransferFailureReasoning {
    private let messages: @Sendable (String, String) -> String?
    private let fallback: String

    /// - Parameters:
    ///   - fallback: supplied by `AppUI` from the String Catalog (clause 27); `AppCore` holds no
    ///     user-facing literals.
    public init(
        fallback: String,
        messages: @escaping @Sendable (_ domainID: String, _ fileID: String) -> String?
    ) {
        self.fallback = fallback
        self.messages = messages
    }

    public func reason(for transfer: Transfer) -> String {
        let message = messages(transfer.domainId, transfer.fileId)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let message, !message.isEmpty else { return fallback }
        return message
    }
}

/// `Transfer` rows in, view rows out (clause 26 — row-state mapping lives in `AppCore`).
public enum TransferRowMapping {
    /// SCR-0001 names the queued state `pending`; the spec and the mocks call it `queued`. The
    /// mapping is stated here rather than assumed at four call sites.
    public static func row(
        for transfer: Transfer,
        name: String
    ) -> TransferRow? {
        guard let id = transfer.id else { return nil }
        return TransferRow(
            id: id,
            domainID: transfer.domainId,
            fileID: transfer.fileId,
            name: name,
            direction: transfer.direction,
            state: state(for: transfer),
            bytesTransferred: transfer.bytesTransferred,
            totalBytes: transfer.totalBytes
        )
    }

    public static func state(for transfer: Transfer) -> TransferRowState {
        let percent = percentComplete(for: transfer)
        switch transfer.state {
        case .pending: return .waiting(percentComplete: percent)
        case .inFlight: return .active(percentComplete: percent)
        case .completed: return .complete
        case .failed: return .failed
        case .cancelled: return .cancelled
        }
    }

    /// Only a row that has actually moved bytes carries a figure. A queued row with zero bytes
    /// transferred renders the bare state (AC4).
    private static func percentComplete(for transfer: Transfer) -> Int? {
        guard transfer.bytesTransferred > 0,
            let total = transfer.totalBytes,
            total > 0
        else { return nil }
        let fraction = min(1, Double(transfer.bytesTransferred) / Double(total))
        return Int((fraction * 100).rounded())
    }
}

/// The four groups `menubar-transfers-expanded.html` draws.
public struct TransferGroups: Equatable, Sendable {
    public let downloading: [TransferRow]
    public let uploading: [TransferRow]
    public let needsAttention: [FailedTransferRow]
    public let done: [TransferRow]

    public init(
        downloading: [TransferRow],
        uploading: [TransferRow],
        needsAttention: [FailedTransferRow],
        done: [TransferRow]
    ) {
        self.downloading = downloading
        self.uploading = uploading
        self.needsAttention = needsAttention
        self.done = done
    }

    public static func group(
        rows: [TransferRow],
        reasons: (TransferRow) -> String
    ) -> TransferGroups {
        var downloading: [TransferRow] = []
        var uploading: [TransferRow] = []
        var attention: [FailedTransferRow] = []
        var done: [TransferRow] = []
        for row in rows {
            switch row.state {
            case .failed:
                attention.append(FailedTransferRow(row: row, reason: reasons(row)))
            case .complete, .cancelled:
                done.append(row)
            case .active, .waiting:
                if row.direction == .download {
                    downloading.append(row)
                } else {
                    uploading.append(row)
                }
            }
        }
        return TransferGroups(
            downloading: downloading,
            uploading: uploading,
            needsAttention: attention,
            done: done
        )
    }
}
