#if SCRIM_PIN_SPIKE

    import Foundation

    /// The closed state set for one corpus item, and the transitions that are legal between them.
    ///
    /// A type rather than a `String` column because the kill test (R12/AC8) rests on "terminal
    /// before the kill is still terminal afterwards", and "terminal" has to mean one thing. An open
    /// string set lets a resume invent a state that is neither pending nor terminal, and AC8 then
    /// passes because nothing regressed to a state the query knew to look for.
    public enum SpikeItemState: String, Codable, Sendable, CaseIterable {
        /// Known, not yet claimed by a worker.
        case pending
        /// Claimed by a worker; a download has been requested or is in flight.
        case inFlight
        /// Materialized, witnessed by the system. Terminal.
        case materialized
        /// Workspace-native (R10) — no `md5Checksum`, no `sha256Checksum`, no `headRevisionId`.
        /// Terminal, and counted separately from a failure: it is a fact about the file, not about
        /// the arm.
        case skippedWorkspaceNative
        /// Gave up after the run's retry budget. Terminal, and reported — never silently dropped.
        case errored

        /// R12/AC8's definition, in one place.
        public var isTerminal: Bool {
            switch self {
            case .materialized, .skippedWorkspaceNative, .errored: return true
            case .pending, .inFlight: return false
            }
        }

        /// Legal successors. Nothing leaves a terminal state — a resume that "retries" a
        /// materialized item is the duplicate transfer R12 counts, so the state machine refuses it
        /// rather than leaving it to a caller's discipline.
        public var successors: Set<SpikeItemState> {
            switch self {
            case .pending: return [.inFlight, .skippedWorkspaceNative, .errored]
            case .inFlight: return [.materialized, .errored, .pending]
            case .materialized, .skippedWorkspaceNative, .errored: return []
            }
        }

        public func canTransition(to next: SpikeItemState) -> Bool {
            successors.contains(next)
        }
    }

    /// One item's row in the spike's own store.
    public struct SpikeItemRecord: Codable, Sendable, Equatable {
        public var identifier: String
        public var parentIdentifier: String?
        public var isFolder: Bool
        public var byteSize: Int64
        public var state: SpikeItemState
        /// Drive's content version for the row, as last recorded. Half of R12's duplicate key.
        public var contentVersion: String?
        public var updatedAt: Date

        public init(
            identifier: String,
            parentIdentifier: String? = nil,
            isFolder: Bool = false,
            byteSize: Int64 = 0,
            state: SpikeItemState = .pending,
            contentVersion: String? = nil,
            updatedAt: Date = Date()
        ) {
            self.identifier = identifier
            self.parentIdentifier = parentIdentifier
            self.isFolder = isFolder
            self.byteSize = byteSize
            self.state = state
            self.contentVersion = contentVersion
            self.updatedAt = updatedAt
        }
    }

    public enum SpikeStateError: Error, Equatable, CustomStringConvertible {
        case illegalTransition(identifier: String, from: SpikeItemState, to: SpikeItemState)

        public var description: String {
            switch self {
            case .illegalTransition(let identifier, let from, let to):
                return "\(identifier): \(from.rawValue) → \(to.rawValue) is not a legal transition"
            }
        }
    }

#endif
