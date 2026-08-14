import Foundation
import SyncStore

/// Clause 17 and clause 17a — `Keep mine`, as a plan and then an executor.
///
/// **The plan is a value.** That is what makes AC14 assertable: the invariant — at every boundary
/// the two files carry two distinct, non-empty names — is checked over the step list, not by
/// watching a live Drive and hoping to observe an intermediate state.
///
/// **Three renames, not two, unconditionally.** A4 leaves it unsettled whether Drive permits two
/// files with the same name in one parent, so nothing here depends on the answer: the copy goes to
/// a temporary name first. That costs 3 × `files.update` at 50 quota units = 150, against the 100
/// a direct swap would take. The cost is stated because it is a deliberate widening.
///
/// **The original name is vacant between steps two and three, by design.** That window is the whole
/// point of the temporary name, and it is why the invariant is *distinctness* rather than continuous
/// occupancy of the original name. The spec's earlier guard demanded the latter, and no conforming
/// implementation could ever have passed it.
public enum KeepMineSwap {
    public struct Step: Equatable, Sendable {
        public let fileId: String
        public let fromName: String
        public let toName: String
        /// What the record's `swap_step` reads once this step has been confirmed by Drive.
        public let journalled: ConflictSwapStep

        public init(
            fileId: String,
            fromName: String,
            toName: String,
            journalled: ConflictSwapStep
        ) {
            self.fileId = fileId
            self.fromName = fromName
            self.toName = toName
            self.journalled = journalled
        }
    }

    public struct Plan: Equatable, Sendable {
        public let conflictCopyFileId: String
        public let originalFileId: String
        public let originalName: String
        public let conflictName: String
        public let temporaryName: String
        public let steps: [Step]

        /// The two names in play after `completedSteps` of the plan have been applied. Index 0 is
        /// the conflict copy's name, index 1 the original file's.
        public func names(afterCompletedSteps completedSteps: Int) -> (String, String) {
            var copyName = conflictName
            var originalFileName = originalName
            for step in steps.prefix(completedSteps) {
                if step.fileId == conflictCopyFileId { copyName = step.toName }
                if step.fileId == originalFileId { originalFileName = step.toName }
            }
            return (copyName, originalFileName)
        }

        /// Every name this plan can ever put on a file. AC14 asserts membership against it, so a
        /// scheme that invented a fourth name mid-swap would fail rather than pass by silence.
        public var vocabulary: Set<String> { [originalName, conflictName, temporaryName] }
    }

    /// A temporary that cannot collide with either real name or with a sibling.
    ///
    /// The suffix is a UUID rather than a counter: this name exists for the length of two Drive
    /// round trips and never has to be recomputed, so determinism buys nothing here, while a
    /// counter could land on a name a *second* concurrent swap in the same parent chose.
    public static func temporaryName(for originalName: String, token: String) -> String {
        let (stem, ext) = NameDisambiguator.split(originalName)
        return "\(stem) (scrim swap \(token))\(ext)"
    }

    public static func plan(
        conflictCopyFileId: String,
        conflictName: String,
        originalFileId: String,
        originalName: String,
        temporaryName: String
    ) -> Plan {
        Plan(
            conflictCopyFileId: conflictCopyFileId,
            originalFileId: originalFileId,
            originalName: originalName,
            conflictName: conflictName,
            temporaryName: temporaryName,
            steps: [
                Step(
                    fileId: conflictCopyFileId,
                    fromName: conflictName,
                    toName: temporaryName,
                    journalled: .copyRenamedToTemporary
                ),
                Step(
                    fileId: originalFileId,
                    fromName: originalName,
                    toName: conflictName,
                    journalled: .serverRenamedToConflictName
                ),
                Step(
                    fileId: conflictCopyFileId,
                    fromName: temporaryName,
                    toName: originalName,
                    journalled: .temporaryRenamedToOriginal
                ),
            ]
        )
    }
}

/// Executes a `KeepMineSwap.Plan` against Drive, journalling each step.
///
/// Any failure **reopens** the record and leaves the swap partially applied but describable — never
/// closes it. R5 is that a partial failure leaves both files under conflict names or both under the
/// original; the plan's ordering makes the second impossible, and the journal makes the first
/// legible.
public struct KeepMineSwapExecutor: Sendable {
    public enum Outcome: Equatable, Sendable {
        case swapped
        /// The index of the step that failed, and the step the record reached before it.
        case failed(atStep: Int, reached: ConflictSwapStep?)
    }

    private let drive: DriveWriting
    private let records: ConflictRecordWriting

    public init(drive: DriveWriting, records: ConflictRecordWriting) {
        self.drive = drive
        self.records = records
    }

    public func run(
        plan: KeepMineSwap.Plan,
        conflictId: Int64,
        now: Date
    ) async -> Outcome {
        // Journalled **before** the first rename. A crash between the journal write and the first
        // request leaves a row saying "planned", which is recoverable; the reverse ordering leaves
        // a renamed file and no record of why.
        do {
            try records.recordSwapStep(id: conflictId, step: .planned)
        } catch {
            return .failed(atStep: 0, reached: nil)
        }

        var reached: ConflictSwapStep? = .planned
        for (index, step) in plan.steps.enumerated() {
            do {
                _ = try await drive.updateMetadata(
                    fileId: step.fileId,
                    patch: DriveMetadataPatch(name: step.toName),
                    addParents: [],
                    removeParents: []
                )
                reached = step.journalled
                try records.recordSwapStep(id: conflictId, step: step.journalled)
            } catch {
                try? records.reopen(id: conflictId)
                return .failed(atStep: index, reached: reached)
            }
        }

        do {
            try records.close(id: conflictId, resolution: .userResolved, at: now)
        } catch {
            return .failed(atStep: plan.steps.count, reached: reached)
        }
        return .swapped
    }
}
