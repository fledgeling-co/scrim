import AppCore
import SyncStore
import XCTest

@testable import AppUI

/// AC12 — the copy lint over the conflict surfaces, and clause 19's rules on the strings themselves.
///
/// **Scope: the String Catalog values.** That is the artefact SCR-0008 clause 27 exists to create,
/// and it is what keeps clause 15's own required call — `signalErrorResolved(_:)` — out of scope by
/// construction rather than by an allowlist somebody has to maintain. AC12 says exactly this.
final class ConflictCopyTests: XCTestCase {
    private var conflictStrings: [String: String] {
        StringCatalog.values.filter { $0.key.hasPrefix("conflicts.") }
    }

    /// The positive control: without it, every assertion below would be comparing keys to keys.
    func testTheConflictKeysResolveToRealCopy() {
        XCTAssertGreaterThanOrEqual(conflictStrings.count, 12, "the keys must have been read")
        XCTAssertEqual(MenuBarCopy.conflictsSubtitle, "Nothing was overwritten")
        XCTAssertEqual(MenuBarCopy.conflictPill, "both kept")
        XCTAssertEqual(MenuBarCopy.conflictAction(.keepMine), "Keep mine")
        for value in conflictStrings.values {
            XCTAssertFalse(value.isEmpty)
            XCTAssertFalse(
                value.contains(".") && !value.contains(" "),
                "\(value) looks like an unresolved catalog key"
            )
        }
    }

    // MARK: - AC12

    func testTheWholeCatalogPassesTheLintIncludingTheNewConflictCopy() {
        let violations = CopyLint.violations(in: StringCatalog.values)
        XCTAssertEqual(violations, [], violations.map(\.description).joined(separator: "\n"))
    }

    /// The lint's own control. Each seeded claim fires, so a catalog that failed to parse fails the
    /// gate rather than passing it — and the affirmative-overwrite rule fires while the negated
    /// promise does not, which is the distinction the whole surface rests on.
    func testTheLintFiresOnEverySeededPreservationClaim() {
        let seeded = [
            "bad.resolved": "Conflict resolved — we kept the newer file.",
            "bad.discarded": "Your older version was discarded.",
            "bad.overwritten": "The file was overwritten in Drive.",
            "bad.chose": "We chose the version that changed last.",
            "bad.action.ok": "OK",
            "fine.pill": "both kept",
            "fine.subtitle": "Nothing was overwritten",
            "fine.action": "Keep mine",
            "fine.state.ok": "ok",
        ]
        let violations = CopyLint.violations(in: seeded)
        XCTAssertEqual(
            violations.map(\.key).sorted(),
            ["bad.action.ok", "bad.chose", "bad.discarded", "bad.overwritten", "bad.resolved"]
        )
    }

    /// The subheading contains "overwritten" and is the one sentence the feature exists to be able
    /// to write. A lint that banned the word rather than the claim would fire on it — which is how
    /// a gate gets suppressed and then stops being read.
    func testTheLintDoesNotFireOnTheSubheadingThatMakesThePromise() {
        XCTAssertEqual(
            CopyLint.violations(in: ["conflicts.subtitle": "Nothing was overwritten"]),
            []
        )
    }

    // MARK: - Clause 19

    /// Nothing on this surface may state or imply that choosing resolved the conflict by discarding
    /// a version. `DESIGN.md`: "Both versions survive; the user deletes one."
    func testNoConflictStringClaimsAVersionWasLostOrChosen() {
        for (key, value) in conflictStrings {
            let text = value.lowercased()
            for claim in ["discard", "overwrote", "replaced", "instead of", "lost"] {
                XCTAssertFalse(text.contains(claim), "\(key): \(value)")
            }
        }
    }

    /// Buttons say the outcome. `Keep mine` and `Keep theirs` name what survives; neither is an
    /// "OK" and neither is a verb with no object.
    func testEveryConflictButtonNamesItsOutcome() {
        for action in ConflictAction.allCases {
            let label = MenuBarCopy.conflictAction(action)
            XCTAssertFalse(["OK", "Okay", "Done", "Continue"].contains(label), label)
            XCTAssertFalse(label.isEmpty)
        }
        XCTAssertEqual(
            ConflictAction.allCases.map(MenuBarCopy.conflictAction),
            ["Compare", "Keep mine", "Keep theirs"],
            "the mock's three labels, in the mock's order"
        )
    }

    /// The copy is about the user's Drive and this Mac, never about our sync engine.
    func testTheCopyNamesDriveAndThisMacRatherThanOurMachinery() {
        let engineWords = ["sync engine", "extension", "provider", "queue", "checksum", "md5"]
        for (key, value) in conflictStrings {
            let text = value.lowercased()
            for word in engineWords {
                XCTAssertFalse(text.contains(word), "\(key): \(value)")
            }
        }
        XCTAssertTrue(MenuBarCopy.conflictEditedBothMentionsBothSides)
    }

    // MARK: - The header

    func testTheCountHeaderReadsSingularForOneAndPluralOtherwise() {
        XCTAssertEqual(MenuBarCopy.conflictsTitle(count: 1), "1 conflict")
        XCTAssertEqual(MenuBarCopy.conflictsTitle(count: 2), "2 conflicts")
        XCTAssertEqual(MenuBarCopy.conflictsTitle(count: 0), "0 conflicts")
    }

    /// A half-known sentence would have to invent the other half, so it is omitted instead.
    func testTheEditedSentenceIsOmittedWhenEitherTimeIsMissing() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertNil(MenuBarCopy.conflictEditedBoth(local: now, remote: nil))
        XCTAssertNil(MenuBarCopy.conflictEditedBoth(local: nil, remote: now))
        XCTAssertNotNil(MenuBarCopy.conflictEditedBoth(local: now, remote: now))
    }

    // MARK: - The section renders

    func testTheSectionBuildsForEveryRowShape() {
        let rows: [ConflictRow] = [
            ConflictRow(
                id: 1,
                originalName: "Quarterly plan.pdf",
                conflictCopyName: "Quarterly plan (conflicted copy — MacBook — 14 Aug).pdf",
                kind: .open,
                cause: .contentDivergence,
                isEitherSideTrashed: false,
                localModifiedAt: Date(),
                remoteModifiedAt: Date()
            ),
            ConflictRow(
                id: 2,
                originalName: "notes.md",
                conflictCopyName: "notes (conflicted copy — MacBook — 14 Aug).md",
                kind: .open,
                cause: .uploadRace,
                isEitherSideTrashed: true,
                localModifiedAt: nil,
                remoteModifiedAt: nil
            ),
            ConflictRow(
                id: 3,
                originalName: "gone.pdf",
                conflictCopyName: "gone (conflicted copy — MacBook — 14 Aug).pdf",
                kind: .closedByDeletion,
                cause: .contentDivergence,
                isEitherSideTrashed: false,
                localModifiedAt: nil,
                remoteModifiedAt: nil
            ),
        ]
        _ = ConflictsSection(rows: rows).body
        for row in rows {
            let view = ConflictRowView(row: row, onAction: { _, _ in })
            _ = view.body
            XCTAssertFalse(view.detailLines.contains(""), "no empty detail line is ever emitted")
        }

        // And the empty case renders nothing rather than an empty header.
        _ = ConflictsSection(rows: []).body
        _ = MenuBarPopover(state: MenuBarViewState(conflicts: rows)).body
    }

    /// The upload-race row says so, and the ordinary row does not — otherwise the sentence would be
    /// decoration rather than information.
    func testOnlyAnUploadRaceRowCarriesTheUploadRaceSentence() {
        func lines(cause: ConflictCause, trashed: Bool, kind: ConflictRow.Kind) -> [String] {
            ConflictRowView(
                row: ConflictRow(
                    id: 1,
                    originalName: "a.pdf",
                    conflictCopyName: "b.pdf",
                    kind: kind,
                    cause: cause,
                    isEitherSideTrashed: trashed,
                    localModifiedAt: nil,
                    remoteModifiedAt: nil
                ),
                onAction: { _, _ in }
            ).detailLines
        }
        XCTAssertEqual(lines(cause: .contentDivergence, trashed: false, kind: .open), [])
        XCTAssertEqual(
            lines(cause: .uploadRace, trashed: false, kind: .open),
            [MenuBarCopy.conflictUploadRace]
        )
        XCTAssertEqual(
            lines(cause: .contentDivergence, trashed: true, kind: .open),
            [MenuBarCopy.conflictTrashed]
        )
        XCTAssertEqual(
            lines(cause: .contentDivergence, trashed: false, kind: .closedByDeletion),
            [MenuBarCopy.conflictClosedByDeletion]
        )
    }
}

extension MenuBarCopy {
    /// A readable name for the assertion that the sentence names both sides rather than one.
    static var conflictEditedBothMentionsBothSides: Bool {
        let sentence = StringCatalog.string("conflicts.editedBoth").lowercased()
        return sentence.contains("this mac") && sentence.contains("drive")
    }
}
