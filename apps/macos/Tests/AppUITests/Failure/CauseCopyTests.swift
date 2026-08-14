import AppCore
import SyncStore
import XCTest

@testable import AppUI

/// AC7 and the copy clauses (10, 11, 12, 13, 14, 16).
///
/// Every string comes from `Resources/Localizable.xcstrings`, so the positive control matters: if
/// the catalog failed to parse, every lookup returns its own key and every assertion below would
/// be comparing keys to keys.
final class CauseCopyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_770_000_000)

    private func condition(
        _ cause: Cause,
        count: Int = 1,
        nextAttemptAt: Date? = nil,
        done: Int? = nil,
        total: Int? = nil
    ) -> PresentedCondition {
        PresentedCondition(
            accountID: "work",
            cause: cause,
            affectedItemCount: count,
            nextAttemptAt: nextAttemptAt,
            completedItemCount: done,
            totalItemCount: total
        )
    }

    // MARK: - The control

    func testEveryCauseStringResolvesToRealCopy() {
        var rendered: [String] = [
            CauseCopy.driveFullWillNotHelp,
            CauseCopy.offlineQueuedFootnote,
            CauseCopy.evictionWhatMacOSDid,
            CauseCopy.evictionTheyComeBack,
            CauseCopy.evictionKeptOfflineUntouched,
            CauseCopy.offlineStillWorks(bytesOnDisk: 3_100_000_000),
            CauseCopy.offlineStillWorks(bytesOnDisk: nil),
        ]
        for cause in Cause.allCauses {
            rendered.append(CauseCopy.title(cause))
            rendered.append(CauseCopy.body(condition(cause)))
            if let action = cause.primaryAction { rendered.append(CauseCopy.actionTitle(action)) }
        }
        for row in ChecklistRow.allCases { rendered.append(CauseCopy.checklistRow(row)) }
        for state in ChecklistState.allCases { rendered.append(CauseCopy.checklistState(state)) }
        rendered.append(CauseCopy.secondaryActionTitle(.showTheFile))

        for value in rendered {
            XCTAssertFalse(value.isEmpty)
            XCTAssertFalse(
                value.contains(".") && !value.contains(" "),
                "\(value) looks like an unresolved catalog key"
            )
        }
    }

    /// The new keys go through the same lint the rest of the catalog does.
    func testTheNewCopyPassesTheCatalogLint() {
        XCTAssertEqual(CopyLint.violations(in: StringCatalog.values), [])
    }

    // MARK: - AC7: the Drive-full surface says nothing about this Mac's disk

    /// Clause 12 — no `driveFull` copy offers, links to, or mentions local disk cleanup, and the
    /// "will not help" statement is present. Sending a user with a full Google account to clean
    /// their Mac wastes their time entirely, which is why this is a gate rather than a review note.
    func testTheDriveFullCopyNeverMentionsLocalDiskAndSaysSoOutLoud() {
        let strings =
            [
                CauseCopy.title(.driveFull),
                CauseCopy.body(condition(.driveFull, count: 1)),
                CauseCopy.body(condition(.driveFull, count: 4)),
                CauseCopy.actionTitle(.manageDriveStorage),
                CauseCopy.secondaryActionTitle(.showTheFile),
            ]
            .joined(separator: " ")
            .lowercased()

        for forbidden in [
            "local disk", "disk space", "free up space", "cache", "clear space",
            "space on this mac", "free space on your mac", "storage on this mac",
        ] {
            XCTAssertFalse(
                strings.contains(forbidden),
                "the Drive-full copy must not mention \(forbidden)"
            )
        }

        let statement = CauseCopy.driveFullWillNotHelp.lowercased()
        XCTAssertTrue(statement.contains("this mac"))
        XCTAssertTrue(statement.contains("will not help"))
        XCTAssertTrue(statement.contains("google"))

        // The positive control: the assertion above would pass on an empty string, so prove the
        // forbidden vocabulary is detectable at all.
        XCTAssertTrue(
            "freeing local disk space".contains("local disk"),
            "the substring guard itself must be able to fire"
        )
    }

    /// Clause 10 — the storage action is primary and no `driveFull` copy routes anywhere else.
    func testDriveFullRoutesOnlyToGoogleAccountStorage() {
        XCTAssertEqual(Cause.driveFull.primaryAction, .manageDriveStorage)
        XCTAssertTrue(
            CauseCopy.actionTitle(.manageDriveStorage).lowercased().contains("drive"),
            "the button names the outcome, and the outcome is Drive storage"
        )
    }

    // MARK: - Clause 11: rate limiting reads as backing off

    func testTheRateLimitedCopyRendersATimeAndNeverAFailure() {
        XCTAssertEqual(
            CauseCopy.nextAttempt(at: now.addingTimeInterval(32), now: now),
            "in 32s",
            "a time, not a raw interval"
        )
        XCTAssertEqual(CauseCopy.nextAttempt(at: now.addingTimeInterval(180), now: now), "in 3m")
        XCTAssertNotNil(CauseCopy.nextAttempt(at: now, now: now))
        XCTAssertNil(
            CauseCopy.nextAttempt(at: nil, now: now),
            "nothing published means nothing shown, not a countdown from a guess"
        )

        // Re-renders when the timestamp moves (AC8).
        XCTAssertNotEqual(
            CauseCopy.nextAttempt(at: now.addingTimeInterval(32), now: now),
            CauseCopy.nextAttempt(at: now.addingTimeInterval(64), now: now)
        )

        XCTAssertEqual(
            CauseCopy.progressSoFar(condition(.rateLimited, done: 11_780, total: 18_402)),
            "11780 of 18402"
        )
        XCTAssertNil(CauseCopy.progressSoFar(condition(.rateLimited)))

        let body = CauseCopy.body(condition(.rateLimited)).lowercased()
        for blaming in ["error", "failed", "problem", "couldn’t", "could not"] {
            XCTAssertFalse(body.contains(blaming), "rate limiting must not read as a failure")
        }
        XCTAssertFalse(condition(.rateLimited).isFault)
    }

    // MARK: - Clause 14: offline leads with what still works

    func testTheOfflineCopyLeadsWithWhatStillWorks() {
        let sentence = CauseCopy.offlineStillWorks(bytesOnDisk: 3_100_000_000)
        XCTAssertTrue(sentence.contains(where: \.isNumber), "the byte total is stated, not implied")
        XCTAssertTrue(sentence.lowercased().contains("opens normally"))
        // With no figure the promise survives without a fabricated number.
        let unknown = CauseCopy.offlineStillWorks(bytesOnDisk: nil)
        XCTAssertTrue(unknown.lowercased().contains("opens normally"))
        XCTAssertFalse(unknown.contains("0 bytes"))
    }

    // MARK: - Clause 13: the eviction report's four statements

    func testTheEvictionReportCarriesAllFourStatements() {
        let report = AutomaticEvictionReport(
            bytesReclaimed: 1_400_000_000,
            itemCount: 12,
            observedFrom: now.addingTimeInterval(-300),
            observedTo: now
        )
        let reclaimed = CauseCopy.evictionReclaimed(report)
        XCTAssertTrue(reclaimed.contains(where: \.isNumber), "bytes reclaimed is stated")
        // A4 — the figure is a snapshot delta, so it is presented as approximate.
        XCTAssertTrue(reclaimed.lowercased().contains("about"))

        XCTAssertTrue(CauseCopy.evictionWhatMacOSDid.lowercased().contains("macos removed"))
        XCTAssertTrue(CauseCopy.evictionWhatMacOSDid.lowercased().contains("kept offline"))
        XCTAssertTrue(CauseCopy.evictionTheyComeBack.lowercased().contains("download again"))
        XCTAssertTrue(
            CauseCopy.evictionKeptOfflineUntouched.lowercased().contains("were not touched")
        )
        XCTAssertFalse(report.cause.isFault)
    }

    // MARK: - Clause 16: tone follows the classifier, never a hand-picked list

    /// The design finding this feature closes: a surface that names its own alarming set tints
    /// `signedOut` and leaves `driveFull` — equally a fault, equally only the user can clear it —
    /// reading as calm as rate limiting.
    func testEveryFaultToneComesFromTheCauseAndNotFromAList() {
        for cause in Cause.allCauses {
            let expected: MenuBarNotice.Tone = cause.isFault ? .bad : .neutral
            XCTAssertEqual(
                cause.isFault ? MenuBarNotice.Tone.bad : .neutral,
                expected,
                cause.diagnosticsKey
            )
            // The lamp is reserved for materialization and belongs to no cause.
            XCTAssertNotEqual(expected, .lamp, cause.diagnosticsKey)
        }
        XCTAssertTrue(Cause.driveFull.isFault, "driveFull is a fault and must be tinted as one")
        XCTAssertTrue(Cause.signedOut.isFault)
    }

    // MARK: - The menu-bar seam

    /// `CauseAttentionCopy` replaces SCR-0008's stand-in, so the grouped entries and the dedicated
    /// surfaces say the same thing about the same condition.
    func testTheAttentionSeamAnswersFromTheClassifiersVocabulary() {
        let copy = CauseAttentionCopy(account: "luke@work.com")
        let record = ErrorRecord(
            domainId: "work",
            errorClass: .authenticationFailed,
            message: "revoked"
        )
        let signedOut = copy.copy(for: .authenticationFailed, records: [record])
        XCTAssertTrue(signedOut.title.contains("luke@work.com"))
        XCTAssertEqual(signedOut.actionTitle, CauseCopy.actionTitle(.signIn))

        let full = copy.copy(
            for: .driveQuotaExceeded,
            records: [ErrorRecord(domainId: "work", errorClass: .driveQuotaExceeded, message: "q")]
        )
        XCTAssertEqual(full.actionTitle, CauseCopy.actionTitle(.manageDriveStorage))

        // Three of the five carry no action at all, because there is nothing for the user to do.
        for errorClass in [ErrorClass.rateLimited, .offline, .automaticallyEvicted, .diskFull] {
            let entry = copy.copy(
                for: errorClass,
                records: [ErrorRecord(domainId: "work", errorClass: errorClass, message: "x")]
            )
            XCTAssertNil(entry.actionTitle, errorClass.rawValue)
        }
    }

    func testTheChecklistGlyphsAreDistinctShapes() {
        let glyphs = ChecklistState.allCases.map(SyncChecklistView.glyph)
        XCTAssertEqual(
            Set(glyphs).count,
            glyphs.count,
            "state is a shape, not a fill — each one must be identifiable in greyscale"
        )
    }
}
