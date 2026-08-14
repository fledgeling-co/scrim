import Foundation
import SyncStore

/// The six preconditions the checklist names (clause 24, `menubar-diagnostics.html`).
///
/// Sync is several things in a row and users only ever see the last one fail; naming the stages is
/// what turns "it's not working" into a row with a cause beside it.
public enum ChecklistRow: String, CaseIterable, Equatable, Hashable, Sendable {
    case signedIn
    case finderLocationMounted
    case readingChangesFromDrive
    case applyingToThisMac
    case driveStorageAvailable
    case diskSpaceAvailable
}

/// Clause 24's state vocabulary, plus the one clause 26 requires.
public enum ChecklistState: String, CaseIterable, Equatable, Hashable, Sendable {
    case ok
    case inProgress
    case waiting
    case failed
    /// Clause 26 — the extension is not running, so this row's state was never read. The checklist
    /// degrades to this rather than blocking; a diagnostics panel that hangs is worse than one
    /// that admits what it does not know.
    case unknown
}

/// One rendered row: its state, its mono detail value, and — when it failed — the cause.
public struct ChecklistEntry: Equatable, Sendable, Identifiable {
    public let row: ChecklistRow
    public let state: ChecklistState
    /// The mono value on the right of the row. `nil` renders nothing rather than a fabricated one.
    public let detail: String?
    /// Clause 25 — the cause a failed row maps to, and it is **the classifier's**, so a row and
    /// the grouped entry above it can never disagree.
    public let cause: Cause?

    public var id: String { row.rawValue }

    public init(row: ChecklistRow, state: ChecklistState, detail: String?, cause: Cause?) {
        self.row = row
        self.state = state
        self.detail = detail
        self.cause = cause
    }
}

/// Everything the checklist reads, and it is all stored state (clause 26).
///
/// Every field is optional, and `nil` means "not read" rather than "false" — which is what makes
/// the extension-not-running path a row of `unknown` rather than a row of confident failures.
public struct ChecklistInput: Equatable, Sendable {
    public var isSignedIn: Bool?
    public var domainIsMounted: Bool?
    /// The page the enumerator has reached, and how many it knows about. Present while a scan is
    /// running.
    public var enumerationPage: (page: Int, of: Int)?
    public var isApplyingChanges: Bool?
    public var hasQueuedWork: Bool?
    public var quota: DriveQuotaSnapshot?
    public var localFreeBytes: Int64?
    /// Causes currently classified for this domain. A cause present here fails its row, which is
    /// the mechanism behind clause 25 rather than a parallel rule.
    public var causes: Set<Cause>

    public init(
        isSignedIn: Bool? = nil,
        domainIsMounted: Bool? = nil,
        enumerationPage: (page: Int, of: Int)? = nil,
        isApplyingChanges: Bool? = nil,
        hasQueuedWork: Bool? = nil,
        quota: DriveQuotaSnapshot? = nil,
        localFreeBytes: Int64? = nil,
        causes: Set<Cause> = []
    ) {
        self.isSignedIn = isSignedIn
        self.domainIsMounted = domainIsMounted
        self.enumerationPage = enumerationPage
        self.isApplyingChanges = isApplyingChanges
        self.hasQueuedWork = hasQueuedWork
        self.quota = quota
        self.localFreeBytes = localFreeBytes
        self.causes = causes
    }

    public static func == (lhs: ChecklistInput, rhs: ChecklistInput) -> Bool {
        lhs.isSignedIn == rhs.isSignedIn && lhs.domainIsMounted == rhs.domainIsMounted
            && lhs.enumerationPage?.page == rhs.enumerationPage?.page
            && lhs.enumerationPage?.of == rhs.enumerationPage?.of
            && lhs.isApplyingChanges == rhs.isApplyingChanges
            && lhs.hasQueuedWork == rhs.hasQueuedWork && lhs.quota == rhs.quota
            && lhs.localFreeBytes == rhs.localFreeBytes && lhs.causes == rhs.causes
    }

    /// Clause 26 — what the host renders when it could read nothing at all.
    public static let unread = ChecklistInput()
}

/// Builds the checklist from stored state alone (clauses 24, 25, 26).
public enum SyncChecklist {
    public static func entries(for input: ChecklistInput) -> [ChecklistEntry] {
        ChecklistRow.allCases.map { entry(row: $0, input: input) }
    }

    /// Clause 25's guarantee, stated as a function: the cause a failed row carries.
    ///
    /// A row fails **because** a cause is present, so there is one source for both and no way for
    /// the row and the grouped entry above it to name different things.
    public static func cause(failing row: ChecklistRow, in causes: Set<Cause>) -> Cause? {
        switch row {
        case .signedIn:
            return causes.contains(.signedOut) ? .signedOut : nil
        case .finderLocationMounted:
            return nil
        case .readingChangesFromDrive, .applyingToThisMac:
            // Both stages stall on the same two conditions, and neither is a fault.
            if causes.contains(.offline) { return .offline }
            if causes.contains(.rateLimited) { return .rateLimited }
            return nil
        case .driveStorageAvailable:
            return causes.contains(.driveFull) ? .driveFull : nil
        case .diskSpaceAvailable:
            if causes.contains(.localDiskPressure(.writeFailed)) {
                return .localDiskPressure(.writeFailed)
            }
            return causes.contains(.localDiskPressure(.automaticEviction))
                ? .localDiskPressure(.automaticEviction) : nil
        }
    }

    private static func entry(row: ChecklistRow, input: ChecklistInput) -> ChecklistEntry {
        if let cause = cause(failing: row, in: input.causes) {
            return ChecklistEntry(row: row, state: .failed, detail: nil, cause: cause)
        }

        switch row {
        case .signedIn:
            return state(input.isSignedIn, row: row, detail: nil)
        case .finderLocationMounted:
            return state(input.domainIsMounted, row: row, detail: nil)
        case .readingChangesFromDrive:
            guard let page = input.enumerationPage else {
                return ChecklistEntry(row: row, state: .unknown, detail: nil, cause: nil)
            }
            return ChecklistEntry(
                row: row,
                state: page.page >= page.of ? .ok : .inProgress,
                detail: "\(page.page)/\(page.of)",
                cause: nil
            )
        case .applyingToThisMac:
            guard let applying = input.isApplyingChanges else {
                return ChecklistEntry(row: row, state: .unknown, detail: nil, cause: nil)
            }
            if applying { return ChecklistEntry(row: row, state: .inProgress, detail: nil, cause: nil) }
            return ChecklistEntry(
                row: row,
                state: (input.hasQueuedWork ?? false) ? .waiting : .ok,
                detail: nil,
                cause: nil
            )
        case .driveStorageAvailable:
            guard let quota = input.quota else {
                return ChecklistEntry(row: row, state: .unknown, detail: nil, cause: nil)
            }
            guard let limit = quota.limitBytes else {
                return ChecklistEntry(row: row, state: .ok, detail: nil, cause: nil)
            }
            return ChecklistEntry(
                row: row,
                state: .ok,
                detail: ByteCountFormatter.string(
                    fromByteCount: max(0, limit - quota.usageBytes),
                    countStyle: .file
                ),
                cause: nil
            )
        case .diskSpaceAvailable:
            guard let free = input.localFreeBytes else {
                return ChecklistEntry(row: row, state: .unknown, detail: nil, cause: nil)
            }
            return ChecklistEntry(
                row: row,
                state: .ok,
                detail: ByteCountFormatter.string(fromByteCount: free, countStyle: .file),
                cause: nil
            )
        }
    }

    private static func state(_ value: Bool?, row: ChecklistRow, detail: String?) -> ChecklistEntry {
        guard let value else {
            return ChecklistEntry(row: row, state: .unknown, detail: detail, cause: nil)
        }
        return ChecklistEntry(row: row, state: value ? .ok : .waiting, detail: detail, cause: nil)
    }
}
