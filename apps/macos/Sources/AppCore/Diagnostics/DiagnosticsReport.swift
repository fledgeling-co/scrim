import Foundation
import SyncStore

/// R3 — the diagnostics bundle's payload, as one pure value.
///
/// Every field on it has already crossed `Redaction`. That is why the redaction test can be a
/// test of *this type* rather than of a file on disk: if a secret cannot reach the report, it
/// cannot reach the `.zip`, and the assembly around it (`DiagnosticsBundle`) only serialises and
/// compresses what is here.
///
/// It is `Codable` and carries a `schemaVersion` because a bundle outlives the build that wrote
/// it — a support conversation about a report collected three releases ago needs to know which
/// shape it is reading.
public struct DiagnosticsReport: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var collectedAt: Date
    public var environment: Environment
    public var verboseLogging: VerboseLoggingWindow
    public var domains: [DomainDiagnostics]
    /// The six rows from `menubar-diagnostics.html`, consumed from SCR-0018.
    public var checklist: [ChecklistRow]
    public var logEntries: [LogEntry]
    /// Anything the collection has to say about itself: a truncated log set (A1), system logs
    /// that could not be read (R4). Notes are how a missing thing stays visible rather than
    /// reading as an absence of the thing.
    public var notes: [String]

    public struct Environment: Codable, Equatable, Sendable {
        public var appVersion: String
        public var appBuild: String
        public var extensionVersion: String
        public var extensionBuild: String
        public var osVersion: String

        public init(
            appVersion: String,
            appBuild: String,
            extensionVersion: String,
            extensionBuild: String,
            osVersion: String
        ) {
            self.appVersion = appVersion
            self.appBuild = appBuild
            self.extensionVersion = extensionVersion
            self.extensionBuild = extensionBuild
            self.osVersion = osVersion
        }
    }

    public struct DomainDiagnostics: Codable, Equatable, Sendable {
        public var domainIdentifier: String
        public var displayName: String
        public var isDisconnected: Bool
        public var userEnabled: Bool
        public var hidden: Bool
        public var replicated: Bool
        /// R3 — whether an account row backs this domain. `false` is the stale-location case R23
        /// sweeps for, and seeing it in a bundle is often the whole diagnosis.
        public var hasAccountRow: Bool
        public var itemsEnumerated: Int
        public var pinnedRoots: Int
        public var pendingItems: Int
        public var errors: [ErrorSummary]
        public var conflicts: [ConflictSummary]
        public var anchors: [AnchorSummary]
        /// SCR-0016 clause 20 — the eviction runs, newest first.
        ///
        /// It defaults to empty so a bundle written before this section existed still decodes:
        /// a bundle outlives the build that wrote it, and a support conversation about one
        /// collected three releases ago should not fail to open because a section was added.
        public var evictionRuns: [EvictionRunSummary] = []
    }

    /// SCR-0016 clause 20 — one run, as a bundle may carry it.
    ///
    /// It is the **same row** the surface renders (clause 3), read rather than re-derived: two
    /// writes over one event is how a diagnostics log ends up disagreeing with what the user saw.
    ///
    /// Blocker names are hashed like every other user filename (R7). The reason codes are not:
    /// they come from a closed vocabulary of ours and are the whole diagnostic value here —
    /// "eleven items, all `openElsewhere`" is a support answer, and "eleven items" is not.
    public struct EvictionRunSummary: Codable, Equatable, Sendable {
        public var runId: String
        public var trigger: String
        public var bytesConsidered: Int64
        public var bytesFreed: Int64
        public var itemsEvicted: Int
        public var itemsExamined: Int
        public var passCount: Int
        public var terminationReason: String
        public var startedAt: Date
        public var completedAt: Date?
        /// Reason code → how many blockers carried it.
        public var blockerReasonCounts: [String: Int]
        /// R7 — hashed. Kept at all because a run whose blockers are all one file is a different
        /// diagnosis from one spread across eleven.
        public var blockerNames: [String]
    }

    /// Clause 20's mapping, pulled out of the assembly expression: the whole `DiagnosticsReport`
    /// initializer is one literal and the type-checker gives up on it when a nested `reduce` is
    /// added inline.
    static func evictionSummary(
        _ report: EvictionRunReport,
        redaction: Redaction
    ) -> EvictionRunSummary {
        var counts: [String: Int] = [:]
        for blocker in report.blockers {
            counts[blocker.reason.rawValue, default: 0] += 1
        }
        return EvictionRunSummary(
            runId: report.run.runId,
            trigger: report.run.trigger.rawValue,
            bytesConsidered: report.run.bytesConsidered,
            bytesFreed: report.run.bytesFreed,
            itemsEvicted: report.run.itemsEvicted,
            itemsExamined: report.run.itemsExamined,
            passCount: report.run.passCount,
            terminationReason: report.run.terminationReason.rawValue,
            startedAt: report.run.startedAt,
            completedAt: report.run.completedAt,
            blockerReasonCounts: counts,
            blockerNames: report.blockers.map { redaction.hashedName($0.displayName) }
        )
    }

    /// R3 — errored items counted by class, with the framework code where there is one.
    public struct ErrorSummary: Codable, Equatable, Sendable {
        public var errorClass: String
        public var isFault: Bool
        public var errorCode: Int?
        /// A5 — unredacted on purpose: opaque, and the only handle support has on Drive.
        public var fileId: String?
        /// R7 — hashed. `nil` when the error names no item.
        public var itemName: String?
        public var occurrenceCount: Int
        /// R8 — scanned, and `nil` when the line carried a token shape and was dropped whole.
        public var message: String?
    }

    /// R7 — a conflict is where names matter most to support and where they are most identifying,
    /// so both sides are hashed and both `fileId`s are kept.
    public struct ConflictSummary: Codable, Equatable, Sendable {
        public var localFileId: String
        public var localName: String
        public var remoteFileId: String
        public var remoteName: String
        public var resolution: String
    }

    public struct AnchorSummary: Codable, Equatable, Sendable {
        public var scope: String
        public var isValid: Bool
        public var obtainedAt: Date
    }

    public struct ChecklistRow: Codable, Equatable, Sendable {
        public var title: String
        public var state: String
        public var detail: String?
    }

    public struct LogEntry: Codable, Equatable, Sendable {
        public var timestamp: Date
        public var subsystem: String
        public var category: String
        public var level: String
        public var message: String
    }
}

// MARK: - The raw inputs, before redaction

/// What a collection reads before anything is redacted.
///
/// Kept separate from `DiagnosticsReport` so the two cannot be confused: this type holds real
/// names and real log text, that one holds what may leave the machine. A function from one to the
/// other is a boundary a reviewer can point at; a struct that is mutated in place is not.
public struct DiagnosticsInput: Sendable {
    public var collectedAt: Date
    public var environment: DiagnosticsReport.Environment
    public var verboseLogging: VerboseLoggingWindow
    public var domains: [DomainInput]
    public var checklist: [ChecklistRowInput]
    public var logEntries: [LogEntryInput]
    public var notes: [String]

    public init(
        collectedAt: Date,
        environment: DiagnosticsReport.Environment,
        verboseLogging: VerboseLoggingWindow,
        domains: [DomainInput] = [],
        checklist: [ChecklistRowInput] = [],
        logEntries: [LogEntryInput] = [],
        notes: [String] = []
    ) {
        self.collectedAt = collectedAt
        self.environment = environment
        self.verboseLogging = verboseLogging
        self.domains = domains
        self.checklist = checklist
        self.logEntries = logEntries
        self.notes = notes
    }

    public struct DomainInput: Sendable {
        public var snapshot: DomainSnapshot
        public var hasAccountRow: Bool
        public var itemsEnumerated: Int
        public var pinnedRoots: Int
        public var pendingItems: Int
        public var errors: [ErrorInput]
        public var conflicts: [ConflictInput]
        public var anchors: [AnchorInput]
        /// SCR-0016 clause 20 — the run rows, straight from the store. They cross `Redaction` on
        /// the way out like everything else; nothing is pre-hashed here.
        public var evictionRuns: [EvictionRunReport]

        public init(
            snapshot: DomainSnapshot,
            hasAccountRow: Bool,
            itemsEnumerated: Int = 0,
            pinnedRoots: Int = 0,
            pendingItems: Int = 0,
            errors: [ErrorInput] = [],
            conflicts: [ConflictInput] = [],
            anchors: [AnchorInput] = [],
            evictionRuns: [EvictionRunReport] = []
        ) {
            self.snapshot = snapshot
            self.hasAccountRow = hasAccountRow
            self.itemsEnumerated = itemsEnumerated
            self.pinnedRoots = pinnedRoots
            self.pendingItems = pendingItems
            self.errors = errors
            self.conflicts = conflicts
            self.anchors = anchors
            self.evictionRuns = evictionRuns
        }
    }

    public struct ErrorInput: Sendable {
        public var errorClass: String
        public var isFault: Bool
        public var errorCode: Int?
        public var fileId: String?
        public var itemName: String?
        public var occurrenceCount: Int
        public var message: String

        public init(
            errorClass: String,
            isFault: Bool,
            errorCode: Int? = nil,
            fileId: String? = nil,
            itemName: String? = nil,
            occurrenceCount: Int = 1,
            message: String
        ) {
            self.errorClass = errorClass
            self.isFault = isFault
            self.errorCode = errorCode
            self.fileId = fileId
            self.itemName = itemName
            self.occurrenceCount = occurrenceCount
            self.message = message
        }
    }

    public struct ConflictInput: Sendable {
        public var localFileId: String
        public var localDisplayName: String
        public var remoteFileId: String
        public var remoteDisplayName: String
        public var resolution: String

        public init(
            localFileId: String,
            localDisplayName: String,
            remoteFileId: String,
            remoteDisplayName: String,
            resolution: String
        ) {
            self.localFileId = localFileId
            self.localDisplayName = localDisplayName
            self.remoteFileId = remoteFileId
            self.remoteDisplayName = remoteDisplayName
            self.resolution = resolution
        }
    }

    public struct AnchorInput: Sendable {
        public var scope: String
        public var isValid: Bool
        public var obtainedAt: Date

        public init(scope: String, isValid: Bool, obtainedAt: Date) {
            self.scope = scope
            self.isValid = isValid
            self.obtainedAt = obtainedAt
        }
    }

    /// SCR-0018 owns the checklist itself; this feature consumes a row (spec Out of scope).
    public struct ChecklistRowInput: Sendable {
        public var title: String
        public var state: String
        public var detail: String?

        public init(title: String, state: String, detail: String? = nil) {
            self.title = title
            self.state = state
            self.detail = detail
        }
    }

    public struct LogEntryInput: Sendable {
        public var timestamp: Date
        public var subsystem: String
        public var category: String
        public var level: String
        public var message: String

        public init(
            timestamp: Date,
            subsystem: String,
            category: String,
            level: String,
            message: String
        ) {
            self.timestamp = timestamp
            self.subsystem = subsystem
            self.category = category
            self.level = level
            self.message = message
        }
    }
}

extension DiagnosticsReport {
    /// The one function that turns what was read into what may leave the machine.
    ///
    /// Two properties are load-bearing:
    ///
    /// - **A log entry whose message carries a token shape is dropped entirely**, not included
    ///   with a masked message (R8). The entry's timestamp and subsystem would otherwise remain
    ///   as a record that something was there.
    /// - **Every free-text value goes through `Redaction.scannedText`**, including error messages
    ///   and checklist detail lines, because any of them can be built by interpolation.
    public static func build(from input: DiagnosticsInput, redaction: Redaction) -> DiagnosticsReport {
        var notes = input.notes
        var droppedEntries = 0

        var entries: [LogEntry] = []
        for entry in input.logEntries {
            guard let message = redaction.scannedText(entry.message) else {
                droppedEntries += 1
                continue
            }
            entries.append(
                LogEntry(
                    timestamp: entry.timestamp,
                    subsystem: entry.subsystem,
                    category: entry.category,
                    level: entry.level,
                    message: message
                )
            )
        }
        if droppedEntries > 0 {
            notes.append(
                "\(droppedEntries) log entries were dropped because their text matched a "
                    + "credential shape. This is the redaction working, not a collection failure."
            )
        }

        return DiagnosticsReport(
            schemaVersion: currentSchemaVersion,
            collectedAt: input.collectedAt,
            environment: input.environment,
            verboseLogging: input.verboseLogging,
            domains: input.domains.map { domain in
                DomainDiagnostics(
                    domainIdentifier: domain.snapshot.identifier.rawValue,
                    displayName: domain.snapshot.displayName,
                    isDisconnected: domain.snapshot.isDisconnected,
                    userEnabled: domain.snapshot.userEnabled,
                    hidden: domain.snapshot.hidden,
                    replicated: domain.snapshot.replicated,
                    hasAccountRow: domain.hasAccountRow,
                    itemsEnumerated: domain.itemsEnumerated,
                    pinnedRoots: domain.pinnedRoots,
                    pendingItems: domain.pendingItems,
                    errors: domain.errors.map { error in
                        ErrorSummary(
                            errorClass: error.errorClass,
                            isFault: error.isFault,
                            errorCode: error.errorCode,
                            fileId: error.fileId,
                            itemName: error.itemName.map(redaction.hashedName),
                            occurrenceCount: error.occurrenceCount,
                            message: redaction.scannedText(error.message)
                        )
                    },
                    conflicts: domain.conflicts.map { conflict in
                        ConflictSummary(
                            localFileId: conflict.localFileId,
                            localName: redaction.hashedName(conflict.localDisplayName),
                            remoteFileId: conflict.remoteFileId,
                            remoteName: redaction.hashedName(conflict.remoteDisplayName),
                            resolution: conflict.resolution
                        )
                    },
                    anchors: domain.anchors.map {
                        AnchorSummary(scope: $0.scope, isValid: $0.isValid, obtainedAt: $0.obtainedAt)
                    },
                    evictionRuns: domain.evictionRuns.map {
                        evictionSummary($0, redaction: redaction)
                    }
                )
            },
            checklist: input.checklist.map { row in
                ChecklistRow(
                    title: row.title,
                    state: row.state,
                    detail: row.detail.flatMap(redaction.scannedText)
                )
            },
            logEntries: entries,
            notes: notes.compactMap(redaction.scannedText)
        )
    }

    /// Stable, human-readable JSON. Sorted keys because a support engineer diffs two bundles by
    /// eye, and pretty-printed for the same reason.
    public func serialized() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}
